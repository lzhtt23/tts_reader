import 'package:flutter/material.dart';

import '../models/remote_book.dart';
import '../services/crash_log.dart';
import '../services/lan_discovery.dart';
import '../services/lan_sync_client.dart';
import '../services/lan_upload_server.dart';
import '../services/sync_download_queue.dart';

/// 「附近设备」：在本机书库里被对端看到，同时能把别人的书拉过来（v1.23.0）
///
/// 这一屏同时承担两件事，因为它们共用**同一个**网络状态：
/// - 对外：本机服务已经在跑（由 [LanUploadPage] 启动），这里只把配对码亮出来；
/// - 对内：扫附近设备 → 输码 → 浏览对方书库 → 多选下载。
///
/// 配对码必须**看得见**：对方要输的就是它，藏在菜单里等于没有。
class LanDeviceView extends StatefulWidget {
  const LanDeviceView({
    super.key,
    required this.server,
    required this.onDownloaded,
  });

  /// 已经启动的本机服务（复用，不另开端口）
  final LanUploadServer server;

  /// 下载完成回调（让外层刷新文档库）
  final ValueChanged<int> onDownloaded;

  @override
  State<LanDeviceView> createState() => _LanDeviceViewState();
}

class _LanDeviceViewState extends State<LanDeviceView> {
  final LanDiscovery _discovery = LanDiscovery();

  List<DiscoveredDevice> _devices = const <DiscoveredDevice>[];
  bool _scanning = false;
  String? _scanError;

  /// 手动输入的地址（`192.168.1.7:8080` 或完整 URL）
  final TextEditingController _manual = TextEditingController();

  @override
  void initState() {
    super.initState();
    // 让对端能发现我们：把本机 HTTP 端口报出去
    if (widget.server.isRunning) {
      _discovery.advertise(serverPort: widget.server.port);
    }
  }

  @override
  void dispose() {
    _discovery.stop();
    _manual.dispose();
    super.dispose();
  }

  Future<void> _scan() async {
    setState(() {
      _scanning = true;
      _scanError = null;
    });
    try {
      final List<DiscoveredDevice> found = await _discovery.probe();
      if (!mounted) return;
      setState(() {
        _devices = found;
        _scanning = false;
        _scanError = found.isEmpty
            ? '没扫到设备。可能是路由器禁止广播 —— 用下面的手动输入。'
            : null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _scanning = false;
        _scanError = '扫描失败：$e';
      });
    }
  }

  /// 进对方的书库
  Future<void> _openDevice(String baseUrl, {String? name}) async {
    final int? imported = await Navigator.of(context).push<int>(
      MaterialPageRoute<int>(
        builder: (_) => RemoteLibraryPage(baseUrl: baseUrl, deviceName: name),
      ),
    );
    if (imported != null && imported > 0) {
      widget.onDownloaded(imported);
    }
  }

  Future<void> _openManual() async {
    final String raw = _manual.text.trim();
    if (raw.isEmpty) return;
    String base = raw;
    if (!base.startsWith('http://') && !base.startsWith('https://')) {
      base = 'http://$base';
    }
    // 没写端口就补 8080（本应用默认端口）
    final Uri? uri = Uri.tryParse(base);
    if (uri == null || uri.host.isEmpty) {
      setState(() => _scanError = '地址看不懂：$raw');
      return;
    }
    final String full = uri.hasPort
        ? base
        : '${uri.scheme}://${uri.host}:8080';
    await _openDevice(full);
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: <Widget>[
        _pairCard(theme, scheme),
        const SizedBox(height: 16),
        Row(
          children: <Widget>[
            Text('附近的设备', style: theme.textTheme.titleSmall),
            const Spacer(),
            FilledButton.tonalIcon(
              onPressed: _scanning ? null : _scan,
              icon: _scanning
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.radar, size: 18),
              label: Text(_scanning ? '扫描中' : '扫描'),
            ),
          ],
        ),
        if (_devices.isEmpty && !_scanning)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              _scanError ?? '点「扫描」，找同一 WiFi 下装了桃花源阅读器的设备。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: _scanError == null ? scheme.onSurfaceVariant : scheme.error,
              ),
            ),
          ),
        for (final DiscoveredDevice d in _devices)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.smartphone),
            title: Text(d.name),
            subtitle: Text('${d.host}:${d.port}'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _openDevice(d.baseUrl, name: d.name),
          ),
        const SizedBox(height: 20),
        Text('手动连接', style: theme.textTheme.titleSmall),
        const SizedBox(height: 6),
        Text(
          '扫描不到时用这个：在对方的页面上看它显示的 IP 和端口，填进来。',
          style: theme.textTheme.bodySmall
              ?.copyWith(color: scheme.onSurfaceVariant),
        ),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: _manual,
                keyboardType: TextInputType.url,
                decoration: const InputDecoration(
                  labelText: '对方地址',
                  hintText: '192.168.1.7:8080',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onSubmitted: (_) => _openManual(),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton(onPressed: _openManual, child: const Text('连接')),
          ],
        ),
      ],
    );
  }

  Widget _pairCard(ThemeData theme, ColorScheme scheme) {
    return Card.filled(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.pin_outlined, color: scheme.primary),
                const SizedBox(width: 8),
                Text('让别的设备连我', style: theme.textTheme.titleSmall),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                SelectableText(
                  widget.server.pairCode,
                  style: TextStyle(
                    fontSize: 30,
                    letterSpacing: 8,
                    fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
                    fontWeight: FontWeight.w700,
                    color: scheme.primary,
                  ),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: () => setState(widget.server.rotatePairCode),
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('换一个'),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              '别的设备连上来时要输这个码。每次重新打开本页会换新码；'
              '关掉页面服务就停。',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

/// 对端的书库：浏览 + 多选 + 下载（v1.23.0）
class RemoteLibraryPage extends StatefulWidget {
  const RemoteLibraryPage({
    super.key,
    required this.baseUrl,
    this.deviceName,
  });

  final String baseUrl;
  final String? deviceName;

  @override
  State<RemoteLibraryPage> createState() => _RemoteLibraryPageState();
}

class _RemoteLibraryPageState extends State<RemoteLibraryPage> {
  final TextEditingController _code = TextEditingController();

  String _title = '';
  List<RemoteBook> _books = const <RemoteBook>[];
  final Set<String> _selected = <String>{};

  bool _loading = false;
  bool _running = false;
  String? _error;
  SyncDownloadQueue? _queue;
  SyncSummary? _summary;

  @override
  void initState() {
    super.initState();
    _title = widget.deviceName ?? '对方的书库';
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final String code = _code.text.trim();
    if (code.isEmpty) {
      setState(() => _error = '先输配对码（在对方那一页上）');
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    final LanSyncClient client =
        LanSyncClient(baseUrl: widget.baseUrl, pairCode: code);
    try {
      final ({String name, int books}) info = await client.info();
      final List<RemoteBook> books = await client.library();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _title = info.name;
        _books = books;
      });
    } on LanSyncException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = '连接失败：$e';
      });
    }
  }

  Future<void> _download() async {
    final List<RemoteBook> picked = <RemoteBook>[
      for (final RemoteBook b in _books)
        if (_selected.contains(b.id) && b.supported) b,
    ];
    if (picked.isEmpty) return;
    final LanSyncClient client =
        LanSyncClient(baseUrl: widget.baseUrl, pairCode: _code.text.trim());
    final SyncDownloadQueue queue = SyncDownloadQueue(
      downloader: (
        RemoteBook book,
        String path, {
        void Function(int, int)? onProgress,
        bool Function()? isCancelled,
      }) =>
          client.download(
        id: book.id,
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
    final SyncSummary summary = await queue.run(picked);
    CrashLog.mark('同步[下载] 结束 ${summary.text} mounted=$mounted');
    if (!mounted) return;
    setState(() {
      _running = false;
      _summary = summary;
    });
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    final SyncDownloadQueue? queue = _queue;
    final bool connected = _books.isNotEmpty;

    return Scaffold(
      appBar: AppBar(
        title: Text(_title.isEmpty ? '对方书库' : _title),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          tooltip: '返回',
          onPressed: () {
            final int ok = _summary?.ok ?? 0;
            Navigator.of(context).pop(ok);
          },
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
        children: <Widget>[
          Card.filled(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(widget.baseUrl,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant)),
                  const SizedBox(height: 10),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: _code,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText: '配对码',
                            hintText: '6 位数字',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          onSubmitted: (_) => _connect(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _loading ? null : _connect,
                        child: Text(_loading ? '连接中' : '连接'),
                      ),
                    ],
                  ),
                  if (_error != null) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(_error!,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: scheme.error)),
                  ],
                ],
              ),
            ),
          ),
          if (connected) ...<Widget>[
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                Text('共 ${_books.length} 本', style: theme.textTheme.titleSmall),
                const Spacer(),
                TextButton(
                  onPressed: _running
                      ? null
                      : () => setState(() {
                            if (_selected.length ==
                                _books.where((RemoteBook b) => b.supported).length) {
                              _selected.clear();
                            } else {
                              _selected
                                ..clear()
                                ..addAll(_books
                                    .where((RemoteBook b) => b.supported)
                                    .map((RemoteBook b) => b.id));
                            }
                          }),
                  child: Text(
                    _selected.length ==
                            _books.where((RemoteBook b) => b.supported).length
                        ? '全不选'
                        : '全选',
                  ),
                ),
              ],
            ),
            for (final RemoteBook b in _books)
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: _selected.contains(b.id),
                onChanged: b.supported && !_running
                    ? (bool? on) => setState(() {
                          if (on == true) {
                            _selected.add(b.id);
                          } else {
                            _selected.remove(b.id);
                          }
                        })
                    : null,
                title: Text(b.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text(
                  b.supported ? b.subtitle : '${b.subtitle}（本应用不支持）',
                ),
              ),
            const SizedBox(height: 8),
            if (_running && queue != null) _progressCard(theme, scheme, queue),
            if (!_running)
              FilledButton.icon(
                onPressed: _selected.isEmpty ? null : _download,
                icon: const Icon(Icons.download),
                label: Text('下载选中的 ${_selected.length} 本'),
              ),
            if (_summary != null) ...<Widget>[
              const SizedBox(height: 12),
              // ⚠️ 这里原来只渲染了 errors —— 成功的时候整块是空的，
              // 用户点完下载看不到任何反馈（真机自测发现的）。
              Row(
                children: <Widget>[
                  Icon(
                    _summary!.failed == 0 ? Icons.check_circle : Icons.info,
                    size: 18,
                    color: _summary!.failed == 0
                        ? scheme.primary
                        : scheme.error,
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
                    style:
                        theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
            ],
          ],
        ],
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
                Text(_summary?.text ?? '下载中…', style: theme.textTheme.labelLarge),
                const Spacer(),
                TextButton(
                  onPressed: q.cancel,
                  child: const Text('取消'),
                ),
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
                      child: Text(
                        t.book.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                    if (t.state == SyncTaskState.running)
                      SizedBox(
                        width: 60,
                        child: LinearProgressIndicator(
                          value: t.progress,
                          minHeight: 4,
                        ),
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
