/// 文档批注（v1.25.0）
///
/// 与 [Bookmark] 的区别：书签是"我记得这里"，批注是**一段文字 + 我的想法**。
/// 所以批注要有区间（charStart..charEnd），而不只是一个位置点。
///
/// ## 为什么同时存偏移和原文
///
/// 偏移（`charStart/charEnd`）是**段落内的字符下标**，依赖当时的段落文本。
/// 换排版、换书版本、甚至我们自己的分句规则调整，偏移都会漂。
/// 所以每条批注都带 `quote`（选中原文快照）：
/// - 打开时先按偏移取文本，与 quote 比对；
/// - 对不上就在段内搜 quote 重新定位；
/// - 还找不到就标「位置失效」——**不要静默删掉**，用户的思考比排版重要。
class Annotation {
  const Annotation({
    required this.id,
    required this.documentId,
    required this.chapter,
    required this.paragraph,
    required this.charStart,
    required this.charEnd,
    required this.quote,
    required this.note,
    required this.tags,
    required this.kind,
    required this.at,
  });

  /// 从持久化数据还原；坏数据不抛异常（同 [Bookmark] 的容错风格）
  factory Annotation.fromJson(Map<String, dynamic> json) => Annotation(
    id: _string(json['id']),
    documentId: _string(json['documentId']),
    chapter: _int(json['chapter']),
    paragraph: _int(json['paragraph']),
    charStart: _int(json['charStart']),
    charEnd: _int(json['charEnd']),
    quote: _string(json['quote']),
    note: _string(json['note']),
    tags: _strings(json['tags']),
    kind: AnnotationKind.values.firstWhere(
      (AnnotationKind k) => k.name == _string(json['kind']),
      orElse: () => AnnotationKind.highlight,
    ),
    at: DateTime.tryParse(_string(json['at'])) ?? DateTime(2024),
  );

  static String _string(Object? v) => v is String ? v : '';
  static int _int(Object? v) =>
      v is num ? v.toInt() : (v is String ? int.tryParse(v) ?? 0 : 0);
  static List<String> _strings(Object? v) => v is List
      ? v.whereType<String>().where((String s) => s.isNotEmpty).toList()
      : const <String>[];

  /// 单条批注的正文快照上限：批整段时别把整段存两遍
  static const int quoteLimit = 200;

  /// 标签数与单标签长度上限（防止自由输入炸存储）
  static const int maxTags = 6;
  static const int tagLimit = 12;

  /// 每条记录的笔记上限
  static const int noteLimit = 2000;

  final String id;
  final String documentId;
  final int chapter;
  final int paragraph;

  /// 段落内字符下标（半开区间 [charStart, charEnd)）
  final int charStart;
  final int charEnd;

  /// 选中原文快照（用于偏移漂移后的重定位）
  final String quote;

  /// 我的想法；纯高亮时为空串
  final String note;

  /// 主题标签（归纳时用来聚类）
  final List<String> tags;

  final AnnotationKind kind;
  final DateTime at;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'documentId': documentId,
    'chapter': chapter,
    'paragraph': paragraph,
    'charStart': charStart,
    'charEnd': charEnd,
    'quote': quote,
    'note': note,
    'tags': tags,
    'kind': kind.name,
    'at': at.toIso8601String(),
  };

  Annotation copyWith({
    String? note,
    List<String>? tags,
    AnnotationKind? kind,
    int? charStart,
    int? charEnd,
    String? quote,
  }) => Annotation(
    id: id,
    documentId: documentId,
    chapter: chapter,
    paragraph: paragraph,
    charStart: charStart ?? this.charStart,
    charEnd: charEnd ?? this.charEnd,
    quote: quote ?? this.quote,
    note: note ?? this.note,
    tags: tags ?? this.tags,
    kind: kind ?? this.kind,
    at: at,
  );

  bool get hasNote => note.trim().isNotEmpty;

  /// 列表里显示的一行摘要
  String get summary {
    final String text = hasNote ? note.trim() : quote.trim();
    final String flat = text.replaceAll(RegExp(r'\s+'), ' ');
    return flat.length > 60 ? '${flat.substring(0, 60)}…' : flat;
  }
}

enum AnnotationKind {
  /// 只标颜色，不写想法
  highlight('高亮'),

  /// 标颜色 + 我的想法
  note('批注'),

  /// 我在这里有疑问——归纳时优先变成"待解问题"
  question('疑问');

  const AnnotationKind(this.label);

  final String label;
}
