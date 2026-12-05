import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/remote_book.dart';

/// 访问**另一台**桃花源阅读器的书库（v1.23.0）
///
/// 对应服务端的三条 API：
/// - `GET /api/info`      发现后确认身份
/// - `GET /api/library`   书目（需要配对码）
/// - `GET /api/book?id=`  下载（需要配对码）
///
/// 只依赖 `dart:io` 的 HttpClient：和 `LanUploadServer` 对称，
/// 不引第三方库，也方便在测试里打真实本地服务。
class LanSyncClient {
  LanSyncClient({
    required this.baseUrl,
    required this.pairCode,
    this.timeout = const Duration(seconds: 12),
  });

  /// `http://192.168.1.7:8080`（不带尾斜杠也行）
  final String baseUrl;

  /// 对方页面上显示的 6 位配对码
  final String pairCode;

  final Duration timeout;

  String get _base => baseUrl.endsWith('/')
      ? baseUrl.substring(0, baseUrl.length - 1)
      : baseUrl;

  HttpClient _client() {
    final HttpClient client = HttpClient()..connectionTimeout = timeout;
    return client;
  }

  /// 确认对方是本应用；返回设备名与书本数
  Future<({String name, int books})> info() async {
    final HttpClient client = _client();
    try {
      final HttpClientRequest req =
          await client.getUrl(Uri.parse('$_base/api/info')).timeout(timeout);
      final HttpClientResponse res = await req.close().timeout(timeout);
      if (res.statusCode != 200) {
        throw LanSyncException('对方不是桃花源阅读器（HTTP ${res.statusCode}）');
      }
      final String body =
          await res.transform(utf8.decoder).join().timeout(timeout);
      final Object? decoded = jsonDecode(body);
      if (decoded is! Map) throw LanSyncException('响应格式不对');
      if (decoded['app'] != 'taohuayuan') {
        throw LanSyncException('这个地址不是桃花源阅读器');
      }
      final Object? books = decoded['books'];
      return (
        name: decoded['name'] is String ? decoded['name'] as String : '设备',
        books: books is num ? books.toInt() : 0,
      );
    } on SocketException catch (e) {
      throw LanSyncException('连不上对方：${e.message}');
    } on TimeoutException {
      throw LanSyncException('对方没响应（超时）');
    } finally {
      client.close(force: true);
    }
  }

  /// 拉书目
  Future<List<RemoteBook>> library() async {
    final HttpClient client = _client();
    try {
      final HttpClientRequest req =
          await client.getUrl(Uri.parse('$_base/api/library')).timeout(timeout);
      req.headers.set('X-Pair-Code', pairCode);
      final HttpClientResponse res = await req.close().timeout(timeout);
      if (res.statusCode == HttpStatus.unauthorized) {
        throw LanSyncException('配对码不对');
      }
      if (res.statusCode == HttpStatus.tooManyRequests) {
        throw LanSyncException('配对码错误次数过多，稍后再试');
      }
      if (res.statusCode != 200) {
        throw LanSyncException('拉书目失败（HTTP ${res.statusCode}）');
      }
      final String body =
          await res.transform(utf8.decoder).join().timeout(timeout);
      final Object? decoded = jsonDecode(body);
      if (decoded is! Map) throw LanSyncException('响应格式不对');
      final Object? books = decoded['books'];
      if (books is! List) return const <RemoteBook>[];
      return <RemoteBook>[
        for (final Object? raw in books)
          if (RemoteBook.fromJson(raw) != null) RemoteBook.fromJson(raw)!,
      ];
    } on SocketException catch (e) {
      throw LanSyncException('连接断开：${e.message}');
    } on TimeoutException {
      throw LanSyncException('拉书目超时');
    } finally {
      client.close(force: true);
    }
  }

  /// 下载一本书到 [targetPath]
  ///
  /// 流式写盘（大文件不进内存）；写完后**核对字节数**——局域网断开时
  /// `addStream` 可能只写了一半而不报错，那种文件进库后是坏书。
  Future<int> download({
    required String id,
    required String targetPath,
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final HttpClient client = _client();
    IOSink? sink;
    // 只有走到"校验通过"才算完成；其余情况（取消/超时/字节数不符）都要删掉半成品，
    // 否则临时目录里会堆积一堆坏书，且调用方以为拿到了文件
    bool completed = false;
    try {
      final Uri uri = Uri.parse(
        '$_base/api/book?id=${Uri.encodeQueryComponent(id)}',
      );
      final HttpClientRequest req = await client.getUrl(uri).timeout(timeout);
      req.headers.set('X-Pair-Code', pairCode);
      final HttpClientResponse res = await req.close().timeout(timeout);
      if (res.statusCode == HttpStatus.unauthorized) {
        throw LanSyncException('配对码不对');
      }
      if (res.statusCode != 200) {
        throw LanSyncException('下载失败（HTTP ${res.statusCode}）');
      }
      final int total = res.contentLength;
      final File out = File(targetPath);
      out.parent.createSync(recursive: true);
      sink = out.openWrite();
      int received = 0;
      await for (final List<int> chunk in res) {
        if (isCancelled?.call() == true) {
          throw LanSyncException('已取消');
        }
        received += chunk.length;
        sink.add(chunk);
        onProgress?.call(received, total);
      }
      await sink.flush();
      await sink.close();
      sink = null;

      if (total > 0 && received != total) {
        try {
          out.deleteSync();
        } catch (_) {}
        throw LanSyncException('文件不完整（$received / $total 字节）');
      }
      if (received == 0) {
        try {
          out.deleteSync();
        } catch (_) {}
        throw LanSyncException('对方返回了空文件');
      }
      completed = true;
      return received;
    } on SocketException catch (e) {
      throw LanSyncException('下载中断：${e.message}');
    } on TimeoutException {
      throw LanSyncException('下载超时');
    } finally {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      client.close(force: true);
      if (!completed) {
        try {
          final File f = File(targetPath);
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
    }
  }
}

/// 局域网同步中的可预期错误（界面直接显示 message）
class LanSyncException implements Exception {
  LanSyncException(this.message);

  final String message;

  @override
  String toString() => message;
}
