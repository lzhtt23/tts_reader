// 下载队列 + 局域网客户端（v1.23.0）
//
// 客户端那部分打**真实本地 HTTP 服务**（起一个 LanUploadServer 当"对端"），
// 队列那部分用注入的 fake 下载器（要精确控制成功/失败/并发/取消）。
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tts_reader/models/remote_book.dart';
import 'package:tts_reader/services/lan_sync_client.dart';
import 'package:tts_reader/services/lan_upload_server.dart';
import 'package:tts_reader/services/storage_service.dart';
import 'package:tts_reader/services/sync_download_queue.dart';

void main() {
  // ⚠️ 不初始化 TestWidgetsFlutterBinding：会拦截真实 HTTP
  group('LanSyncClient', () {
    late Directory dir;
    late LanUploadServer server;
    late String baseUrl;

    setUp(() async {
      SharedPreferences.setMockInitialValues(<String, Object>{});
      StorageService.instance.resetForTest();
      await StorageService.instance.init();

      dir = Directory.systemTemp.createTempSync('sync_client_');
      File('${dir.path}/a.pdf').writeAsBytesSync(<int>[1, 2, 3, 4, 5]);

      server = LanUploadServer()..deviceName = '对端手机';
      server.libraryProvider = () => <RemoteBook>[
            const RemoteBook(id: 'id-a', title: '甲书', type: 'pdf', size: 5),
          ];
      server.bookPathOf = (String id) => id == 'id-a' ? '${dir.path}/a.pdf' : null;
      await server.start(preferredPort: 19500 + DateTime.now().microsecond % 1500);
      baseUrl = 'http://127.0.0.1:${server.port}';
    });

    tearDown(() async {
      await server.stop();
      try {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('info 能确认对方身份', () async {
      final LanSyncClient client =
          LanSyncClient(baseUrl: baseUrl, pairCode: server.pairCode);
      final ({String name, int books}) info = await client.info();
      expect(info.name, '对端手机');
      expect(info.books, 1);
    });

    test('地址不是本应用 → 明确报错', () async {
      // 指向一个随便的端口（连不上）也应当给出可读的错，而不是原始异常
      final LanSyncClient client = LanSyncClient(
        baseUrl: 'http://127.0.0.1:1',
        pairCode: 'x',
        timeout: const Duration(milliseconds: 600),
      );
      await expectLater(
        client.info(),
        throwsA(isA<LanSyncException>()),
      );
    });

    test('配对码不对 → 抛出"配对码不对"', () async {
      final LanSyncClient client =
          LanSyncClient(baseUrl: baseUrl, pairCode: '000000');
      await expectLater(
        client.library(),
        throwsA(predicate((Object e) =>
            e is LanSyncException && e.message.contains('配对码'))),
      );
    });

    test('拉书目成功', () async {
      final LanSyncClient client =
          LanSyncClient(baseUrl: baseUrl, pairCode: server.pairCode);
      final List<RemoteBook> books = await client.library();
      expect(books.length, 1);
      expect(books.first.title, '甲书');
      expect(books.first.supported, isTrue);
    });

    test('下载会写到磁盘、字节一致、进度回调被调用', () async {
      final LanSyncClient client =
          LanSyncClient(baseUrl: baseUrl, pairCode: server.pairCode);
      final String target = '${dir.path}/got.pdf';
      int progressCalls = 0;
      final int bytes = await client.download(
        id: 'id-a',
        targetPath: target,
        onProgress: (int got, int total) {
          progressCalls++;
        },
      );
      expect(bytes, 5);
      expect(File(target).readAsBytesSync(), <int>[1, 2, 3, 4, 5]);
      expect(progressCalls, greaterThan(0));
    });

    test('下载时可取消，且不会留下半个文件', () async {
      final LanSyncClient client =
          LanSyncClient(baseUrl: baseUrl, pairCode: server.pairCode);
      final String target = '${dir.path}/cancelled.pdf';
      await expectLater(
        client.download(
          id: 'id-a',
          targetPath: target,
          isCancelled: () => true, // 第一个 chunk 就取消
        ),
        throwsA(isA<LanSyncException>()),
      );
      expect(File(target).existsSync(), isFalse);
    });
  });

  group('SyncDownloadQueue', () {
    List<RemoteBook> books(int n) => <RemoteBook>[
          for (int i = 0; i < n; i++)
            RemoteBook(id: 'b$i', title: '书$i', type: 'txt', size: 1),
        ];

    test('全部成功 → 汇总 ok=n', () async {
      final SyncDownloadQueue q = SyncDownloadQueue(
        downloader: (RemoteBook b, String path,
                {void Function(int, int)? onProgress,
                bool Function()? isCancelled}) async {
          File(path).writeAsStringSync('x');
          return 1;
        },
      );
      final SyncSummary s = await q.run(books(3));
      expect(s.ok, 3);
      expect(s.failed, 0);
      expect(q.tasks.every((SyncDownloadTask t) => t.state == SyncTaskState.done),
          isTrue);
    });

    test('单条失败会重试一次，仍失败才记失败', () async {
      int attempts = 0;
      final SyncDownloadQueue q = SyncDownloadQueue(
        maxRetries: 1,
        retryDelay: const Duration(milliseconds: 10),
        downloader: (RemoteBook b, String path,
                {void Function(int, int)? onProgress,
                bool Function()? isCancelled}) async {
          attempts++;
          throw const SocketException('boom');
        },
      );
      final SyncSummary s = await q.run(books(1));
      expect(s.failed, 1);
      expect(attempts, 2, reason: '1 次原始 + 1 次重试');
      expect(q.tasks.first.error, isNotNull);
    });

    test('并发不超过上限', () async {
      int running = 0;
      int peak = 0;
      final SyncDownloadQueue q = SyncDownloadQueue(
        concurrency: 2,
        downloader: (RemoteBook b, String path,
                {void Function(int, int)? onProgress,
                bool Function()? isCancelled}) async {
          running++;
          peak = running > peak ? running : peak;
          await Future<void>.delayed(const Duration(milliseconds: 30));
          running--;
          File(path).writeAsStringSync('x');
          return 1;
        },
      );
      await q.run(books(6));
      expect(peak, lessThanOrEqualTo(2), reason: '家用 WiFi 上并发要压住');
    });

    test('取消后不再开始新的条目', () async {
      final SyncDownloadQueue q = SyncDownloadQueue(
        concurrency: 1,
        maxRetries: 0,
        downloader: (RemoteBook b, String path,
                {void Function(int, int)? onProgress,
                bool Function()? isCancelled}) async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          if (isCancelled?.call() == true) {
            throw LanSyncException('已取消');
          }
          File(path).writeAsStringSync('x');
          return 1;
        },
      );
      final Future<SyncSummary> fut = q.run(books(5));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      q.cancel();
      final SyncSummary s = await fut;
      expect(s.ok + s.failed + s.cancelled, 5);
      expect(s.cancelled, greaterThan(0), reason: '剩下的应当标成已取消');
    });

    test('空文件算失败（避免坏书进库）', () async {
      final SyncDownloadQueue q = SyncDownloadQueue(
        maxRetries: 0,
        downloader: (RemoteBook b, String path,
                {void Function(int, int)? onProgress,
                bool Function()? isCancelled}) async {
          File(path).writeAsStringSync('');
          return 0;
        },
      );
      final SyncSummary s = await q.run(books(1));
      expect(s.failed, 1);
    });
  });
}
