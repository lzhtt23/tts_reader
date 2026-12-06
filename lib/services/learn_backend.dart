import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/structured_document.dart';
import 'book_search.dart';
import 'crash_log.dart';
import 'learn_knowledge.dart';
import 'learn_prompt.dart';

/// 答疑请求（v1.27.0）
class LearnRequest {
  const LearnRequest({
    required this.question,
    required this.bookTitle,
    this.chapter,
    this.paragraph,
    this.quote,
    this.context,
    this.document,
    this.history = const <({String q, String a})>[],
  });

  final String question;
  final String bookTitle;

  /// 当前阅读位置（用于让模型知道"读到哪了"）
  final int? chapter;
  final int? paragraph;

  /// 用户选中的原文
  final String? quote;

  /// 选中句的上下文
  final String? context;

  /// 当前书的解析结果：用来在本地检索证据（可为空，比如长按面板直接问）
  final StructuredDocument? document;

  /// 最近几轮（控上下文，最多保留 3 轮）
  final List<({String q, String a})> history;
}

/// 答疑结果：保留原始 JSON + 常用字段（渲染器按 intent 分支取）
class LearnAnswer {
  const LearnAnswer({
    required this.intent,
    required this.raw,
    this.concept,
    this.event,
    this.news,
    this.example,
    this.distinction,
    this.definition,
    this.boundary,
    this.when,
    this.actors = const <String>[],
    this.whatHappened,
    this.theoreticalPosition,
    this.disputes = const <String>[],
    this.mechanism,
    this.theoryLocation,
    this.steps = const <String>[],
    this.misreadings = const <String>[],
    this.askBack,
    this.citations = const <LearnCitation>[],
    this.confidence = '',
    this.gap = false,
    this.promptVersion = 0,
  });

  /// 从模型返回的 JSON 解析；坏字段一律容错，不让整个回答崩掉
  factory LearnAnswer.fromJson(Map<String, dynamic> json) {
    String s(String k) => json[k] is String ? (json[k] as String).trim() : '';
    List<String> list(String k) => json[k] is List
        ? (json[k] as List)
            .whereType<Object>()
            .map((Object e) => e is String ? e.trim() : '$e')
            .where((String e) => e.isNotEmpty)
            .toList()
        : const <String>[];
    String? opt(String k) => s(k).isEmpty ? null : s(k);

    ({String kind, String text})? askBack;
    final Object? ab = json['askBack'];
    if (ab is Map) {
      final String text = ab['text'] is String ? (ab['text'] as String).trim() : '';
      if (text.isNotEmpty) {
        askBack = (
          kind: ab['kind'] is String ? ab['kind'] as String : 'retell',
          text: text,
        );
      }
    }

    return LearnAnswer(
      intent: s('intent').isEmpty ? 'concept' : s('intent'),
      raw: json,
      concept: opt('concept'),
      event: opt('event'),
      news: opt('news'),
      example: opt('example'),
      distinction: opt('distinction'),
      definition: opt('definition'),
      boundary: opt('boundary'),
      when: opt('when'),
      actors: list('actors'),
      whatHappened: opt('whatHappened'),
      theoreticalPosition: opt('theoreticalPosition'),
      disputes: list('disputes'),
      mechanism: opt('mechanism'),
      theoryLocation: opt('theoryLocation'),
      steps: list('steps'),
      misreadings: list('misreadings'),
      askBack: askBack,
      citations: LearnCitation.listFrom(json['citations']),
      confidence: s('confidence'),
      // gap 由调用方按"有没有本地原文支撑"决定，默认 false
      gap: false,
      promptVersion: learnPromptVersion,
    );
  }

  /// 用户问到哪一类（渲染时据此选卡片）
  final String intent;
  final Map<String, dynamic> raw;

  final String? concept;
  final String? event;
  final String? news;
  final String? example;
  final String? distinction;
  final String? definition;
  final String? boundary;

  final String? when;
  final List<String> actors;
  final String? whatHappened;
  final String? theoreticalPosition;
  final List<String> disputes;

  final String? mechanism;
  final String? theoryLocation;
  final List<String> steps;

  final List<String> misreadings;
  final ({String kind, String text})? askBack;
  final List<LearnCitation> citations;
  final String confidence;

  /// 本次回答**没有本地原文支撑**（A 的诚实标记）
  final bool gap;

  /// 产生这条回答的提示词版本（A 与 B 对比用）
  final int promptVersion;

  LearnAnswer copyWith({bool? gap}) => LearnAnswer(
        intent: intent,
        raw: raw,
        concept: concept,
        event: event,
        news: news,
        example: example,
        distinction: distinction,
        definition: definition,
        boundary: boundary,
        when: when,
        actors: actors,
        whatHappened: whatHappened,
        theoreticalPosition: theoreticalPosition,
        disputes: disputes,
        mechanism: mechanism,
        theoryLocation: theoryLocation,
        steps: steps,
        misreadings: misreadings,
        askBack: askBack,
        citations: citations,
        confidence: confidence,
        gap: gap ?? this.gap,
        promptVersion: learnPromptVersion,
      );
}

/// 一条引用（层次按 skill 的四层次约定）
class LearnCitation {
  const LearnCitation({
    required this.layer,
    required this.work,
    this.locator = '',
    this.note = '',
    this.gap = false,
  });

  static List<LearnCitation> listFrom(Object? value) {
    if (value is! List) return const <LearnCitation>[];
    return <LearnCitation>[
      for (final Object? raw in value)
        if (raw is Map)
          LearnCitation(
            layer: raw['layer'] is String ? raw['layer'] as String : 'primary',
            work: raw['work'] is String ? raw['work'] as String : '',
            locator: raw['locator'] is String ? raw['locator'] as String : '',
            note: raw['note'] is String ? raw['note'] as String : '',
            gap: raw['gap'] == true,
          ),
    ].where((LearnCitation c) => c.work.isNotEmpty).toList();
  }

  /// primary / classic / western / contemporary
  final String layer;
  final String work;
  final String locator;
  final String note;

  /// 这条引用没有本地原文依据
  final bool gap;

  String get layerLabel => switch (layer) {
        'primary' => '一手',
        'classic' => '经典阐释',
        'western' => '西马阐释',
        'contemporary' => '当代研究',
        _ => layer,
      };
}

/// 可预期的答疑错误（界面直接显示 message）
class LearnException implements Exception {
  LearnException(this.message, {this.retryable = true});

  final String message;

  /// 重试有没有意义（key 错/额度用完就不该让用户反复点）
  final bool retryable;

  @override
  String toString() => message;
}

/// 后端抽象：A（云端直连）与 B（局域网桥）共用这一个接口
abstract class LearnBackend {
  /// 标识，界面显示用
  String get id;

  /// 人读的名字，例如「云端 · DeepSeek」
  String get label;

  Future<LearnAnswer> ask(LearnRequest request);
}

/// DeepSeek 直连后端（OpenAI 兼容协议）
///
/// 默认用于**户外**：不依赖局域网，只要手机有网。
/// 与 B 的区别是它没有 `zhmarx` 可查，所以带了本地证据（见 [LearnEvidence]）
/// 和内置事件卡，用"看得见原文"来补。
class DeepSeekBackend implements LearnBackend {
  DeepSeekBackend({
    required this.apiKey,
    this.baseUrl = 'https://api.deepseek.com',
    this.model = 'deepseek-chat',
    this.timeout = const Duration(seconds: 60),
  });

  final String apiKey;
  final String baseUrl;
  final String model;
  final Duration timeout;

  @override
  String get id => 'cloud';

  @override
  String get label => '云端 · $model';

  @override
  Future<LearnAnswer> ask(LearnRequest request) async {
    if (apiKey.trim().isEmpty) {
      throw LearnException('还没填 API key（设置 → 答疑）', retryable: false);
    }
    final String evidence = LearnEvidence.build(request);
    final String userMessage = buildUserMessage(
      question: request.question,
      bookTitle: request.bookTitle,
      chapter: request.chapter,
      paragraph: request.paragraph,
      quote: request.quote,
      context: request.context,
      evidenceBlock: evidence,
    );

    final List<Map<String, Object>> messages = <Map<String, Object>>[
      <String, Object>{'role': 'system', 'content': learnSystemPrompt},
      // 最近几轮只带问题与一句话摘要，避免上下文膨胀
      for (final ({String q, String a}) h in request.history.take(3))
        ...<Map<String, Object>>[
          <String, Object>{'role': 'user', 'content': h.q},
          <String, Object>{'role': 'assistant', 'content': h.a},
        ],
      <String, Object>{'role': 'user', 'content': userMessage},
    ];

    final HttpClient client = HttpClient()..connectionTimeout = timeout;
    try {
      final HttpClientRequest req = await client
          .postUrl(Uri.parse('${baseUrl.replaceAll(RegExp(r'/+$'), '')}/chat/completions'))
          .timeout(timeout);
      req.headers.contentType = ContentType.json;
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $apiKey');
      req.write(jsonEncode(<String, Object>{
        'model': model,
        'messages': messages,
        // 要求返回 JSON 对象，省掉"剥代码块"的脏活
        'response_format': <String, String>{'type': 'json_object'},
        'temperature': 0.3,
        'max_tokens': 2000,
        'stream': false,
      }));
      final HttpClientResponse res = await req.close().timeout(timeout);
      final String body = await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode == 401) {
        throw LearnException('API key 不对或已失效', retryable: false);
      }
      if (res.statusCode == 402 || res.statusCode == 403) {
        throw LearnException('余额不足或没有权限（HTTP ${res.statusCode}）',
            retryable: false);
      }
      if (res.statusCode == 429) {
        throw LearnException('请求太频繁，稍后再试');
      }
      if (res.statusCode != 200) {
        throw LearnException('请求失败（HTTP ${res.statusCode}）');
      }
      final Object? decoded = jsonDecode(body);
      if (decoded is! Map) throw LearnException('返回格式不对');
      final Object? choices = decoded['choices'];
      if (choices is! List || choices.isEmpty) {
        throw LearnException('返回里没有内容');
      }
      final Object? first = choices.first;
      final Object? message = first is Map ? first['message'] : null;
      final Object? content = message is Map ? message['content'] : null;
      if (content is! String || content.trim().isEmpty) {
        throw LearnException('返回内容为空');
      }
      final LearnAnswer answer = _parse(content);
      // 没有本地原文支撑就标 gap：A 与 B 的可靠性差别要显示出来，不能假装一样
      final bool hasLocal = evidence.contains('【本书原文');
      CrashLog.mark('答疑[云端] intent=${answer.intent} '
          '有本地证据=$hasLocal 引用数=${answer.citations.length}');
      return hasLocal ? answer : answer.copyWith(gap: true);
    } on SocketException catch (e) {
      throw LearnException('连不上服务器：${e.message}');
    } on TimeoutException {
      throw LearnException('请求超时（模型可能正忙）');
    } on FormatException catch (e) {
      throw LearnException('返回内容不是合法 JSON：${e.message}');
    } finally {
      client.close(force: true);
    }
  }

  /// 解析模型输出：允许它多包一层代码块或前后废话
  LearnAnswer _parse(String content) {
    String text = content.trim();
    // 去掉 ```json ... ``` 包裹
    if (text.startsWith('```')) {
      final int firstNewline = text.indexOf('\n');
      if (firstNewline > 0) text = text.substring(firstNewline + 1);
      if (text.endsWith('```')) {
        text = text.substring(0, text.length - 3);
      }
      text = text.trim();
    }
    // 从第一个 { 到最后一个 } 之间取（模型偶尔会加一句"好的"）
    final int start = text.indexOf('{');
    final int end = text.lastIndexOf('}');
    if (start >= 0 && end > start) {
      text = text.substring(start, end + 1);
    }
    final Object? decoded = jsonDecode(text);
    if (decoded is! Map<String, dynamic>) {
      throw LearnException('模型返回的不是 JSON 对象');
    }
    return LearnAnswer.fromJson(decoded);
  }
}

/// 局域网桥后端（v1.28.0）
///
/// 与 [DeepSeekBackend] **共用同一个 LearnAnswer schema 与同一个渲染器**，
/// 差别全在电脑那一侧：
/// - 完整 SKILL.md（约 21K 字，手机版只有 12K 精简版）→ 能引《九评》这类
///   手机版不会想到的一手文献，争议点也给得更全
/// - 书目探查（zhmarx 标题索引 + BookOrbit）→ 能说"你手边有没有这本书"
///
/// 桥不可达时抛 [LearnException]，由界面决定降级到云端还是只检索。
class LanBackend implements LearnBackend {
  LanBackend({
    required this.baseUrl,
    this.timeout = const Duration(seconds: 120),
  });

  /// 形如 `http://192.168.10.18:8770`
  final String baseUrl;
  final Duration timeout;

  @override
  String get id => 'lan';

  @override
  String get label => '电脑 · 全库检索';

  Uri get _askUri =>
      Uri.parse('${baseUrl.replaceAll(RegExp(r'/+$'), '')}/learn/ask');

  @override
  Future<LearnAnswer> ask(LearnRequest request) async {
    final HttpClient client = HttpClient()..connectionTimeout = timeout;
    try {
      final HttpClientRequest req =
          await client.postUrl(_askUri).timeout(timeout);
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(<String, Object?>{
        'question': request.question,
        'bookTitle': request.bookTitle,
        'chapter': request.chapter,
        'paragraph': request.paragraph,
        'quote': request.quote,
        'context': request.context,
        // 手机把本地检索结果一起发过去：桥有 skill 但没有这台手机上的书
        'evidence': LearnEvidence.build(request),
        'history': <Map<String, String>>[
          for (final ({String q, String a}) h in request.history.take(3))
            <String, String>{'q': h.q, 'a': h.a},
        ],
      }));
      final HttpClientResponse res = await req.close().timeout(timeout);
      final String body =
          await res.transform(utf8.decoder).join().timeout(timeout);
      if (res.statusCode != 200) {
        throw LearnException('电脑桥返回 HTTP ${res.statusCode}');
      }
      final Object? decoded = jsonDecode(body);
      if (decoded is! Map) throw LearnException('电脑桥返回格式不对');
      if (decoded['ok'] != true) {
        final String msg = decoded['message'] is String
            ? decoded['message'] as String
            : '电脑桥没给出原因';
        // 桥没配 key 是"可以降级到云端"的情况，别让用户以为出故障
        throw LearnException(msg, retryable: false);
      }
      final Object? answer = decoded['answer'];
      if (answer is! Map<String, dynamic>) {
        throw LearnException('电脑桥没有返回 answer');
      }
      final LearnAnswer parsed = LearnAnswer.fromJson(answer);
      CrashLog.mark('答疑[电脑] intent=${parsed.intent} '
          'gap=${parsed.gap} 引用数=${parsed.citations.length}');
      return parsed;
    } on SocketException catch (e) {
      throw LearnException('连不上电脑（${e.message}）：确认同一 WiFi、桥已启动');
    } on TimeoutException {
      throw LearnException('电脑桥超时（模型可能正忙）');
    } finally {
      client.close(force: true);
    }
  }

  /// 健康检查：界面用它决定走桥还是走云端
  Future<bool> ping() async {
    final HttpClient client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 3);
    try {
      final Uri uri =
          Uri.parse('${baseUrl.replaceAll(RegExp(r'/+$'), '')}/learn/health');
      final HttpClientRequest req =
          await client.getUrl(uri).timeout(const Duration(seconds: 3));
      final HttpClientResponse res =
          await req.close().timeout(const Duration(seconds: 3));
      return res.statusCode == 200;
    } catch (_) {
      return false;
    } finally {
      client.close(force: true);
    }
  }
}

/// 本地证据拼装（v1.27.0）
///
/// 这是让 A 从"凭记忆说"变成"看着原文说"的关键一步：
/// 1. 问题/选中句里命中的术语锚点与事件卡（内置知识）
/// 2. 这些词在**本书**里的分布与原文（走 v1.26.0 的检索）
///
/// 全部本地完成，几十毫秒；没有网络也能算出来（只是没法发出去）。
class LearnEvidence {
  const LearnEvidence._();

  /// 拼出证据块；没有可用证据时返回空串
  static String build(LearnRequest request) {
    final StringBuffer buf = StringBuffer();
    final String haystack = <String>[
      request.question,
      if (request.quote != null) request.quote!,
    ].join(' ');

    // 1) 内置术语锚点
    final List<TermAnchor> terms = matchTerms(haystack);
    if (terms.isNotEmpty) {
      buf.writeln('【术语锚点（内置，供定位，不要照抄）】');
      for (final TermAnchor t in terms) {
        buf.writeln(t.asPrompt);
      }
    }

    // 2) 内置事件卡
    final List<EventCard> events = matchEvents(haystack);
    if (events.isNotEmpty) {
      buf.writeln();
      for (final EventCard e in events) {
        buf.writeln(e.asPrompt);
        buf.writeln();
      }
    }

    // 3) 本书里的原文证据
    final StructuredDocument? doc = request.document;
    if (doc != null && !doc.isEmpty) {
      final List<String> needles = _searchTerms(request, terms, events);
      if (needles.isNotEmpty) {
        String block = '';
        for (final String needle in needles) {
          final List<SearchHit> hits = BookSearch.inDocument(doc, needle, limit: 60);
          if (hits.isEmpty) continue;
          final WordStats st = BookSearch.stats(hits);
          block += '「$needle」全书 ${st.total} 处';
          if (st.first != null) {
            block += '，首次出现 第 ${st.first!.$1 + 1} 章第 ${st.first!.$2 + 1} 段';
          }
          if (st.topChapter != null) {
            block += '，最集中 第 ${st.topChapter! + 1} 章（${st.topChapterCount} 处）';
          }
          block += '\n';
          for (final SearchHit h in hits.take(3)) {
            block += '  · ${h.location}：${h.text}\n';
          }
        }
        if (block.isNotEmpty) {
          buf.writeln('【本书原文（可以引用这些位置）】');
          buf.write(block);
        }
      }
    }
    return buf.toString().trim();
  }

  /// 决定拿哪些词去书里检索
  ///
  /// 优先用内置知识命中的术语名（最准），否则退到"从问题里切出来的实词"。
  /// 不做分词器：切坏了顶多查不到，而查不到只是少一条证据，不会说出错话。
  static List<String> _searchTerms(
    LearnRequest request,
    List<TermAnchor> terms,
    List<EventCard> events,
  ) {
    final List<String> out = <String>[];
    void add(String s) {
      final String t = s.trim();
      if (t.length < 2 || t.length > 12) return;
      if (!out.contains(t)) out.add(t);
    }

    for (final TermAnchor t in terms) {
      add(t.term);
    }
    for (final EventCard e in events) {
      add(e.name);
    }
    // 问题里的实词（去掉疑问词与虚词后剩下的片段）
    for (final String piece in _splitQuestion(request.question)) {
      add(piece);
      if (out.length >= 5) break;
    }
    // 用户选中的句子：把它整句去书里搜，能找出"作者别处有没有说过同样的话"
    final String? quote = request.quote?.trim();
    if (quote != null && quote.length >= 6 && quote.length <= 12) add(quote);
    return out.take(5).toList();
  }

  /// 极简切词：按标点/空白切开，再剔掉疑问与虚词
  static List<String> _splitQuestion(String question) {
    final List<String> raw = question
        .split(RegExp(r'[，。？！、；：,\.\?!;:\s（）()《》"“”]+'))
        .map((String s) => s.trim())
        .where((String s) => s.isNotEmpty)
        .toList();
    const List<String> noise = <String>[
      '什么是', '是什么', '为什么', '怎么样', '怎么', '如何', '请问', '这个', '那个',
      '一下', '区别', '关系', '意思', '解释', '讲讲', '说说', '吗', '呢', '的', '了',
      '和', '与', '以及', '还有', '是不是', '能不能', '可不可以',
    ];
    final List<String> out = <String>[];
    for (final String s in raw) {
      String t = s;
      for (final String n in noise) {
        t = t.replaceAll(n, ' ');
      }
      for (final String piece in t.split(RegExp(r'\s+'))) {
        if (piece.length >= 2) out.add(piece);
      }
    }
    return out;
  }
}
