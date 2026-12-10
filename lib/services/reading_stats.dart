import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// 某一天的阅读量
class DailyReading {
  const DailyReading({required this.seconds, required this.chars});

  final int seconds;
  final int chars;

  Map<String, Object> toJson() => <String, Object>{'s': seconds, 'c': chars};

  static DailyReading? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final int s = raw['s'] is num ? (raw['s'] as num).toInt() : 0;
    final int c = raw['c'] is num ? (raw['c'] as num).toInt() : 0;
    if (s <= 0 && c <= 0) return null;
    return DailyReading(seconds: s, chars: c);
  }

  DailyReading plus(int sec, int chars) =>
      DailyReading(seconds: seconds + sec, chars: this.chars + chars);
}

/// 阅读统计（v1.29.0）
///
/// 「我的」页要显示总时长 / 阅读字数 / 已读本数 / 连续天数 / 热力图，
/// 而工程里原本**一条记录都没有** —— 所以这里从零建一套，只存必要的东西：
/// 按天的秒数与字数，保留一年。
///
/// 不做"读了哪本书、读到第几段"这类明细：那个用 `Document.progress` 就能还原，
/// 再存一份只会带来一致性麻烦。
class ReadingStats {
  ReadingStats._();

  static final ReadingStats instance = ReadingStats._();

  static const String _key = 'reading_stats';
  static const int maxDays = 400;

  /// 'yyyy-MM-dd' → 当日阅读量
  Map<String, DailyReading> _days = <String, DailyReading>{};

  /// 上一次记账的时间（用来算 delta，见 [noteAdvance]）
  DateTime? _lastAt;

  bool _loaded = false;

  Future<void> ensureLoaded() async {
    if (_loaded) return;
    final SharedPreferences sp = await SharedPreferences.getInstance();
    final String? raw = sp.getString(_key);
    if (raw != null && raw.isNotEmpty) {
      try {
        final Object? decoded = jsonDecode(raw);
        if (decoded is Map) {
          _days = <String, DailyReading>{};
          for (final MapEntry<dynamic, dynamic> e in decoded.entries) {
            final DailyReading? d = DailyReading.fromJson(e.value);
            if (e.key is String && d != null) _days[e.key as String] = d;
          }
        }
      } catch (_) {
        _days = <String, DailyReading>{};
      }
    }
    _loaded = true;
  }

  Future<void> _save() async {
    // 超过上限就丢最老的（按 key 排序即按日期）
    if (_days.length > maxDays) {
      final List<String> keys = _days.keys.toList()..sort();
      for (final String k in keys.take(_days.length - maxDays)) {
        _days.remove(k);
      }
    }
    final SharedPreferences sp = await SharedPreferences.getInstance();
    await sp.setString(_key, jsonEncode(<String, Object>{
      for (final MapEntry<String, DailyReading> e in _days.entries)
        e.key: e.value.toJson(),
    }));
  }

  static String dayKey(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-'
      '${t.month.toString().padLeft(2, '0')}-'
      '${t.day.toString().padLeft(2, '0')}';

  /// 记一笔阅读
  ///
  /// 由阅读页在**句子推进**时调用：既知道过了多少时间，也知道读了多少字。
  Future<void> noteAdvance({
    required DateTime at,
    required int chars,
  }) async {
    final DateTime? last = _lastAt;
    _lastAt = at;
    int sec = 0;
    if (last != null) {
      final int delta = at.difference(last).inSeconds;
      // 超过 2 分钟不算连续阅读（多半是暂停后回来，或者锁屏过）——
      // 直接累加会把"挂机一整天"算成阅读时长。
      if (delta > 0 && delta <= 120) sec = delta;
    }
    if (sec == 0 && chars <= 0) return;
    await ensureLoaded();
    final String key = dayKey(at);
    final DailyReading cur =
        _days[key] ?? const DailyReading(seconds: 0, chars: 0);
    _days[key] = cur.plus(sec, chars);
    await _save();
  }

  /// 停止朗读/离开页面时清掉"上次时间"，避免下次回来把间隔算进去
  void pauseClock() => _lastAt = null;

  int get totalSeconds =>
      _days.values.fold(0, (int a, DailyReading b) => a + b.seconds);

  int get totalChars =>
      _days.values.fold(0, (int a, DailyReading b) => a + b.chars);

  /// 连续阅读天数（今天没读就看昨天，昨天也没有就是 0）
  int streakDays([DateTime? now]) {
    final DateTime today = now ?? DateTime.now();
    int streak = 0;
    DateTime cursor = DateTime(today.year, today.month, today.day);
    // 「读过」= 有时长**或**有字数（只记了字数的那天也算读过，见 noteAdvance）
    bool read(DateTime d) {
      final DailyReading? r = _days[dayKey(d)];
      return r != null && (r.seconds > 0 || r.chars > 0);
    }

    // 今天没读不算断：从昨天往前数（很多人是晚上读，白天看不算断）
    if (!read(cursor)) {
      cursor = cursor.subtract(const Duration(days: 1));
    }
    for (int i = 0; i < 400; i++) {
      if (!read(cursor)) break;
      streak++;
      cursor = cursor.subtract(const Duration(days: 1));
    }
    return streak;
  }

  /// 热力图数据：最近 [weeks] 周，按列（周）× 行（周一~周日）排
  ///
  /// 返回的是每天的**等级** 0~4（0 = 没读），界面自己决定颜色。
  /// 用等级而不是原始秒数：不同人阅读速度差别很大，绝对值没有可比性。
  List<List<int>> heatmap({int weeks = 13, DateTime? now}) {
    final DateTime today = now ?? DateTime.now();
    final DateTime end = DateTime(today.year, today.month, today.day);
    // 对齐到本周周日，保证最后一列是完整的一周
    final int weekday = end.weekday % 7; // 周日 = 0
    final DateTime lastSunday = end.add(Duration(days: 7 - weekday - 1));
    final DateTime start = lastSunday.subtract(Duration(days: weeks * 7 - 1));

    // 先收集每个格子的秒数，再按分位切等级
    final List<int> values = <int>[];
    final List<DateTime> dates = <DateTime>[];
    for (int i = 0; i < weeks * 7; i++) {
      final DateTime d = start.add(Duration(days: i));
      dates.add(d);
      values.add(d.isAfter(end) ? -1 : (_days[dayKey(d)]?.seconds ?? 0));
    }
    final List<int> positive = values.where((int v) => v > 0).toList()..sort();
    int levelOf(int sec) {
      if (sec <= 0) return 0;
      if (positive.isEmpty) return 1;
      // 分位：25% / 50% / 75% 对应 1/2/3，超过 75% 是 4
      final double rank = positive.where((int v) => v <= sec).length /
          positive.length;
      if (rank <= 0.25) return 1;
      if (rank <= 0.5) return 2;
      if (rank <= 0.75) return 3;
      return 4;
    }

    final List<List<int>> cols = <List<int>>[];
    for (int w = 0; w < weeks; w++) {
      final List<int> col = <int>[];
      for (int d = 0; d < 7; d++) {
        final int idx = w * 7 + d;
        final int v = values[idx];
        col.add(v < 0 ? -1 : levelOf(v));
      }
      cols.add(col);
    }
    return cols;
  }

  /// 最近 7 天的秒数（"查看详情"里画柱状图用）
  List<({DateTime day, int seconds, int chars})> recentDays({int count = 7}) {
    final DateTime today = DateTime.now();
    final List<({DateTime day, int seconds, int chars})> out =
        <({DateTime day, int seconds, int chars})>[];
    for (int i = count - 1; i >= 0; i--) {
      final DateTime d = DateTime(today.year, today.month, today.day)
          .subtract(Duration(days: i));
      final DailyReading? r = _days[dayKey(d)];
      out.add((day: d, seconds: r?.seconds ?? 0, chars: r?.chars ?? 0));
    }
    return out;
  }

  /// 测试用：直接塞数据 / 清空
  Future<void> debugSet(Map<String, DailyReading> days) async {
    _days = Map<String, DailyReading>.of(days);
    _loaded = true;
    await _save();
  }

  Future<void> debugClear() async {
    _days = <String, DailyReading>{};
    _lastAt = null;
    _loaded = true;
    await _save();
  }
}

/// 人读的时长：`6分` / `1小时23分` / `12秒`
String formatReadingDuration(int seconds) {
  if (seconds <= 0) return '0分';
  if (seconds < 60) return '$seconds秒';
  final int minutes = seconds ~/ 60;
  if (minutes < 60) return '$minutes分';
  final int hours = minutes ~/ 60;
  final int rest = minutes % 60;
  return rest == 0 ? '$hours小时' : '$hours小时$rest分';
}

/// 人读的字数：`89.8万字` / `1.2亿` / `3200字`
String formatReadingChars(int chars) {
  if (chars <= 0) return '0字';
  if (chars < 10000) return '$chars字';
  if (chars < 100000000) {
    final double wan = chars / 10000;
    return '${wan.toStringAsFixed(wan >= 100 ? 0 : 1)}万字';
  }
  final double yi = chars / 100000000;
  return '${yi.toStringAsFixed(1)}亿字';
}
