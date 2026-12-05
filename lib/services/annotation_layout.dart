import '../models/annotation.dart';

/// 段内一段连续字符的归属：[start, end) 属于哪条批注（null = 无批注）
class AnnotationSlice {
  const AnnotationSlice({
    required this.start,
    required this.end,
    required this.annotation,
  });

  final int start;
  final int end;

  /// null 表示这段没有批注
  final Annotation? annotation;

  int get length => end - start;
  bool get hasNote => annotation != null;

  @override
  String toString() =>
      '[$start,$end)${annotation == null ? '' : ' → ${annotation!.id}'}';
}

/// 把同一段落里的多条批注裁成**不重叠**的切片（v1.25.0）
///
/// ## 为什么必须裁
///
/// 正文的 span 是"一段字符 → 一种样式"的线性结构，不能嵌套两套背景色。
/// 同段可能有多条批注，还可能互相重叠（用户分两次划了有交叠的范围），
/// 直接照原样生成 span 会出现「同一字符被两种底色覆盖」，Flutter 只会随机显示其中一种。
///
/// ## 重叠时谁赢
///
/// **后画的赢**（`at` 更晚的那条覆盖更早的）。理由：用户后来又划一次，
/// 通常是想修正前一次的边界；反过来"更早的赢"会让修正永远看不见。
/// `at` 相同时按 id 稳定排序，保证同样的输入永远得到同样的结果（可测）。
///
/// ## 越界与坏区间
///
/// 书换版本、排版调整后偏移可能越界。这里**一律裁剪到 [0, length)**，
/// 空区间与反向区间直接丢弃 —— 宁可少画一段底色，不能让整段排版崩掉。
List<AnnotationSlice> sliceAnnotations({
  required int paragraphLength,
  required List<Annotation> annotations,
}) {
  if (paragraphLength <= 0) return const <AnnotationSlice>[];
  if (annotations.isEmpty) {
    return <AnnotationSlice>[
      AnnotationSlice(start: 0, end: paragraphLength, annotation: null),
    ];
  }

  // 先画的在前（后画的覆盖先画的）
  final List<Annotation> ordered = <Annotation>[...annotations]
    ..sort((Annotation a, Annotation b) {
      final int byTime = a.at.compareTo(b.at);
      return byTime != 0 ? byTime : a.id.compareTo(b.id);
    });

  // 逐字符归属：段落长度通常在几百到几千字符，这里用 List 足够快，
  // 比区间树好理解、也好测（真有几万字的单段再说）。
  final List<Annotation?> owner = List<Annotation?>.filled(paragraphLength, null);
  for (final Annotation a in ordered) {
    final int start = a.charStart.clamp(0, paragraphLength);
    final int end = a.charEnd.clamp(0, paragraphLength);
    if (end <= start) continue; // 空区间 / 反向区间
    for (int i = start; i < end; i++) {
      owner[i] = a;
    }
  }

  // 相邻同归属合并成切片
  final List<AnnotationSlice> slices = <AnnotationSlice>[];
  int runStart = 0;
  Annotation? runOwner = owner[0];
  for (int i = 1; i < paragraphLength; i++) {
    if (!identical(owner[i], runOwner)) {
      slices.add(AnnotationSlice(start: runStart, end: i, annotation: runOwner));
      runStart = i;
      runOwner = owner[i];
    }
  }
  slices.add(
    AnnotationSlice(start: runStart, end: paragraphLength, annotation: runOwner),
  );
  return slices;
}

/// 段落内某字符落在哪条批注上（长按命中后判断"是不是已经标过"）
Annotation? annotationAt({
  required int charIndex,
  required List<Annotation> annotations,
}) {
  Annotation? hit;
  for (final Annotation a in annotations) {
    if (charIndex >= a.charStart && charIndex < a.charEnd) {
      // 同 [sliceAnnotations]：取最晚画的那条
      if (hit == null || a.at.isAfter(hit.at)) hit = a;
    }
  }
  return hit;
}

/// 长按取词：从 [charIndex] 往两边扩到词边界，返回 [start, end)
///
/// 中文没有空格，这里按"标点/空白/标点类符号"切；连续的汉字算一个词片段
/// （做不到真正分词，也不该做——用户想批的往往是半句，界面上引用可编辑）。
({int start, int end}) wordAt({
  required String text,
  required int charIndex,
}) {
  if (text.isEmpty) return (start: 0, end: 0);
  final int index = charIndex.clamp(0, text.length - 1);
  bool isBoundary(String ch) => _wordBoundaries.contains(ch) || ch.trim().isEmpty;

  // 落点本身是边界字符：就把这一个边界字符作为选区（用户可能想标个破折号）
  if (isBoundary(text[index])) {
    return (start: index, end: index + 1);
  }
  int start = index;
  int end = index + 1;
  while (start > 0 && !isBoundary(text[start - 1])) {
    start--;
  }
  while (end < text.length && !isBoundary(text[end])) {
    end++;
  }
  return (start: start, end: end);
}

/// 断词用的边界字符（中英文标点 + 常见符号）
const Set<String> _wordBoundaries = <String>{
  '，', '。', '、', '；', '：', '？', '！', '…', '—', '·',
  '（', '）', '《', '》', '「', '」', '『', '』', '【', '】',
  '“', '”', '‘', '’', ',', '.', ';', ':', '?', '!', '(', ')',
  '"', "'", '[', ']', '{', '}', '<', '>', '/', '\\', '|', '-', '_', '=',
  '+', '*', '&', '%', '#', '@', '~', '`', '^', r'$',
};

/// 把段落级切片裁到某一句的范围，并转成**句内相对偏移**
///
/// 渲染是逐句做的（每个句子一个 `TextSpan`），而批注区间是段落级绝对偏移。
/// 这里做一次坐标换算，句子之外的部分直接丢掉。
List<AnnotationSlice> clipToSentence({
  required int sentenceStart,
  required int sentenceLength,
  required List<AnnotationSlice> paragraphSlices,
}) {
  final int end = sentenceStart + sentenceLength;
  final List<AnnotationSlice> out = <AnnotationSlice>[];
  for (final AnnotationSlice s in paragraphSlices) {
    if (!s.hasNote) continue;
    final int a = s.start > sentenceStart ? s.start : sentenceStart;
    final int b = s.end < end ? s.end : end;
    if (b <= a) continue;
    out.add(AnnotationSlice(
      start: a - sentenceStart,
      end: b - sentenceStart,
      annotation: s.annotation,
    ));
  }
  return out;
}

/// 句内一个不可再分的片段
///
/// 句子会被"词边界 ∪ 批注边界"切成若干段，每段各自决定样式：
/// - `inWord`：属于正在朗读的词 → 反白
/// - `annotation`：有批注 → 加下划线
///
/// 为什么用下划线而不是背景色：背景已经被"正在朗读的句子"占用了，
/// span 的 `backgroundColor` 不能叠两层，后设的会整个盖掉前一个。
/// 让朗读用背景、批注用下划线，两者才能同时可见。
class SpanPiece {
  const SpanPiece({
    required this.start,
    required this.end,
    required this.inWord,
    required this.annotation,
  });

  final int start;
  final int end;
  final bool inWord;
  final Annotation? annotation;

  int get length => end - start;
  bool get hasAnnotation => annotation != null;

  @override
  String toString() =>
      '[$start,$end)${inWord ? ' 词' : ''}'
      '${hasAnnotation ? ' 批注:${annotation!.id}' : ''}';
}

/// 把一句切成互不重叠的片段（v1.25.0）
///
/// 切点 = {0, 句长} ∪ 词区间两端 ∪ 每条批注区间两端。
/// 每个片段在这几组边界上**取值恒定**，所以样式唯一：
/// 要么在词里，要么不在；要么有批注，要么没有。
///
/// 这是"三层样式（句底色 / 词反白 / 批注下划线）不能互相打架"的解法：
/// 不做嵌套样式，先切成平面片段，再逐片算样式。
List<SpanPiece> splitSentence({
  required int length,
  ({int start, int end})? word,
  List<AnnotationSlice> annotations = const <AnnotationSlice>[],
}) {
  if (length <= 0) return const <SpanPiece>[];

  final Set<int> cuts = <int>{0, length};
  int? ws;
  int? we;
  if (word != null) {
    ws = word.start.clamp(0, length);
    we = word.end.clamp(ws, length);
    if (we > ws) {
      cuts..add(ws)..add(we);
    } else {
      ws = null;
      we = null;
    }
  }
  for (final AnnotationSlice a in annotations) {
    if (!a.hasNote) continue;
    final int start = a.start.clamp(0, length);
    final int end = a.end.clamp(0, length);
    if (end <= start) continue;
    cuts..add(start)..add(end);
  }

  final List<int> sorted = cuts.toList()..sort();
  final List<SpanPiece> pieces = <SpanPiece>[];
  for (int i = 0; i < sorted.length - 1; i++) {
    final int start = sorted[i];
    final int end = sorted[i + 1];
    if (end <= start) continue;
    final bool inWord = ws != null && we != null && start >= ws && end <= we;
    Annotation? owner;
    for (final AnnotationSlice a in annotations) {
      if (!a.hasNote) continue;
      if (start >= a.start && end <= a.end) {
        // 同 [sliceAnnotations]：取最晚画的那条
        if (owner == null || a.annotation!.at.isAfter(owner.at)) {
          owner = a.annotation;
        }
      }
    }
    pieces.add(SpanPiece(
      start: start,
      end: end,
      inWord: inWord,
      annotation: owner,
    ));
  }
  return pieces;
}
