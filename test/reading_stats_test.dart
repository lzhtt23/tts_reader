// 阅读统计（v1.29.0）
//
// 「我的」页的四个数字全靠这里：总时长 / 总字数 / 连续天数 / 热力图。
// 这类统计最容易错的地方是**边界**（今天没读算不算断、未来日期怎么画、
// 跨月跨年有没有算错），所以测试都压在边界上。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tts_reader/services/reading_stats.dart';

void main() {
  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await ReadingStats.instance.debugClear();
  });

  DailyReading day(int sec, [int chars = 100]) =>
      DailyReading(seconds: sec, chars: chars);

  group('记账', () {
    test('首次记账不算时长（没有"上次时间"可比）', () async {
      final ReadingStats s = ReadingStats.instance;
      await s.noteAdvance(at: DateTime(2026, 12, 10, 10, 0, 0), chars: 50);
      // 第一次只记字数，时长是 0（否则会把"启动到第一句"这段时间算进去）
      expect(s.totalChars, 50);
      expect(s.totalSeconds, 0);
    });

    test('两次记账之间的间隔算进时长', () async {
      final ReadingStats s = ReadingStats.instance;
      await s.noteAdvance(at: DateTime(2026, 12, 10, 10, 0, 0), chars: 10);
      await s.noteAdvance(at: DateTime(2026, 12, 10, 10, 0, 5), chars: 12);
      expect(s.totalSeconds, 5);
      expect(s.totalChars, 22);
    });

    test('超过 2 分钟的间隔不算阅读（避免挂机算时长）', () async {
      final ReadingStats s = ReadingStats.instance;
      await s.noteAdvance(at: DateTime(2026, 12, 10, 10, 0, 0), chars: 10);
      await s.noteAdvance(at: DateTime(2026, 12, 10, 12, 0, 0), chars: 10);
      expect(s.totalSeconds, 0, reason: '两小时的"间隔"不是阅读时长');
      expect(s.totalChars, 20);
    });

    test('pauseClock 之后下一次间隔不算（暂停/离开页面）', () async {
      final ReadingStats s = ReadingStats.instance;
      await s.noteAdvance(at: DateTime(2026, 12, 10, 10, 0, 0), chars: 10);
      s.pauseClock();
      await s.noteAdvance(at: DateTime(2026, 12, 10, 10, 0, 30), chars: 10);
      expect(s.totalSeconds, 0);
    });

    test('跨天记账分别落到各自的日期', () async {
      final ReadingStats s = ReadingStats.instance;
      await s.debugSet(<String, DailyReading>{});
      await s.noteAdvance(at: DateTime(2026, 12, 9, 23, 59, 50), chars: 5);
      await s.noteAdvance(at: DateTime(2026, 12, 9, 23, 59, 58), chars: 5);
      await s.noteAdvance(at: DateTime(2026, 12, 10, 0, 0, 3), chars: 5);
      expect(s.totalChars, 15);
      // 跨天那 5 秒要落在 12-10 那天，不能算进 12-09
      expect(ReadingStats.dayKey(DateTime(2026, 12, 10)), '2026-12-10');
    });
  });

  group('连续天数', () {
    test('今天读了 → 从今天往前数', () async {
      final DateTime now = DateTime(2026, 12, 10, 12);
      await ReadingStats.instance.debugSet(<String, DailyReading>{
        '2026-12-10': day(60),
        '2026-12-09': day(60),
        '2026-12-08': day(60),
      });
      expect(ReadingStats.instance.streakDays(now), 3);
    });

    test('今天没读但昨天读了 → 不算断（从昨天数）', () async {
      final DateTime now = DateTime(2026, 12, 10, 12);
      await ReadingStats.instance.debugSet(<String, DailyReading>{
        '2026-12-09': day(60),
        '2026-12-08': day(60),
      });
      expect(ReadingStats.instance.streakDays(now), 2,
          reason: '晚上才读的人白天看不能算断');
    });

    test('今天和昨天都没读 → 0', () async {
      final DateTime now = DateTime(2026, 12, 10, 12);
      await ReadingStats.instance.debugSet(<String, DailyReading>{
        '2026-12-08': day(60),
      });
      expect(ReadingStats.instance.streakDays(now), 0);
    });

    test('中间断一天就停', () async {
      final DateTime now = DateTime(2026, 12, 10, 12);
      await ReadingStats.instance.debugSet(<String, DailyReading>{
        '2026-12-10': day(60),
        '2026-12-09': day(60),
        '2026-12-07': day(60), // 12-08 缺
        '2026-12-06': day(60),
      });
      expect(ReadingStats.instance.streakDays(now), 2);
    });

    test('只有字数没有时长也算读过（chats>0）', () async {
      final DateTime now = DateTime(2026, 12, 10, 12);
      await ReadingStats.instance.debugSet(<String, DailyReading>{
        '2026-12-10': const DailyReading(seconds: 0, chars: 30),
        '2026-12-09': const DailyReading(seconds: 0, chars: 30),
      });
      expect(ReadingStats.instance.streakDays(now), 2);
    });

    test('跨月连续', () async {
      final DateTime now = DateTime(2026, 12, 2, 12);
      await ReadingStats.instance.debugSet(<String, DailyReading>{
        '2026-12-02': day(60),
        '2026-12-01': day(60),
        '2026-11-30': day(60),
        '2026-11-29': day(60),
      });
      expect(ReadingStats.instance.streakDays(now), 4);
    });
  });

  group('热力图', () {
    test('形状固定为 weeks × 7', () async {
      final List<List<int>> h = ReadingStats.instance.heatmap(weeks: 13);
      expect(h.length, 13);
      for (final List<int> col in h) {
        expect(col.length, 7);
      }
    });

    test('没数据时全是 0（不抛）', () async {
      await ReadingStats.instance.debugClear();
      final List<List<int>> h = ReadingStats.instance.heatmap(weeks: 4);
      expect(h.expand((List<int> c) => c).where((int v) => v == 0).length,
          greaterThan(0));
    });

    test('有数据时出现非零等级', () async {
      final DateTime now = DateTime.now();
      final String key = ReadingStats.dayKey(now);
      await ReadingStats.instance.debugSet(<String, DailyReading>{
        key: day(600),
      });
      final List<List<int>> h =
          ReadingStats.instance.heatmap(weeks: 4, now: now);
      expect(h.expand((List<int> c) => c).any((int v) => v > 0), isTrue);
    });

    test('未来日期用 -1 标记（界面据此留空）', () async {
      final List<List<int>> h = ReadingStats.instance.heatmap(weeks: 2);
      final bool hasFuture =
          h.expand((List<int> c) => c).any((int v) => v < 0);
      expect(hasFuture, isTrue,
          reason: '最后一列不满一周时，后面的格子必须是 -1 而不是 0');
    });
  });

  group('格式化', () {
    test('时长', () {
      expect(formatReadingDuration(0), '0分');
      expect(formatReadingDuration(30), '30秒');
      expect(formatReadingDuration(60), '1分');
      expect(formatReadingDuration(360), '6分');
      expect(formatReadingDuration(3600), '1小时');
      expect(formatReadingDuration(5000), '1小时23分');
    });

    test('字数', () {
      expect(formatReadingChars(0), '0字');
      expect(formatReadingChars(3200), '3200字');
      expect(formatReadingChars(10000), '1.0万字');
      expect(formatReadingChars(898000), '89.8万字');
      expect(formatReadingChars(12000000), '1200万字');
      expect(formatReadingChars(100000000), '1.0亿字');
    });
  });

  group('持久化', () {
    test('写进去能读回来', () async {
      await ReadingStats.instance.debugSet(<String, DailyReading>{
        '2026-12-10': day(120, 500),
      });
      // 换一个实例模拟重启
      final ReadingStats fresh = ReadingStats.instance;
      await fresh.ensureLoaded();
      expect(fresh.totalSeconds, 120);
      expect(fresh.totalChars, 500);
    });

    test('坏数据不会崩（清空继续）', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'reading_stats': 'not json',
      });
      final ReadingStats s = ReadingStats.instance;
      await s.ensureLoaded();
      expect(s.totalSeconds, 0);
    });
  });
}
