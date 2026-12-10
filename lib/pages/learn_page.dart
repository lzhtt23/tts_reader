import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/document.dart';
import '../models/structured_document.dart';
import '../services/book_search.dart';
import '../services/crash_log.dart';
import '../services/learn_backend.dart';
import '../services/learn_knowledge.dart';
import '../services/learn_prompt.dart';
import '../services/storage_service.dart';

/// 答疑页（v1.27.0）
///
/// 户外走 A（DeepSeek 直连，带本地证据）；没 key 时降级成"只给检索结果"。
/// B（局域网桥）下一步接进来，接口已经留好（`LearnBackend`）。
class LearnPage extends StatefulWidget {
  const LearnPage({
    super.key,
    required this.document,
    this.chapter,
    this.paragraph,
    this.quote,
    this.context,
    this.documentModel,
    this.initialQuestion = '',
  });

  /// 已解析的书（用于本地检索证据）
  final StructuredDocument document;
  final int? chapter;
  final int? paragraph;

  /// 用户选中的句子
  final String? quote;

  /// 选中句所在的段落上下文
  final String? context;

  /// 书的基本信息（标题）
  final Document? documentModel;

  /// 进来时预填的问题
  final String initialQuestion;

  @override
  State<LearnPage> createState() => _LearnPageState();
}

class _LearnPageState extends State<LearnPage> {
  /// 输入框空着、又从长按进来时自动填的问句
  static const String _autoFillQuestion = '这句话怎么理解？';

  final TextEditingController _input = TextEditingController();

  bool _asking = false;
  LearnAnswer? _answer;
  String? _error;
  String _asked = '';

  /// 最近几轮（只留问题与一句话摘要，控上下文）
  final List<({String q, String a})> _history = <({String q, String a})>[];

  @override
  void initState() {
    super.initState();
    if (widget.initialQuestion.trim().isNotEmpty) {
      _input.text = widget.initialQuestion;
    }
  }

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  String get _bookTitle => widget.documentModel?.title ?? '当前这本书';

  DeepSeekBackend? _cloudBackend() {
    final Map<String, Object?> cfg = StorageService.instance.learnConfig;
    final String key = cfg['apiKey'] is String ? cfg['apiKey'] as String : '';
    if (key.trim().isEmpty) return null;
    return DeepSeekBackend(
      apiKey: key,
      baseUrl: cfg['baseUrl'] is String && (cfg['baseUrl'] as String).isNotEmpty
          ? cfg['baseUrl'] as String
          : 'https://api.deepseek.com',
      model: cfg['model'] is String && (cfg['model'] as String).isNotEmpty
          ? cfg['model'] as String
          : 'deepseek-chat',
    );
  }

  /// 电脑桥（配了地址才有）
  LanBackend? _lanBackend() {
    final Map<String, Object?> cfg = StorageService.instance.learnConfig;
    final String url =
        cfg['bridgeUrl'] is String ? (cfg['bridgeUrl'] as String).trim() : '';
    if (url.isEmpty) return null;
    return LanBackend(baseUrl: url);
  }

  /// 取这次要问的问题
  ///
  /// 输入框空着时：如果是从长按进来的（有选中句），默认问"这句怎么理解" ——
  /// 用户长按一句点「问 AI」，本来就是这个意图，让他再打一遍字是浪费。
  String? _resolveQuestion() {
    final String typed = _input.text.trim();
    if (typed.isNotEmpty) return typed;
    final String? quote = widget.quote?.trim();
    if (quote != null && quote.isNotEmpty) {
      _input.text = _autoFillQuestion;
      return _autoFillQuestion;
    }
    setState(() => _error = '先输入一个问题');
    return null;
  }

  Future<void> _ask() async {
    final String? resolved = _resolveQuestion();
    if (resolved == null) return;
    final String q = resolved;
    final LanBackend? lan = _lanBackend();
    final DeepSeekBackend? cloud = _cloudBackend();
    if (lan == null && cloud == null) {
      setState(() {
        _error = '还没填 API key。设置 → 答疑 里填一个（本机保存），'
            '或者先用下面的「只在书里找」。';
      });
      return;
    }
    setState(() {
      _asking = true;
      _error = null;
      _asked = q;
    });
    // 降级链：电脑桥（在家，带完整 skill）→ 云端（户外）→ 都没有就只检索
    LearnBackend? backend = cloud;
    String? lanNote;
    if (lan != null && await lan.ping()) {
      backend = lan;
    } else if (lan != null) {
      lanNote = '电脑没连上，这次用云端（这个回答没有完整 skill 支撑）';
    }
    if (backend == null) {
      setState(() {
        _asking = false;
        _error = '电脑没连上，也没填云端 key';
      });
      return;
    }
    try {
      final LearnRequest request = LearnRequest(
        question: q,
        bookTitle: _bookTitle,
        chapter: widget.chapter,
        paragraph: widget.paragraph,
        quote: widget.quote,
        context: widget.context,
        document: widget.document,
        history: List<({String q, String a})>.from(_history),
      );
      LearnAnswer answer;
      try {
        answer = await backend.ask(request);
      } on LearnException catch (e) {
        // 桥半路断了（比如 WiFi 掉了）：还能退到云端就退
        if (backend is LanBackend && cloud != null && e.retryable) {
          lanNote = '电脑桥断了（${e.message}），这次用云端';
          backend = cloud;
          answer = await cloud.ask(request);
        } else {
          rethrow;
        }
      }
      if (!mounted) return;
      setState(() {
        _asking = false;
        _answer = answer;
      });
      // 只把"问题 + intent + 概念名"记进历史，避免上下文越滚越大
      final String brief = <String>[
        if (answer.concept != null) answer.concept!,
        if (answer.event != null) answer.event!,
        if (answer.news != null) answer.news!,
        answer.intent,
      ].where((String s) => s.isNotEmpty).join(' / ');
      _history.add((q: q, a: brief));
      if (lanNote != null) {
        setState(() => _error = lanNote);
      }
      CrashLog.mark('答疑[完成] intent=${answer.intent} gap=${answer.gap} '
          '来源=${backend.id}');
    } on LearnException catch (e) {
      if (!mounted) return;
      setState(() {
        _asking = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _asking = false;
        _error = '出了点问题：$e';
      });
    }
  }

  /// 没有 key 时的兜底：把本地检索结果摆出来（v1.26.0 的能力）
  /// 只在书里找：检索词优先用**选中的原文**
  ///
  /// 自动填充的"这句话怎么理解？"是给人看的问句，拿去检索必然找不到
  /// （真机验证过：搜出一句"书里没有这句话怎么理解？"）。而选中句本身就是原文，
  /// 搜它才有意义——能看出这句话在全书写了几次。
  Future<void> _searchOnly() async {
    final String typed = _input.text.trim();
    final String? quote = widget.quote?.trim();
    final bool typedIsAutoFill = typed.isEmpty || typed == _autoFillQuestion;
    final String q;
    if (typedIsAutoFill && quote != null && quote.isNotEmpty) {
      q = quote;
    } else if (typed.isNotEmpty) {
      q = typed;
    } else {
      setState(() => _error = '先输入要查的词');
      return;
    }
    final List<SearchHit> hits =
        BookSearch.inDocument(widget.document, q, limit: 30);
    if (!mounted) return;
    if (hits.isEmpty) {
      setState(() => _error = '书里没有「$q」。这里只定位，不做同义词匹配。');
      return;
    }
    final WordStats st = BookSearch.stats(hits);
    setState(() {
      _error = null;
      _answer = null;
      _asked = q;
    });
    showDialog<void>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: Text('「$q」在本书 ${st.total} 处'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (st.first != null)
                Text('首次出现：第 ${st.first!.$1 + 1} 章 第 ${st.first!.$2 + 1} 段'),
              const SizedBox(height: 8),
              for (final SearchHit h in hits.take(8))
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text('· ${h.text}',
                      style: Theme.of(ctx).textTheme.bodySmall),
                ),
            ],
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('答疑'),
        actions: <Widget>[
          IconButton(
            tooltip: '答疑设置',
            icon: const Icon(Icons.settings_outlined),
            onPressed: _openSettings,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: <Widget>[
          if (widget.quote != null && widget.quote!.trim().isNotEmpty)
            _quoteCard(theme, scheme),
          TextField(
            controller: _input,
            minLines: 1,
            maxLines: 4,
            decoration: const InputDecoration(
              hintText: '问点什么（如「什么是价值规律」「苏共二十大是怎么回事」）',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onSubmitted: (_) => _ask(),
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              FilledButton.icon(
                onPressed: _asking ? null : _ask,
                icon: _asking
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.auto_awesome, size: 18),
                label: Text(_asking ? '思考中' : '问 AI'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: _asking ? null : _searchOnly,
                icon: const Icon(Icons.search, size: 18),
                label: const Text('只在书里找'),
              ),
            ],
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!,
                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
            ),
          if (_answer != null) ...<Widget>[
            const SizedBox(height: 16),
            _AnswerView(answer: _answer!, question: _asked),
          ],
        ],
      ),
    );
  }

  Widget _quoteCard(ThemeData theme, ColorScheme scheme) {
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest.withOpacity(0.45),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text('选中的原文', style: theme.textTheme.labelSmall),
          const SizedBox(height: 4),
          Text(widget.quote!.trim(),
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium),
        ],
      ),
    );
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => const LearnSettingsPage()),
    );
    if (mounted) setState(() {});
  }
}

/// 答疑设置：云端 key / 地址 / 模型
class LearnSettingsPage extends StatefulWidget {
  const LearnSettingsPage({super.key});

  @override
  State<LearnSettingsPage> createState() => _LearnSettingsPageState();
}

class _LearnSettingsPageState extends State<LearnSettingsPage> {
  late final TextEditingController _key = TextEditingController();
  late final TextEditingController _base = TextEditingController();
  late final TextEditingController _model = TextEditingController();
  late final TextEditingController _bridge = TextEditingController();
  bool _loaded = false;

  @override
  void initState() {
    super.initState();
    final Map<String, Object?> cfg = StorageService.instance.learnConfig;
    _key.text = cfg['apiKey'] is String ? cfg['apiKey'] as String : '';
    _base.text = cfg['baseUrl'] is String && (cfg['baseUrl'] as String).isNotEmpty
        ? cfg['baseUrl'] as String
        : 'https://api.deepseek.com';
    _model.text = cfg['model'] is String && (cfg['model'] as String).isNotEmpty
        ? cfg['model'] as String
        : 'deepseek-chat';
    _bridge.text = cfg['bridgeUrl'] is String ? cfg['bridgeUrl'] as String : '';
    _loaded = true;
  }

  @override
  void dispose() {
    _key.dispose();
    _base.dispose();
    _model.dispose();
    _bridge.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    await StorageService.instance.setLearnConfig(<String, Object?>{
      'apiKey': _key.text.trim(),
      'baseUrl': _base.text.trim(),
      'model': _model.text.trim(),
      'bridgeUrl': _bridge.text.trim(),
    });
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('已保存')),
    );
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Scaffold(
      // 标题与「我的」页入口同名，避免"点 AI 模型进来看到答疑设置"
      appBar: AppBar(title: const Text('AI 模型')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: <Widget>[
          TextField(
            controller: _key,
            obscureText: true,
            decoration: const InputDecoration(
              labelText: 'API key',
              hintText: 'sk-…',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '只存在本机（明文），不会上传到别处；换机器要重新填。'
            '不填也能用「只在书里找」。',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _base,
            decoration: const InputDecoration(
              labelText: '接口地址',
              hintText: 'https://api.deepseek.com',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _model,
            decoration: const InputDecoration(
              labelText: '模型',
              hintText: 'deepseek-chat',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _bridge,
            decoration: const InputDecoration(
              labelText: '电脑桥地址（选填）',
              hintText: 'http://192.168.10.18:8770',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            '填了就在家用电脑（读完整 skill、能查书库），连不上自动退回云端；'
            '留空则始终走云端。电脑上运行：node tool/learn_bridge.js',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
          ),
          const SizedBox(height: 12),
          if (_loaded)
            Card.outlined(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text('内置知识版本：v$learnPromptVersion',
                        style: theme.textTheme.labelMedium),
                    const SizedBox(height: 4),
                    Text(
                      '手机里带着 ${eventCards.length} 张历史事件卡、'
                      '${termAnchors.length} 个术语锚点和一套方法论提示词。'
                      '问历史事件时会自动附上对应的事件卡，减少人名日期出错。',
                      style: theme.textTheme.bodySmall
                          ?.copyWith(color: scheme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          const SizedBox(height: 16),
          FilledButton(onPressed: _save, child: const Text('保存')),
        ],
      ),
    );
  }
}

/// 按 intent 分支的三套卡片
class _AnswerView extends StatelessWidget {
  const _AnswerView({required this.answer, required this.question});

  final LearnAnswer answer;
  final String question;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ColorScheme scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Chip(
              label: Text(_intentLabel(answer.intent)),
              visualDensity: VisualDensity.compact,
              labelStyle: theme.textTheme.labelSmall,
            ),
            const SizedBox(width: 6),
            if (answer.confidence.isNotEmpty)
              Chip(
                label: Text(answer.confidence),
                visualDensity: VisualDensity.compact,
                labelStyle: theme.textTheme.labelSmall,
              ),
            const Spacer(),
            IconButton(
              tooltip: '复制',
              icon: const Icon(Icons.copy, size: 18),
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: _plainText()));
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('已复制')),
                );
              },
            ),
          ],
        ),
        if (answer.gap)
          Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 10),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.errorContainer.withOpacity(0.5),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              '这条回答没有你书里的原文支撑，来自通用知识——细节请核对；'
              '在家连电脑可以查一手史料。',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.onErrorContainer),
            ),
          ),
        ...switch (answer.intent) {
          'history' => _historyBlocks(theme, scheme),
          'current' => _currentBlocks(theme, scheme),
          _ => _conceptBlocks(theme, scheme),
        },
        if (answer.misreadings.isNotEmpty) ...<Widget>[
          _section(theme, scheme, '常见误读', answer.misreadings.join('\n')),
        ],
        if (answer.askBack != null) ...<Widget>[
          const SizedBox(height: 8),
          Card.outlined(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Icon(Icons.quiz_outlined, size: 16, color: scheme.primary),
                      const SizedBox(width: 6),
                      Text(
                        answer.askBack!.kind == 'counter' ? '试试这个反例' : '换你说一遍',
                        style: theme.textTheme.labelLarge,
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(answer.askBack!.text, style: theme.textTheme.bodyMedium),
                ],
              ),
            ),
          ),
        ],
        if (answer.citations.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          Text('出处（层次不可混用）', style: theme.textTheme.labelMedium),
          const SizedBox(height: 4),
          for (final LearnCitation c in answer.citations)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(
                '[${c.layerLabel}] ${c.work}'
                '${c.locator.isEmpty ? '' : ' · ${c.locator}'}',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
        ],
      ],
    );
  }

  List<Widget> _conceptBlocks(ThemeData theme, ColorScheme scheme) => <Widget>[
        if (answer.concept != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(answer.concept!, style: theme.textTheme.titleMedium),
          ),
        if (answer.example != null) _section(theme, scheme, '先从经验看', answer.example!),
        if (answer.distinction != null)
          _section(theme, scheme, '差别在哪', answer.distinction!),
        if (answer.definition != null) _section(theme, scheme, '怎么命名', answer.definition!),
        if (answer.boundary != null) _section(theme, scheme, '边界', answer.boundary!),
      ];

  List<Widget> _historyBlocks(ThemeData theme, ColorScheme scheme) => <Widget>[
        if (answer.event != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 2),
            child: Text(answer.event!, style: theme.textTheme.titleMedium),
          ),
        if (answer.when != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(answer.when!,
                style: theme.textTheme.labelMedium
                    ?.copyWith(color: scheme.onSurfaceVariant)),
          ),
        if (answer.actors.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text('主要人物：${answer.actors.join('、')}',
                style: theme.textTheme.bodySmall),
          ),
        if (answer.whatHappened != null)
          _section(theme, scheme, '经过', answer.whatHappened!),
        if (answer.theoreticalPosition != null)
          _section(theme, scheme, '理论位置', answer.theoreticalPosition!),
        if (answer.disputes.isNotEmpty)
          _section(theme, scheme, '有争议的点（不要当定论）', answer.disputes.join('\n')),
      ];

  List<Widget> _currentBlocks(ThemeData theme, ColorScheme scheme) => <Widget>[
        if (answer.news != null)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(answer.news!, style: theme.textTheme.titleMedium),
          ),
        if (answer.mechanism != null) _section(theme, scheme, '机制', answer.mechanism!),
        if (answer.theoryLocation != null)
          _section(theme, scheme, '对应哪个原理', answer.theoryLocation!),
        if (answer.steps.isNotEmpty)
          _section(theme, scheme, '分析步骤', answer.steps.join('\n')),
      ];

  Widget _section(
    ThemeData theme,
    ColorScheme scheme,
    String title,
    String body,
  ) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(title,
              style: theme.textTheme.labelMedium
                  ?.copyWith(color: scheme.primary)),
          const SizedBox(height: 3),
          Text(body, style: theme.textTheme.bodyMedium?.copyWith(height: 1.5)),
        ],
      ),
    );
  }

  String _intentLabel(String intent) => switch (intent) {
        'history' => '按历史事件讲',
        'current' => '按原理分析',
        _ => '按概念讲',
      };

  String _plainText() {
    final StringBuffer buf = StringBuffer();
    buf.writeln('Q：$question');
    buf.writeln();
    void sec(String t, String? v) {
      if (v == null || v.trim().isEmpty) return;
      buf.writeln('【$t】$v');
    }

    switch (answer.intent) {
      case 'history':
        sec('事件', answer.event);
        sec('时间', answer.when);
        if (answer.actors.isNotEmpty) sec('人物', answer.actors.join('、'));
        sec('经过', answer.whatHappened);
        sec('理论位置', answer.theoreticalPosition);
        if (answer.disputes.isNotEmpty) sec('争议', answer.disputes.join('；'));
      case 'current':
        sec('事件', answer.news);
        sec('机制', answer.mechanism);
        sec('原理', answer.theoryLocation);
        if (answer.steps.isNotEmpty) sec('步骤', answer.steps.join('；'));
      default:
        sec('概念', answer.concept);
        sec('经验', answer.example);
        sec('差别', answer.distinction);
        sec('定义', answer.definition);
        sec('边界', answer.boundary);
    }
    if (answer.misreadings.isNotEmpty) sec('常见误读', answer.misreadings.join('；'));
    if (answer.askBack != null) sec('自测', answer.askBack!.text);
    if (answer.citations.isNotEmpty) {
      buf.writeln('【出处】');
      for (final LearnCitation c in answer.citations) {
        buf.writeln('- [${c.layerLabel}] ${c.work}'
            '${c.locator.isEmpty ? '' : ' · ${c.locator}'}');
      }
    }
    return buf.toString();
  }
}
