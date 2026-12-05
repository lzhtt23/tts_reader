import 'package:flutter/material.dart';

import 'dart:io';

import '../models/document.dart';
import '../models/remote_book.dart';
import '../services/opds_client.dart';
import '../services/storage_service.dart';
import '../services/sync_download_queue.dart';
import 'preview_book_page.dart';

/// 「BookOrbit（OPDS）」页签（v1.23.1）
///
/// BookOrbit 把书库暴露成私有 OPDS 目录（Settings → OPDS），这里当客户端：
/// 填地址 + 账号 → 浏览分级目录 → 多选下载 → 走同一条入库链路。
///
/// 下载复用 [SyncDownloadQueue]：并发/重试/取消/汇总已经在那边测过了，
/// 这里只多提供一个 downloader，避免两套下载逻辑各修各的 bug。
class OpdsView extends StatefulWidget {
  const OpdsView({super.key, required this.onDownloaded});

  /// 下载完成回调（外层刷新文档库）
  final ValueChanged<int> onDownloaded;

  @override
  State<OpdsView> createState() => _OpdsViewState();
}

class _OpdsViewState extends State<OpdsView> {
  final TextEditingController _url = TextEditingController();
  final TextEditingController _user = TextEditingController();
  final TextEditingController _pass = TextEditingController();
  final TextEditingController _search = TextEditingController();

  bool _trustSelfSigned = false;
  bool _loading = false;
  String? _error;

  OpdsClient? _client;
  OpdsFeed? _feed;

  /// 面包屑（点哪进哪，可以一路返回）
  final List<({String title, String url})> _crumbs = <({String title, String url})>[];

  final Set<String> _selected = <String>{};

  bool _running = false;
  SyncDownloadQueue? _queue;
  SyncSummary? _summary;

  /// 正在预览的书（null = 没有预览任务）
  ///
  /// 预览和「勾选下载」是两条独立路径：预览不选中、不入库、退出即删。
  OpdsEntry? _previewing;
  int _previewGot = 0;
  int _previewTotal = -1;
  bool _previewCancelRequested = false;

  @override
  void initState() {
    super.initState();
    final Map<String, Object?> saved = StorageService.instance.opdsSource;
    if (saved['url'] is String) _url.text = saved['url'] as String;
    if (saved['user'] is String) _user.text = saved['user'] as String;
    if (saved['pass'] is String) _pass.text = saved['pass'] as String;
    if (saved['trust'] is bool) _trustSelfSigned = saved['trust'] as bool;
  }

  @override
  void dispose() {
    _url.dispose();
    _user.dispose();
    _pass.dispose();
    _search.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final String raw = _url.text.trim();
    if (raw.isEmpty) {
      setState(() => _error = '先填 OPDS 地址（BookOrbit → 设置 → OPDS 给的那个）');
      return;
    }
    String base = raw;
    if (!base.startsWith('http://') && !base.startsWith('https://')) {
      base = 'http://$base';
    }
    final OpdsClient client = OpdsClient(
      baseUrl: base,
      username: _user.text.trim(),
      password: _pass.text,
      trustSelfSigned: _trustSelfSigned,
    );
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final OpdsFeed feed = await client.browse();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _client = client;
        _feed = feed;
        _crumbs
          ..clear()
          ..add((title: feed.title.isEmpty ? '书库' : feed.title, url: base));
        _selected.clear();
      });
      await StorageService.instance.setOpdsSource(<String, Object?>{
        'url': base,
        'user': _user.text.trim(),
        'pass': _pass.text,
        'trust': _trustSelfSigned,
      });
    } on OpdsException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    }
  }

  Future<void> _openNav(OpdsEntry entry) async {
    final OpdsClient? client = _client;
    final String? url = entry.navUrl;
    if (client == null || url == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final OpdsFeed feed = await client.browse(url: url);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _feed = feed;
        _crumbs.add((title: entry.title, url: url));
        _selected.clear();
      });
    } on OpdsException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    }
  }

  Future<void> _goCrumb(int index) async {
    final OpdsClient? client = _client;
    if (client == null || index < 0 || index >= _crumbs.length) return;
    final String url = _crumbs[index].url;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final OpdsFeed feed = await client.browse(url: url);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _feed = feed;
        _crumbs.removeRange(index + 1, _crumbs.length);
        _selected.clear();
      });
    } on OpdsException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    }
  }

  Future<void> _doSearch() async {
    final OpdsClient? client = _client;
    final String q = _search.text.trim();
    if (client == null || q.isEmpty) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final OpdsFeed feed = await client.search(q);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _feed = feed;
        _crumbs.add((title: '搜索「$q」', url: feed.selfUrl ?? _url.text));
        _selected.clear();
      });
    } on OpdsException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    }
  }

  Future<void> _loadMore() async {
    final OpdsClient? client = _client;
    final String? next = _feed?.nextUrl;
    if (client == null || next == null) return;
    setState(() => _loading = true);
    try {
      final OpdsFeed more = await client.browse(url: next);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _feed = OpdsFeed(
          title: _feed?.title ?? '',
          entries: <OpdsEntry>[...?_feed?.entries, ...more.entries],
          nextUrl: more.nextUrl,
          selfUrl: more.selfUrl,
        );
      });
    } on OpdsException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    }
  }

  /// 预览一本书：下到临时目录 → 进「预览阅读页」（退出即删，不落库）
  ///
  /// 为什么整本下载：OPDS 只有整本链接（EPUB/PDF 是单文件），
  /// 没有"按章流式读取"这回事。所以预览 = 取下来读一遍再丢掉。
  Future<void> _previewEntry(OpdsEntry entry) async {
    final OpdsClient? client = _client;
    final String? url = entry.downloadUrl;
    if (client == null || url == null || _previewing != null) return;

    final String ext = entry.format.toLowerCase();
    final Directory dir = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}bookorbit_preview',
    );
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final String target =
        '${dir.path}${Platform.pathSeparator}${DateTime.now().microsecondsSinceEpoch}.$ext';

    setState(() {
      _previewing = entry;
      _previewGot = 0;
      _previewTotal = -1;
      _previewCancelRequested = false;
    });

    try {
      await client.download(
        url: url,
        targetPath: target,
        onProgress: (int got, int total) {
          if (!mounted) return;
          setState(() {
            _previewGot = got;
            _previewTotal = total;
          });
        },
        isCancelled: () => _previewCancelRequested,
      );
      if (!mounted) return;
      setState(() => _previewing = null);
      await Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => PreviewBookPage(
            tempPath: target,
            title: entry.title,
            type: DocumentType.fromExtension(target),
          ),
        ),
      );
    } on OpdsException catch (e) {
      if (!mounted) return;
      setState(() => _previewing = null);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(_previewCancelRequested ? '已取消预览' : e.message)),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _previewing = null);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('预览失败：$e')),
      );
    }
  }

  Future<void> _downloadSelected() async {
    final OpdsClient? client = _client;
    final OpdsFeed? feed = _feed;
    if (client == null || feed == null) return;
    final List<OpdsEntry> picked = <OpdsEntry>[
      for (final OpdsEntry e in feed.entries)
        if (_selected.contains(e.downloadUrl ?? '') && e.downloadable) e,
    ];
    if (picked.isEmpty) return;

    final SyncDownloadQueue queue = SyncDownloadQueue(
      downloader: (
        RemoteBook book,
        String path, {
        void Function(int received, int total)? onProgress,
        bool Function()? isCancelled,
      }) =>
          client.download(
        url: book.id, // OPDS 这条链路里 id 存的就是下载地址
        targetPath: path,
        onProgress: onProgress,
        isCancelled: isCancelled,
      ),
    );
    queue.onChanged = () {
      if (mounted) setState(() {});
    };
    setState(() {
      _queue = queue;
      _running = true;
      _summary = null;
    });
    // 把 OPDS 条目转成队列能吃的 RemoteBook（type 用格式小写，决定临时文件后缀）
    final List<RemoteBook> asBooks = <RemoteBook>[
      for (final OpdsEntry e in picked)
        RemoteBook(
          id: e.downloadUrl!,
          title: e.title,
          type: e.format.toLowerCase(),
          size: e.size,
        ),
    ];
    final SyncSummary summary = await queue.run(asBooks);
    if (!mounted) return;
    setState(() {
      _running = false;
      _summary = summary;
    });
    if (summary.ok > 0) widget.onDownloaded(summary.ok);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final OpdsFeed? feed = _feed;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: <Widget>[
        if (feed == null) _configCard(theme, scheme),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_error!,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
          ),
        if (_loading)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(child: CircularProgressIndicator()),
          ),
        if (feed != null) ...<Widget>[
          Wrap(
            spacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              for (int i = 0; i < _crumbs.length; i++) ...<Widget>[
                if (i > 0) Icon(Icons.chevron_right, size: 16, color: scheme.outline),
                TextButton(
                  onPressed: i == _crumbs.length - 1 ? null : () => _goCrumb(i),
                  child: Text(_crumbs[i].title,
                      style: TextStyle(
                          fontSize: 12,
                          color: i == _crumbs.length - 1
                              ? scheme.onSurface
                              : scheme.primary)),
                ),
              ],
            ],
          ),
          Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _search,
                  decoration: const InputDecoration(
                    isDense: true,
                    hintText: '在书库里搜',
                    prefixIcon: Icon(Icons.search, size: 18),
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _doSearch(),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(onPressed: _doSearch, child: const Text('搜索')),
              TextButton(
                onPressed: () => setState(() {
                  _feed = null;
                  _client = null;
                  _crumbs.clear();
                  _selected.clear();
                }),
                child: const Text('换地址'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final OpdsEntry e in feed.entries) _entryTile(e, theme, scheme),
          if (feed.nextUrl != null)
            TextButton(onPressed: _loadMore, child: const Text('加载更多')),
          const SizedBox(height: 12),
          if (_previewing != null) _previewCard(theme, scheme),
          if (_running && _queue != null) _progressCard(theme, scheme, _queue!),
          if (!_running && _selected.isNotEmpty)
            FilledButton.icon(
              // 预览进行中就别再起一批下载（两条链路共用一个 client，
              // 同时跑会让进度互相打架，也不好解释给用户）
              onPressed: _previewing != null ? null : _downloadSelected,
              icon: const Icon(Icons.download),
              label: Text('下载选中的 ${_selected.length} 本'),
            ),
          if (_summary != null) ...<Widget>[
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Icon(
                  _summary!.failed == 0 ? Icons.check_circle : Icons.info,
                  size: 18,
                  color: _summary!.failed == 0 ? scheme.primary : scheme.error,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    _summary!.failed == 0
                        ? '${_summary!.text}，已进文档库'
                        : _summary!.text,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
              ],
            ),
            for (final String err in _summary!.errors)
              Text(err,
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
          ],
        ],
      ],
    );
  }

  Widget _entryTile(OpdsEntry e, ThemeData theme, ColorScheme scheme) {
    if (e.isNavigation) {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.folder_outlined),
        title: Text(e.title, maxLines: 2, overflow: TextOverflow.ellipsis),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => _openNav(e),
      );
    }
    final String key = e.downloadUrl ?? '';
    final bool canPick = e.supported && !_running && _previewing == null && key.isNotEmpty;
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: _coverThumb(e, scheme),
      title: Text(e.title, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        e.supported ? e.subtitle : '${e.subtitle}（本应用不支持）',
      ),
      // 点整行 = 勾选/取消（和原来的 CheckboxListTile 行为一致）
      onTap: canPick
          ? () => setState(() {
                if (_selected.contains(key)) {
                  _selected.remove(key);
                } else {
                  _selected.add(key);
                }
              })
          : null,
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          // 「预览」与「勾选下载」是两件事：预览不入库、退出即删
          IconButton(
            tooltip: e.supported ? '预览（不进文档库）' : '本应用不支持这个格式',
            onPressed: e.supported && _previewing == null && !_running
                ? () => _previewEntry(e)
                : null,
            icon: const Icon(Icons.visibility_outlined),
          ),
          Checkbox(
            value: _selected.contains(key),
            onChanged: canPick
                ? (bool? on) => setState(() {
                      if (on == true) {
                        _selected.add(key);
                      } else {
                        _selected.remove(key);
                      }
                    })
                : null,
          ),
        ],
      ),
    );
  }

  /// 列表里的小封面
  ///
  /// 封面走**同一个** BookOrbit 认证：`Image.network` 只能靠 headers 传 Basic 头，
  /// 所以从 client 取现成的头。取不到/失败就退回一个格式色块 —— 别让列表因为
  /// 一张图挂掉或留个空洞。
  Widget _coverThumb(OpdsEntry e, ColorScheme scheme) {
    const double w = 38;
    const double h = 52;
    final String? url = e.bestCover;
    Widget fallback = Container(
      width: w,
      height: h,
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(3),
      ),
      alignment: Alignment.center,
      child: Text(
        e.format.isEmpty ? '?' : e.format,
        style: TextStyle(fontSize: 9, color: scheme.onSurfaceVariant),
      ),
    );
    if (url == null || url.isEmpty) return fallback;
    return SizedBox(
      width: w,
      height: h,
      child: Image.network(
        url,
        headers: _client?.authHeaders ?? const <String, String>{},
        fit: BoxFit.cover,
        // 缓存：同一本书反复滚动不必重复请求（配合 Flutter 的图片缓存）
        cacheWidth: 120,
        errorBuilder: (_, __, ___) => fallback,
        loadingBuilder: (BuildContext ctx, Widget child, ImageChunkEvent? p) =>
            p == null ? child : fallback,
      ),
    );
  }

  Widget _configCard(ThemeData theme, ColorScheme scheme) {
    return Card.filled(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.cloud_outlined, color: scheme.primary),
                const SizedBox(width: 8),
                Text('BookOrbit / OPDS', style: theme.textTheme.titleSmall),
              ],
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _url,
              keyboardType: TextInputType.url,
              decoration: const InputDecoration(
                labelText: 'OPDS 地址',
                hintText: 'http://192.168.1.10:3000/opds',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _user,
                    decoration: const InputDecoration(
                      labelText: '账号',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _pass,
                    obscureText: true,
                    decoration: const InputDecoration(
                      labelText: '密码',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              value: _trustSelfSigned,
              onChanged: (bool v) => setState(() => _trustSelfSigned = v),
              title: const Text('信任此服务器的自签证书'),
              subtitle: const Text('只有 https 自签时才需要开；只对这一台生效'),
            ),
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                onPressed: _loading ? null : _connect,
                child: const Text('连接'),
              ),
            ),
            Text(
              '账号密码只存在本机（用于连这台书库）。',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  /// 预览的下载进度（大文件要能看见在动，也要能取消）
  Widget _previewCard(ThemeData theme, ColorScheme scheme) {
    final double? value =
        _previewTotal > 0 ? (_previewGot / _previewTotal).clamp(0.0, 1.0) : null;
    final String sizeText = _previewTotal > 0
        ? '${(_previewGot / (1024 * 1024)).toStringAsFixed(1)} / '
            '${(_previewTotal / (1024 * 1024)).toStringAsFixed(1)} MB'
        : '${(_previewGot / (1024 * 1024)).toStringAsFixed(1)} MB';
    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const Icon(Icons.visibility_outlined, size: 16),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '正在准备预览：${_previewing!.title}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelLarge,
                  ),
                ),
                TextButton(
                  onPressed: () => setState(() => _previewCancelRequested = true),
                  child: const Text('取消'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            LinearProgressIndicator(value: value, minHeight: 4),
            const SizedBox(height: 4),
            Text(sizeText,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }

  Widget _progressCard(ThemeData theme, ColorScheme scheme, SyncDownloadQueue q) {
    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text('下载中…', style: theme.textTheme.labelLarge),
                const Spacer(),
                TextButton(onPressed: q.cancel, child: const Text('取消')),
              ],
            ),
            for (final SyncDownloadTask t in q.tasks)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: <Widget>[
                    Icon(
                      switch (t.state) {
                        SyncTaskState.done => Icons.check_circle,
                        SyncTaskState.failed => Icons.error,
                        SyncTaskState.cancelled => Icons.cancel,
                        _ => Icons.downloading,
                      },
                      size: 16,
                      color: t.state == SyncTaskState.failed
                          ? scheme.error
                          : scheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(t.book.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall),
                    ),
                    if (t.state == SyncTaskState.running)
                      SizedBox(
                        width: 60,
                        child: LinearProgressIndicator(
                            value: t.progress, minHeight: 4),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
