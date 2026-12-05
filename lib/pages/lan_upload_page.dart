import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/document.dart';
import '../models/remote_book.dart';
import '../services/crash_log.dart';
import '../services/lan_discovery.dart';
import '../services/lan_upload_server.dart';
import '../services/library_import.dart';
import '../services/storage_service.dart';
import 'lan_device_view.dart';
import 'opds_view.dart';

/// 局域网同步（v1.23.0 由「局域网传书」升级）
///
/// 两个页签共用**同一个** HTTP 服务实例：
/// - **收书**：电脑浏览器打开页面 → 拖文件 → 进文档库（v1.22.70 的行为，没变）
/// - **附近设备**：扫到别的桃花源阅读器 → 输配对码 → 浏览它的书库 → 下载
///
/// 为什么共用一个服务：端口只开一次，配对码只有一份，用户不用理解
/// "哪条链路是哪个服务"；而且被扫到时回的就是这个端口。
class LanUploadPage extends StatefulWidget {
  const LanUploadPage({super.key});

  @override
  State<LanUploadPage> createState() => _LanUploadPageState();
}

/// 一条收到记录
class _Received {
  _Received(this.name);

  final String name;
  String status = '处理中…';
  bool ok = false;
}

class _LanUploadPageState extends State<LanUploadPage>
    with SingleTickerProviderStateMixin {
  final LanUploadServer _server = LanUploadServer();
  late final TabController _tabs = TabController(length: 3, vsync: this);
  final LanDiscovery _discovery = LanDiscovery();

  /// 本机书库的内存快照
  ///
  /// 服务端处理 `/api/library` 时要**同步**返回，而 `StorageService.loadDocuments()`
  /// 是异步读盘的，所以在这里缓存一份；入库后刷新。
  List<Document> _books = const <Document>[];
  final List<_Received> _items = <_Received>[];
  String _url = '';
  String? _error;
  bool _starting = true;
  int _imported = 0;

  @override
  void initState() {
    super.initState();
    // 把书库挂给服务端：别的设备来拉书时读这里（服务端不依赖 StorageService）
    _server.libraryProvider = _localBooks;
    _server.bookPathOf = _localBookPath;
    _server
      ..onFile = _onFile
      ..onError = (String message) {
        CrashLog.mark('局域网传书[服务] $message');
        if (!mounted) return;
        setState(() => _error = message);
      };
    unawaited(_start());
  }

  /// 从别处收到书之后：累加计数、刷新书库快照（对端来拉时能看到新书）
  Future<void> _afterImport(int n) async {
    _imported += n;
    _books = await StorageService.instance.loadDocuments();
    if (mounted) setState(() {});
  }

  /// 本机书库 → 给对端看的书目（只给能读的格式）
  List<RemoteBook> _localBooks() {
    return <RemoteBook>[
      for (final Document d in _books)
        if (RemoteBook.supportedTypes.contains(d.type.ext))
          RemoteBook(
            id: d.id,
            title: d.title,
            type: d.type.ext,
            size: _sizeOf(d.path),
            progress: d.progress,
          ),
    ];
  }

  String? _localBookPath(String id) {
    for (final Document d in _books) {
      if (d.id == id) return d.path;
    }
    return null;
  }

  static int _sizeOf(String path) {
    try {
      final File f = File(path);
      return f.existsSync() ? f.lengthSync() : 0;
    } catch (_) {
      return 0;
    }
  }

  @override
  void dispose() {
    _tabs.dispose();
    unawaited(_discovery.stop());
    unawaited(_server.stop());
    super.dispose();
  }

  Future<void> _start() async {
    setState(() {
      _starting = true;
      _error = null;
    });
    try {
      _books = await StorageService.instance.loadDocuments();
      await _server.start();
      final String url = await _server.url();
      if (!mounted) return;
      setState(() {
        _url = url;
        _starting = false;
        _error = url.isEmpty ? '没取到局域网 IP，请确认手机连着 WiFi' : null;
      });
      CrashLog.mark('局域网同步[启动] port=${_server.port} url=$url');
      // 让别的设备能扫到我们（扫不到也不影响，界面有手动输入兜底）
      await _discovery.advertise(serverPort: _server.port);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _starting = false;
        _error = e.toString();
      });
    }
  }

  /// 收到文件：先落一条「处理中」，入库后改状态
  Future<void> _onFile(File file, String name) async {
    final _Received row = _Received(name);
    if (mounted) setState(() => _items.insert(0, row));
    try {
      final Document doc = await LibraryImport.importPath(file.path, name: name);
      _imported++;
      // 刷新快照：别的设备来拉书时能立刻看到刚收到的这本
      _books = await StorageService.instance.loadDocuments();
      CrashLog.mark('局域网传书[入库] ${doc.id}/${doc.title}');
      if (!mounted) return;
      setState(() {
        row.ok = true;
        row.status = '已入库';
      });
    } catch (e) {
      CrashLog.mark('局域网传书[入库失败] $name → $e');
      if (!mounted) return;
      setState(() {
        row.ok = false;
        row.status = '入库失败：$e';
      });
    }
  }

  Future<void> _stopAndClose() async {
    await _server.stop();
    if (!mounted) return;
    Navigator.of(context).pop(_imported);
  }

  @override
  Widget build(BuildContext context) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (bool didPop, Object? result) {
        if (didPop) return;
        unawaited(_stopAndClose());
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('局域网同步'),
          leading: IconButton(
            icon: const Icon(Icons.close),
            tooltip: '停止并返回',
            onPressed: () => unawaited(_stopAndClose()),
          ),
          bottom: TabBar(
            controller: _tabs,
            tabs: const <Widget>[
              Tab(text: '收书'),
              Tab(text: '附近设备'),
              Tab(text: 'BookOrbit'),
            ],
          ),
        ),
        body: TabBarView(
          controller: _tabs,
          children: <Widget>[
            _receiveTab(scheme),
            LanDeviceView(
              server: _server,
              onDownloaded: _afterImport,
            ),
            OpdsView(onDownloaded: _afterImport),
          ],
        ),
      ),
    );
  }

  /// 「收书」页签：电脑浏览器上传（v1.22.70 的行为，一处没改）
  Widget _receiveTab(ColorScheme scheme) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: <Widget>[
        if (_starting)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_url.isNotEmpty)
          _addressCard(scheme)
        else
          _errorCard(),
        const SizedBox(height: 12),
        _howtoCard(scheme),
        if (_items.isNotEmpty) ...<Widget>[
          const SizedBox(height: 16),
          Text('收到的文件', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          for (final _Received r in _items) _itemTile(r, scheme),
        ],
      ],
    );
  }

  Widget _addressCard(ColorScheme scheme) {
    return Card.filled(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.wifi_tethering, color: scheme.primary),
                const SizedBox(width: 8),
                Text('在电脑浏览器打开', style: Theme.of(context).textTheme.titleSmall),
              ],
            ),
            const SizedBox(height: 10),
            // 地址要能长按复制：这是这个页面最重要的一个字符串
            SelectableText(
              _url,
              style: TextStyle(
                fontSize: 20,
                fontFamily: 'monospace',
                fontWeight: FontWeight.w600,
                color: scheme.primary,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '手机和电脑必须在同一个 WiFi 下。关掉这个页面服务就停了。',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 10),
            Row(
              children: <Widget>[
                OutlinedButton.icon(
                  onPressed: () async {
                    await Clipboard.setData(ClipboardData(text: _url));
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(content: Text('地址已复制')),
                    );
                  },
                  icon: const Icon(Icons.copy, size: 18),
                  label: const Text('复制地址'),
                ),
                const SizedBox(width: 8),
                FilledButton.tonalIcon(
                  onPressed: () => unawaited(_stopAndClose()),
                  icon: const Icon(Icons.stop_circle_outlined, size: 18),
                  label: const Text('停止接收'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _errorCard() {
    return Card.filled(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(Icons.error_outline, color: Theme.of(context).colorScheme.error),
                const SizedBox(width: 8),
                const Text('服务没能启动'),
              ],
            ),
            const SizedBox(height: 8),
            Text(_error ?? '未知原因',
                style: Theme.of(context).textTheme.bodySmall),
            const SizedBox(height: 10),
            OutlinedButton(onPressed: () => unawaited(_start()), child: const Text('重试')),
          ],
        ),
      ),
    );
  }

  Widget _howtoCard(ColorScheme scheme) {
    return Card.outlined(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('怎么用', style: Theme.of(context).textTheme.titleSmall),
            const SizedBox(height: 8),
            Text(
              '1. 电脑连同一个 WiFi\n'
              '2. 浏览器打开上面的地址\n'
              '3. 把 PDF / EPUB / TXT 拖进去（可多选）\n'
              '4. 传完自动进手机文档库，回上一页就能看到',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Text(
              '只接收局域网内电脑发来的文件；传完点「停止接收」关掉服务。',
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.outline),
            ),
          ],
        ),
      ),
    );
  }

  Widget _itemTile(_Received r, ColorScheme scheme) {
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        r.ok ? Icons.check_circle_outline : Icons.error_outline,
        color: r.ok ? scheme.primary : scheme.error,
      ),
      title: Text(r.name, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(r.status),
    );
  }
}
