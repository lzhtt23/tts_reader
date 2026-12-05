import 'dart:async';

import 'package:flutter/material.dart';

import '../models/document.dart';
import '../models/structured_document.dart';
import '../services/book_search.dart';
import '../services/crash_log.dart';
import '../services/document_service.dart';
import '../services/storage_service.dart';
import '../features/pdf_reading/open_reading_screen.dart';

/// 书内 / 全库检索页（v1.26.0）
///
/// 这是「答疑」三层里的**底座**：不推导、不解释，只把"作者在哪说过、怎么说"
/// 摆出来。它对"这个概念作者定义过没有"这类问题的可靠性，比任何模型都高。
///
/// 两种模式：
/// - 传 [document]：只搜这本书（阅读页里进来）
/// - 不传：搜全库（文档库/设置里进来）
class BookSearchPage extends StatefulWidget {
  const BookSearchPage({
    super.key,
    this.document,
    this.initialTerm = '',
    this.onOpenAt,
  });

  /// 只搜这本书；null = 全库
  final Document? document;

  /// 进来时预填的词（长按面板「全书搜这个词」用）
  final String initialTerm;

  /// 点击结果时怎么打开。
  ///
  /// 传了它就用它（阅读页里跳转，不重建整页）；没传就 push 一个新的阅读页。
  final void Function(
    Document document,
    int chapter,
    int paragraph,
    int sentence,
  )? onOpenAt;

  @override
  State<BookSearchPage> createState() => _BookSearchPageState();
}

class _BookSearchPageState extends State<BookSearchPage> {
  late final TextEditingController _input =
      TextEditingController(text: widget.initialTerm);

  /// 每本书的检索结果；顺序稳定（按书名）
  List<({Document doc, List<SearchHit> hits})> _results =
      <({Document doc, List<SearchHit> hits})>[];

  bool _searching = false;
  String _term = '';
  int _totalHits = 0;

  @override
  void initState() {
    super.initState();
    if (widget.initialTerm.trim().isNotEmpty) {
      unawaited(_run(widget.initialTerm));
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  Future<void> _run(String raw) async {
    final String term = raw.trim();
    if (term.isEmpty) return;
    setState(() {
      _searching = true;
      _term = term;
    });
    try {
      final List<Document> docs = widget.document != null
          ? <Document>[widget.document!]
          : await StorageService.instance.loadDocuments();
      final List<({Document doc, List<SearchHit> hits})> out =
          <({Document doc, List<SearchHit> hits})>[];
      int total = 0;
      for (final Document doc in docs) {
        final StructuredDocument? parsed = await _loadParsed(doc);
        if (parsed == null || parsed.isEmpty) continue;
        final List<SearchHit> hits = BookSearch.inDocument(
          parsed,
          term,
          documentId: doc.id,
          documentTitle: doc.title,
        );
        if (hits.isEmpty) continue;
        total += hits.length;
        out.add((doc: doc, hits: hits));
      }
      // 命中多的书排前面，读的人更可能想先看那本
      out.sort((a, b) => b.hits.length.compareTo(a.hits.length));
      if (!mounted) return;
      setState(() {
        _results = out;
        _totalHits = total;
        _searching = false;
      });
      CrashLog.mark('书内检索[完成] "$term" 命中=$total 本数=${out.length}');
    } catch (e) {
      CrashLog.mark('书内检索[失败] "$term" → $e');
      if (!mounted) return;
      setState(() {
        _searching = false;
        _results = <({Document doc, List<SearchHit> hits})>[];
        _totalHits = 0;
      });
    }
  }

  Future<void> _open(SearchHit hit) async {
    final Document? target = _results
        .where((({Document doc, List<SearchHit> hits}) r) => r.doc.id == hit.documentId)
        .map((({Document doc, List<SearchHit> hits}) r) => r.doc)
        .firstOrNull;
    if (target == null) return;
    final void Function(Document, int, int, int)? jump = widget.onOpenAt;
    if (jump != null) {
      // 阅读页里：就地跳过去，不叠一层新页面
      Navigator.of(context).pop();
      jump(target, hit.chapter, hit.paragraph, hit.sentence);
      return;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => openReadingScreen(target),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.document == null ? '全库检索' : '本书检索'),
      ),
      body: Column(
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: TextField(
                    controller: _input,
                    autofocus: widget.initialTerm.isEmpty,
                    textInputAction: TextInputAction.search,
                    onSubmitted: _run,
                    decoration: const InputDecoration(
                      isDense: true,
                      hintText: '搜一个词（如「价值规律」）',
                      prefixIcon: Icon(Icons.search, size: 20),
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _searching ? null : () => _run(_input.text),
                  child: const Text('检索'),
                ),
              ],
            ),
          ),
          if (_searching)
            const Expanded(
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_results.isEmpty)
            Expanded(child: _emptyHint(theme, scheme))
          else
            Expanded(child: _resultList(theme, scheme)),
        ],
      ),
    );
  }

  Widget _emptyHint(ThemeData theme, ColorScheme scheme) {
    final String msg = _term.isEmpty
        ? '输入一个词开始检索\n\n'
            '这里只做定位：告诉你作者在哪一段说过、怎么说。\n'
            '不解释「为什么」——那种问题要接模型（见设置里的答疑）。'
        : '没有找到「$_term」\n\n'
            '不会替你模糊匹配或找近义词：找不到就是书里没有这个说法。';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Text(
          msg,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodyMedium
              ?.copyWith(color: scheme.onSurfaceVariant, height: 1.7),
        ),
      ),
    );
  }

  Widget _resultList(ThemeData theme, ColorScheme scheme) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            '「$_term」共 $_totalHits 处 · ${_results.length} 本书',
            style: theme.textTheme.labelLarge
                ?.copyWith(color: scheme.onSurfaceVariant),
          ),
        ),
        for (final ({Document doc, List<SearchHit> hits}) r in _results)
          ..._bookSection(theme, scheme, r.doc, r.hits),
      ],
    );
  }

  List<Widget> _bookSection(
    ThemeData theme,
    ColorScheme scheme,
    Document doc,
    List<SearchHit> hits,
  ) {
    final WordStats st = BookSearch.stats(hits);
    final String first = st.first == null
        ? ''
        : '首次出现 第 ${st.first!.$1 + 1} 章 · 第 ${st.first!.$2 + 1} 段';
    final String top = st.topChapter == null
        ? ''
        : '最集中 第 ${st.topChapter! + 1} 章（${st.topChapterCount} 处）';
    return <Widget>[
      if (widget.document == null)
        Padding(
          padding: const EdgeInsets.only(top: 12, bottom: 4),
          child: Text(doc.title,
              style: theme.textTheme.titleSmall, maxLines: 1,
              overflow: TextOverflow.ellipsis),
        ),
      // 统计行比列表本身更值钱：首现往往就是定义处
      Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHighest.withOpacity(0.45),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('${hits.length} 处', style: theme.textTheme.labelLarge),
            if (first.isNotEmpty)
              Text(first,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant)),
            if (top.isNotEmpty)
              Text(top,
                  style: theme.textTheme.bodySmall
                      ?.copyWith(color: scheme.onSurfaceVariant)),
          ],
        ),
      ),
      for (final SearchHit h in hits) _hitTile(theme, scheme, h),
    ];
  }

  Widget _hitTile(ThemeData theme, ColorScheme scheme, SearchHit h) {
    return InkWell(
      onTap: () => _open(h),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (h.before.isNotEmpty)
              Text(
                h.before,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            // 命中句：命中词高亮，其余正常
            RichText(
              text: TextSpan(
                style: theme.textTheme.bodyMedium
                    ?.copyWith(color: scheme.onSurface),
                children: <InlineSpan>[
                  TextSpan(text: h.text.substring(0, h.termStart)),
                  TextSpan(
                    text: h.text.substring(h.termStart, h.termEnd),
                    style: TextStyle(
                      backgroundColor: scheme.primary.withOpacity(0.18),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  TextSpan(text: h.text.substring(h.termEnd)),
                ],
              ),
            ),
            if (h.after.isNotEmpty)
              Text(
                h.after,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            const SizedBox(height: 2),
            Text(
              h.location,
              style: theme.textTheme.labelSmall
                  ?.copyWith(color: scheme.outline),
            ),
          ],
        ),
      ),
    );
  }
}

/// 把一本书解析成 StructuredDocument（带缓存）
///
/// 走的是阅读页同一条链路 `DocumentService.parseAsync`，只是不带封面输出、
/// 不回报进度 —— 检索页要的只是文本结构与句子坐标。
///
/// 为什么缓存在这里：一本书解析要几百毫秒到几秒（EPUB 解压 + 分句），
/// 而检索是"输入即查"的动作。
final Map<String, StructuredDocument> _parsedCache = <String, StructuredDocument>{};

Future<StructuredDocument?> _loadParsed(Document doc) async {
  final StructuredDocument? hit = _parsedCache[doc.id];
  if (hit != null) return hit;
  try {
    final DocumentParseTask task = DocumentService.parseAsync(doc);
    final ParseResult result = await task.result;
    final StructuredDocument parsed = result.document;
    if (parsed.isEmpty) return null;
    _parsedCache[doc.id] = parsed;
    // 书库不大，但也不能无限涨：超过 6 本丢最早的
    while (_parsedCache.length > 6) {
      _parsedCache.remove(_parsedCache.keys.first);
    }
    return parsed;
  } catch (e) {
    CrashLog.mark('检索[解析失败] ${doc.title} → $e');
    return null;
  }
}
