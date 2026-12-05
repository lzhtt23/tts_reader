import '../models/structured_document.dart';

/// 一条检索命中（v1.26.0）
///
/// 粒度是**句**：阅读器的一切都建立在 (章, 段, 句) 坐标上，
/// 命中句就够定位、跳转、做上下文。
class SearchHit {
  const SearchHit({
    required this.documentId,
    required this.documentTitle,
    required this.chapter,
    required this.paragraph,
    required this.sentence,
    required this.chapterTitle,
    required this.text,
    required this.before,
    required this.after,
    required this.termStart,
    required this.termEnd,
  });

  final String documentId;
  final String documentTitle;
  final int chapter;
  final int paragraph;
  final int sentence;

  /// 章标题（有的书没有，就用空串，界面回退成「第 N 章」）
  final String chapterTitle;

  /// 命中句原文
  final String text;

  /// 前后各一句，供界面显示上下文（首/末句为空串）
  final String before;
  final String after;

  /// 命中词在 [text] 里的位置（半开区间）
  final int termStart;
  final int termEnd;

  /// 位置摘要：第 3 章 第 12 段
  String get location {
    final String ch = chapterTitle.isEmpty ? '第 ${chapter + 1} 章' : chapterTitle;
    return '$ch · 第 ${paragraph + 1} 段';
  }
}

/// 某个词在全书里的统计
///
/// 「首次出现」这一条比搜索本身更值钱：概念的定义通常就在首现处。
class WordStats {
  const WordStats({
    required this.total,
    required this.byChapter,
    this.first,
  });

  /// 命中句数（同一句出现两次也只算一处，避免虚高）
  final int total;

  /// 章号 → 命中句数
  final Map<int, int> byChapter;

  /// 首次出现的 (章, 段, 句)
  final (int, int, int)? first;

  bool get isEmpty => total == 0;

  /// 出现最集中的那一章（并列时取章号小的）
  int? get topChapter {
    if (byChapter.isEmpty) return null;
    int best = -1;
    int bestCount = -1;
    for (final MapEntry<int, int> e in byChapter.entries) {
      if (e.value > bestCount || (e.value == bestCount && e.key < best)) {
        best = e.key;
        bestCount = e.value;
      }
    }
    return best < 0 ? null : best;
  }

  int get topChapterCount => topChapter == null ? 0 : byChapter[topChapter]!;
}

/// 书内检索（v1.26.0）
///
/// ## 为什么不建倒排索引
///
/// 一本书 4.6 万字，逐句 indexOf 一遍 **< 50ms**；整个书库 4 本也就几百毫秒。
/// 建索引要处理增量更新、版本失效、存储上限，收益却接近零。
/// 而这个功能存在的意义是"不编造、可核对"，越少状态越可靠。
///
/// ## 归一化的坑
///
/// 中文书里全角/半角、`　`/空格、大小写混用极常见，用户输入的未必和原文一致。
/// 但**直接删空白会让偏移错位**（结果高亮到错的地方）。
/// 所以这里把句子"压平"到一个无空白串，同时记一张 `flat 下标 → 原文下标` 的映射表，
/// 命中后再映射回原文位置。
class BookSearch {
  const BookSearch._();

  /// 单本书内搜 [term]
  ///
  /// [limit] 限制返回条数（防止搜"的"这种词把界面撑爆）。
  static List<SearchHit> inDocument(
    StructuredDocument doc,
    String term, {
    String documentId = '',
    String documentTitle = '',
    int limit = 300,
  }) {
    final String needle = _flatten(term).flat;
    if (needle.isEmpty) return const <SearchHit>[];
    final List<SearchHit> hits = <SearchHit>[];
    for (int c = 0; c < doc.chapters.length; c++) {
      final Chapter chapter = doc.chapters[c];
      for (int p = 0; p < chapter.paragraphs.length; p++) {
        final Paragraph paragraph = chapter.paragraphs[p];
        final List<Sentence> sentences = paragraph.sentences;
        for (int s = 0; s < sentences.length; s++) {
          final String text = sentences[s].text;
          if (text.isEmpty) continue;
          final _Flat flat = _flatten(text);
          int from = 0;
          while (true) {
            final int at = flat.flat.indexOf(needle, from);
            if (at < 0) break;
            // 命中区间映射回原文（半开区间，末端 -1 是最后一个字符的下标）
            final int start = flat.map[at];
            final int end = flat.map[at + needle.length - 1] + 1;
            hits.add(SearchHit(
              documentId: documentId,
              documentTitle: documentTitle,
              chapter: c,
              paragraph: p,
              sentence: s,
              chapterTitle: chapter.title,
              text: text,
              before: s > 0 ? sentences[s - 1].text : '',
              after: s + 1 < sentences.length ? sentences[s + 1].text : '',
              termStart: start,
              termEnd: end,
            ));
            if (hits.length >= limit) return hits;
            // 同一句里出现两次也要能找出来，但不能死循环
            from = at + 1;
          }
        }
      }
    }
    return hits;
  }

  /// 从命中结果算统计（首次出现 / 各章分布）
  static WordStats stats(List<SearchHit> hits) {
    if (hits.isEmpty) {
      return const WordStats(total: 0, byChapter: <int, int>{});
    }
    (int, int, int)? first;
    final Map<int, int> byChapter = <int, int>{};
    // 同一句只算一处：同一句可能被同一词命中两次
    final Set<(int, int, int)> seen = <(int, int, int)>{};
    for (final SearchHit h in hits) {
      final (int, int, int) key = (h.chapter, h.paragraph, h.sentence);
      if (!seen.add(key)) continue;
      byChapter[h.chapter] = (byChapter[h.chapter] ?? 0) + 1;
      if (first == null || _less(key, first)) first = key;
    }
    return WordStats(
      total: seen.length,
      byChapter: byChapter,
      first: first,
    );
  }

  /// 位置先后比较（章 → 段 → 句）
  static bool _less((int, int, int) a, (int, int, int) b) {
    if (a.$1 != b.$1) return a.$1 < b.$1;
    if (a.$2 != b.$2) return a.$2 < b.$2;
    return a.$3 < b.$3;
  }

  /// 压平：去掉所有空白，全角转半角，小写；同时记录每个平坦字符的原文下标
  static _Flat _flatten(String source) {
    final StringBuffer buf = StringBuffer();
    final List<int> map = <int>[];
    for (int i = 0; i < source.length; i++) {
      final String ch = source[i];
      // 空白一律丢掉（含全角空格、制表、换行）
      if (ch.trim().isEmpty) continue;
      buf.write(_toHalfWidth(ch).toLowerCase());
      map.add(i);
    }
    return _Flat(buf.toString(), map);
  }

  /// 全角 ASCII 区间（U+FF01..U+FF5E）→ 半角；全角空格已在压平时丢弃
  static String _toHalfWidth(String ch) {
    final int code = ch.codeUnitAt(0);
    if (code >= 0xFF01 && code <= 0xFF5E) {
      return String.fromCharCode(code - 0xFEE0);
    }
    return ch;
  }
}

class _Flat {
  const _Flat(this.flat, this.map);

  final String flat;

  /// map[i] = flat[i] 在原文里的下标
  final List<int> map;
}
