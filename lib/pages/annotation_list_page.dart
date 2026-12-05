import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/annotation.dart';
import '../models/document.dart';
import '../services/storage_service.dart';

/// 批注列表（v1.25.0）
///
/// 两个模式：
/// - 传 [document] → 只显示这本书的批注（阅读页 AppBar 进来）
/// - 不传 → 显示全部，按书分组（设置里进来）
///
/// 点一条 → 回到原文位置（回调 [onJump]）。导出 Markdown 在 AppBar 上。
class AnnotationListPage extends StatefulWidget {
  const AnnotationListPage({
    super.key,
    this.document,
    this.onJump,
  });

  /// 只显示这本书；null = 全部
  final Document? document;

  /// 点击某条时跳到原文；返回 true 表示已处理（页面会自己 pop）
  final Future<bool> Function(Annotation annotation)? onJump;

  @override
  State<AnnotationListPage> createState() => _AnnotationListPageState();
}

class _AnnotationListPageState extends State<AnnotationListPage> {
  List<Annotation> _items = const <Annotation>[];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final List<Annotation> items = await StorageService.instance
        .loadAnnotations(documentId: widget.document?.id);
    if (!mounted) return;
    setState(() {
      _items = items;
      _loading = false;
    });
  }

  /// 章节标题：文档章节对象里有 title 就用它，否则用序号
  String _chapterLabel(Annotation a) {
    final Document? doc = widget.document;
    if (doc == null) return '第 ${a.chapter + 1} 章';
    // 这里拿不到解析后的文档（只有磁盘文件），用序号最稳
    return '第 ${a.chapter + 1} 章';
  }

  Future<void> _export() async {
    final String md = _toMarkdown();
    await Clipboard.setData(ClipboardData(text: md));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('已复制 Markdown（${_items.length} 条批注）'),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  String _toMarkdown() {
    final StringBuffer buf = StringBuffer();
    final String title = widget.document?.title ?? '全部批注';
    buf.writeln('# $title · 批注');
    buf.writeln();
    // 按章节 → 段落排序，导出后就是阅读顺序
    final List<Annotation> sorted = <Annotation>[..._items]
      ..sort((Annotation a, Annotation b) {
        final int byCh = a.chapter.compareTo(b.chapter);
        if (byCh != 0) return byCh;
        final int byP = a.paragraph.compareTo(b.paragraph);
        if (byP != 0) return byP;
        return a.charStart.compareTo(b.charStart);
      });
    int lastChapter = -1;
    for (final Annotation a in sorted) {
      if (a.chapter != lastChapter) {
        lastChapter = a.chapter;
        buf.writeln('## 第 ${a.chapter + 1} 章');
        buf.writeln();
      }
      buf.writeln('> ${a.quote}');
      buf.writeln();
      if (a.hasNote) {
        buf.writeln('**${a.kind.label}**：${a.note}');
      } else {
        buf.writeln('*${a.kind.label}*');
      }
      if (a.tags.isNotEmpty) buf.writeln('标签：${a.tags.join('、')}');
      buf.writeln();
      buf.writeln('（第 ${a.paragraph + 1} 段 · 字符 ${a.charStart}-${a.charEnd}）');
      buf.writeln();
    }
    return buf.toString();
  }

  Future<void> _delete(Annotation a) async {
    await StorageService.instance.removeAnnotation(a.id);
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.document?.title ?? '全部批注'),
        actions: <Widget>[
          if (_items.isNotEmpty)
            IconButton(
              tooltip: '复制为 Markdown',
              icon: const Icon(Icons.copy_all),
              onPressed: _export,
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _items.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(32),
                    child: Text(
                      '还没有批注\n\n阅读时长按正文，选「高亮 / 写批注 / 疑问」',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  itemCount: _items.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (BuildContext ctx, int i) {
                    final Annotation a = _items[i];
                    return ListTile(
                      leading: Icon(
                        switch (a.kind) {
                          AnnotationKind.highlight => Icons.brush_outlined,
                          AnnotationKind.note => Icons.edit_note,
                          AnnotationKind.question => Icons.help_outline,
                        },
                        color: switch (a.kind) {
                          AnnotationKind.highlight => scheme.primary,
                          AnnotationKind.note => scheme.tertiary,
                          AnnotationKind.question => scheme.error,
                        },
                      ),
                      title: Text(
                        a.quote,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium,
                      ),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          if (a.hasNote)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text(
                                a.note,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall,
                              ),
                            ),
                          const SizedBox(height: 4),
                          Text(
                            '${_chapterLabel(a)} · 第 ${a.paragraph + 1} 段 · ${a.kind.label}',
                            style: theme.textTheme.labelSmall
                                ?.copyWith(color: scheme.onSurfaceVariant),
                          ),
                        ],
                      ),
                      isThreeLine: true,
                      trailing: IconButton(
                        tooltip: '删除',
                        icon: const Icon(Icons.delete_outline, size: 20),
                        onPressed: () => _delete(a),
                      ),
                      onTap: () async {
                        final Future<bool> Function(Annotation)? jump = widget.onJump;
                        if (jump == null) return;
                        final NavigatorState navigator = Navigator.of(context);
                        final bool handled = await jump(a);
                        // 用提前取出的 navigator，别在 await 之后再用 context
                        if (handled && mounted) navigator.pop();
                      },
                    );
                  },
                ),
    );
  }
}
