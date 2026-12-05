import 'dart:async';
import 'dart:io';

import '../models/document.dart';
import '../models/remote_book.dart';
import 'lan_sync_client.dart';
import 'library_import.dart';

/// 一条下载任务的状态
enum SyncTaskState { pending, running, done, failed, cancelled }

/// 下载队列里的一条
class SyncDownloadTask {
  SyncDownloadTask(this.book);

  final RemoteBook book;
  SyncTaskState state = SyncTaskState.pending;

  /// 已接收 / 总字节（total 可能是 -1：对方没给 Content-Length）
  int received = 0;
  int total = -1;

  /// 导入后的文档（成功时非空）
  Document? imported;

  /// 失败原因（给用户看的一句话）
  String? error;

  /// 0~1；total 未知时返回 null（界面用不确定进度条）
  double? get progress {
    if (total <= 0) return null;
    return (received / total).clamp(0.0, 1.0);
  }
}

/// 一次同步的结果
class SyncSummary {
  const SyncSummary({
    required this.ok,
    required this.failed,
    required this.cancelled,
    required this.errors,
  });

  final int ok;
  final int failed;
  final int cancelled;
  final List<String> errors;

  String get text {
    final List<String> parts = <String>['成功 $ok 本'];
    if (failed > 0) parts.add('失败 $failed 本');
    if (cancelled > 0) parts.add('取消 $cancelled 本');
    return parts.join(' · ');
  }
}

/// 按 [RemoteBook] 把文件取到 [targetPath]；返回写入字节数
typedef SyncDownloader = Future<int> Function(
  RemoteBook book,
  String targetPath, {
  void Function(int received, int total)? onProgress,
  bool Function()? isCancelled,
});

/// 下载队列（v1.23.0）
///
/// 为什么单独抽出来：界面里最烦的是"边下边刷状态 + 并发别太多 + 单条失败重试"，
/// 这些逻辑放在 State 里会变成一坨 setState。这里做成纯 Dart 类，可以单测。
///
/// 默认并发 2：家用 WiFi 上再高容易把对方手机拖慢（它是用手机当服务器）。
class SyncDownloadQueue {
  SyncDownloadQueue({
    required this.downloader,
    this.concurrency = 2,
    this.maxRetries = 1,
    this.retryDelay = const Duration(milliseconds: 300),
  });

  /// 真实实现见 [LanSyncClient.download]
  final SyncDownloader downloader;

  final int concurrency;
  final int maxRetries;
  final Duration retryDelay;

  final List<SyncDownloadTask> tasks = <SyncDownloadTask>[];

  bool _cancelled = false;

  /// 每次状态变化都会回调（界面据此重建）
  void Function()? onChanged;

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    onChanged?.call();
  }

  /// 跑一批；返回汇总。已取消的任务不再开始新的。
  Future<SyncSummary> run(Iterable<RemoteBook> books) async {
    _cancelled = false;
    tasks
      ..clear()
      ..addAll(books.map(SyncDownloadTask.new));
    onChanged?.call();

    final List<SyncDownloadTask> pending =
        tasks.where((SyncDownloadTask t) => t.state == SyncTaskState.pending).toList();

    int next = 0;
    Future<void> worker() async {
      while (true) {
        if (_cancelled) return;
        final int index = next++;
        if (index >= pending.length) return;
        await _runOne(pending[index]);
      }
    }

    final int workers = concurrency.clamp(1, 4);
    await Future.wait(<Future<void>>[
      for (int i = 0; i < workers; i++) worker(),
    ]);

    // 没轮到就被取消的
    for (final SyncDownloadTask t in tasks) {
      if (t.state == SyncTaskState.pending) {
        t.state = SyncTaskState.cancelled;
      }
    }
    onChanged?.call();

    return SyncSummary(
      ok: tasks.where((SyncDownloadTask t) => t.state == SyncTaskState.done).length,
      failed:
          tasks.where((SyncDownloadTask t) => t.state == SyncTaskState.failed).length,
      cancelled: tasks
          .where((SyncDownloadTask t) => t.state == SyncTaskState.cancelled)
          .length,
      errors: <String>[
        for (final SyncDownloadTask t in tasks)
          if (t.state == SyncTaskState.failed && t.error != null)
            '${t.book.title}：${t.error}',
      ],
    );
  }

  Future<void> _runOne(SyncDownloadTask task) async {
    if (_cancelled) {
      task.state = SyncTaskState.cancelled;
      return;
    }
    task.state = SyncTaskState.running;
    task.received = 0;
    task.total = -1;
    task.error = null;
    onChanged?.call();

    final Directory dir = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}lan_sync',
    );
    if (!dir.existsSync()) dir.createSync(recursive: true);
    final String ext = task.book.type.isEmpty ? 'bin' : task.book.type;
    final String target =
        '${dir.path}${Platform.pathSeparator}${DateTime.now().microsecondsSinceEpoch}'
        '_${tasks.indexOf(task)}.$ext';

    for (int attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        final int bytes = await downloader(
          task.book,
          target,
          onProgress: (int got, int total) {
            task.received = got;
            task.total = total;
            onChanged?.call();
          },
          isCancelled: () => _cancelled,
        );
        if (_cancelled) {
          _deleteQuietly(target);
          task.state = SyncTaskState.cancelled;
          onChanged?.call();
          return;
        }
        if (bytes <= 0) throw LanSyncException('空文件');
        // 交给统一入库链路：复制进书库、生成 Document、写进文档库
        task.imported = await LibraryImport.importPath(
          target,
          name: '${task.book.title}.$ext',
        );
        task.state = SyncTaskState.done;
        onChanged?.call();
        return;
      } catch (e) {
        _deleteQuietly(target);
        final bool last = attempt >= maxRetries;
        if (last) {
          task.state = _cancelled ? SyncTaskState.cancelled : SyncTaskState.failed;
          task.error = _brief(e);
          onChanged?.call();
          return;
        }
        await Future<void>.delayed(retryDelay);
      }
    }
  }

  static void _deleteQuietly(String path) {
    try {
      final File f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  static String _brief(Object error) {
    final String text = error is LanSyncException
        ? error.message
        : error.toString().replaceFirst('Exception: ', '');
    return text.length > 120 ? '${text.substring(0, 120)}…' : text;
  }
}
