/// 局域网同步时，**对端**书库里的那一本书（v1.23.0）
///
/// 只带同步需要的最小信息：拿过来之后由 `LibraryImport` 重新生成 Document，
/// 不试图把对方的 id / 封面 / 阅读位置原样搬过来（那是"合并书库"，语义不同，
/// 冲突规则也不一样 —— 见计划里「明确不做」）。
///
/// JSON 宽容解析：对端版本可能比本机新，多出来的字段忽略即可，
/// 缺字段按空值兜底，**绝不让一条坏数据把整张列表搞崩**。
class RemoteBook {
  const RemoteBook({
    required this.id,
    required this.title,
    required this.type,
    required this.size,
    this.progress = 0,
  });

  /// 对端书库里的文档 id（只用于向对端要文件）
  final String id;

  final String title;

  /// 小写扩展名：pdf / epub / txt
  final String type;

  /// 字节数（0 表示对端没给）
  final int size;

  /// 对端的阅读进度 0~1（本机暂不使用，先带着，方便以后做"继承进度"）
  final double progress;

  static RemoteBook? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final Object? id = raw['id'];
    final Object? title = raw['title'];
    if (id is! String || id.isEmpty) return null;
    final Object? type = raw['type'];
    final Object? size = raw['size'];
    final Object? progress = raw['progress'];
    return RemoteBook(
      id: id,
      title: title is String && title.trim().isNotEmpty ? title.trim() : '未命名',
      type: type is String ? type.toLowerCase() : '',
      size: size is num ? size.toInt() : 0,
      progress: progress is num ? progress.toDouble().clamp(0.0, 1.0) : 0,
    );
  }

  Map<String, Object> toJson() => <String, Object>{
    'id': id,
    'title': title,
    'type': type,
    'size': size,
    'progress': progress,
  };

  /// `PDF · 12.3 MB`
  String get subtitle {
    final String fmt = type.toUpperCase();
    if (size <= 0) return fmt;
    final String human = size >= 1024 * 1024
        ? '${(size / (1024 * 1024)).toStringAsFixed(1)} MB'
        : '${(size / 1024).toStringAsFixed(0)} KB';
    return '$fmt · $human';
  }

  /// 本应用能不能读（决定列表里是否可勾选）
  static const Set<String> supportedTypes = <String>{'pdf', 'epub', 'txt'};

  bool get supported => supportedTypes.contains(type);
}
