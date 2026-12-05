// 局域网同步的服务端 API（v1.23.0）
//
// 守的都是**安全边界**：没配对码不能列书目、不能下书；id 不能让路径穿越；
// 错码暴猜要被冷却。
//
// ⚠️ 这里**不能** `TestWidgetsFlutterBinding.ensureInitialized()`：
// 一旦初始化 binding，flutter_test 会把所有真实 HttpClient 请求拦掉返回 400，
// 本文件测的就是真实 HTTP（v1.22.70 踩过这个坑）。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tts_reader/models/remote_book.dart';
import 'package:tts_reader/services/lan_upload_server.dart';

void main() {
  late Directory dir;
  late LanUploadServer server;
  late int port;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('lan_sync_');
    // 造两本"书"：一本支持、一本不支持（模拟对端里有 cbz）
    File('${dir.path}/a.pdf').writeAsBytesSync(List<int>.generate(2048, (i) => i % 251));
    File('${dir.path}/b.cbz').writeAsBytesSync(<int>[1, 2, 3]);

    // 注意：闭包后面**不要**接 `..` 级联 —— 它会被解析成作用在闭包返回值上
    server = LanUploadServer()..deviceName = '测试机';
    server.libraryProvider = () => <RemoteBook>[
      const RemoteBook(id: 'id-a', title: '甲书', type: 'pdf', size: 2048),
      const RemoteBook(id: 'id-b', title: '乙书', type: 'cbz', size: 3),
    ];
    server.bookPathOf = (String id) => switch (id) {
      'id-a' => '${dir.path}/a.pdf',
      'id-b' => '${dir.path}/b.cbz',
      _ => null,
    };

    // 高端口段，避开常见的 8080 占用；再不行由 server 自己 +1 试
    // 随机高端口：多个测试文件并行/残留进程时，固定端口会偶发占用
    await server.start(preferredPort: 18000 + DateTime.now().microsecond % 1500);
    port = server.port;
  });

  tearDown(() async {
    await server.stop();
    try {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    } catch (_) {}
  });

  /// 原始字节版（下载大文件/二进制时必须用它：utf8 解码会改写字节）
  Future<(int, List<int>)> getBytes(String path, {String? code}) async {
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest req =
          await client.getUrl(Uri.parse('http://127.0.0.1:$port$path'));
      if (code != null) req.headers.set('X-Pair-Code', code);
      final HttpClientResponse res = await req.close();
      final List<int> bytes = <int>[];
      await for (final List<int> chunk in res) {
        bytes.addAll(chunk);
      }
      return (res.statusCode, bytes);
    } finally {
      client.close(force: true);
    }
  }

  Future<(int, String)> get(String path, {String? code}) async {
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest req =
          await client.getUrl(Uri.parse('http://127.0.0.1:$port$path'));
      if (code != null) req.headers.set('X-Pair-Code', code);
      final HttpClientResponse res = await req.close();
      final String body = await res.transform(utf8.decoder).join();
      return (res.statusCode, body);
    } finally {
      client.close(force: true);
    }
  }

  group('发现接口 /api/info', () {
    test('不需要配对码，只暴露应用标识与数量', () async {
      final (int code, String body) = await get('/api/info');
      expect(code, 200);
      final Map<String, dynamic> json =
          jsonDecode(body) as Map<String, dynamic>;
      expect(json['app'], 'taohuayuan');
      expect(json['name'], '测试机');
      expect(json['books'], 2);
      expect(json['needsCode'], true);
      // 书目**不能**从这里泄漏
      expect(body.contains('甲书'), false);
    });
  });

  group('书目 /api/library', () {
    test('没有配对码 → 401', () async {
      final (int code, _) = await get('/api/library');
      expect(code, 401);
    });

    test('配对码不对 → 401', () async {
      final (int code, _) = await get('/api/library', code: '000000');
      expect(code, 401);
    });

    test('配对码对 → 200，且只列出能读的格式', () async {
      final (int code, String body) =
          await get('/api/library', code: server.pairCode);
      expect(code, 200);
      final Map<String, dynamic> json =
          jsonDecode(body) as Map<String, dynamic>;
      final List<dynamic> books = json['books'] as List<dynamic>;
      expect(books.length, 1, reason: 'cbz 不该出现在列表里');
      expect((books.first as Map<String, dynamic>)['title'], '甲书');
    });

    test('换一个配对码后，旧的立刻失效', () async {
      final String old = server.pairCode;
      final String now = server.rotatePairCode();
      expect(now, isNot(old));
      expect((await get('/api/library', code: old)).$1, 401);
      expect((await get('/api/library', code: now)).$1, 200);
    });
  });

  group('下载 /api/book', () {
    test('没有配对码 → 401', () async {
      expect((await get('/api/book?id=id-a')).$1, 401);
    });

    test('带码能拿到完整字节', () async {
      final (int code, List<int> got) =
          await getBytes('/api/book?id=id-a', code: server.pairCode);
      expect(code, 200);
      final List<int> want = File('${dir.path}/a.pdf').readAsBytesSync();
      expect(got.length, want.length);
      expect(got, want, reason: '一个字节都不能变（二进制文件不能走文本解码）');
    });

    test('id 里带路径成分 → 400（不能穿越）', () async {
      for (final String bad in <String>['../etc/passwd', 'a/b', r'..\x', '']) {
        final (int code, _) = await get(
          '/api/book?id=${Uri.encodeQueryComponent(bad)}',
          code: server.pairCode,
        );
        expect(code, 400, reason: 'id="$bad" 应当被拒');
      }
    });

    test('不存在的 id → 404', () async {
      expect((await get('/api/book?id=nope', code: server.pairCode)).$1, 404);
    });
  });

  group('暴猜冷却', () {
    test('连续错码达到上限后 → 429，正确码也进不来', () async {
      for (int i = 0; i < LanUploadServer.maxBadPairAttempts; i++) {
        final (int code, _) = await get('/api/library', code: 'no');
        expect(code, 401,
            reason: '第 ${i + 1} 次仍应如实说"码错了"，不能一上来就限流');
      }
      // 达到上限后才开始冷却：下一次直接 429
      final (int blocked, _) = await get('/api/library', code: 'no');
      expect(blocked, 429);
      final (int alsoBlocked, _) =
          await get('/api/library', code: server.pairCode);
      expect(alsoBlocked, 429, reason: '冷却期内正确码也不行，防止边猜边试');
    });
  });

  group('不受影响的老路子', () {
    test('首页仍然免配对码可访问（浏览器上传页）', () async {
      final (int code, String body) = await get('/');
      expect(code, 200);
      expect(body.contains('传书到'), true);
    });
  });
}
