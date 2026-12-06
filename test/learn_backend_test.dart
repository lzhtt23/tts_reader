// 答疑后端（v1.27.0）
//
// 重点测三件容易出错的事：
// 1. 模型返回的 JSON 各种畸形（多包代码块、缺字段、字段类型错）不能让界面崩
// 2. 本地证据拼装要能命中断言，且**没证据时不能假装有**（gap 标记）
// 3. 内置知识按需命中，不能一次把 24 张卡全塞进 prompt
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tts_reader/models/structured_document.dart';
import 'package:tts_reader/services/learn_backend.dart';
import 'package:tts_reader/services/learn_knowledge.dart';
import 'package:tts_reader/services/learn_prompt.dart';

void main() {
  StructuredDocument bookOf(List<List<List<String>>> chapters) {
    return StructuredDocument(
      chapters: <Chapter>[
        for (int c = 0; c < chapters.length; c++)
          Chapter(
            title: '第 ${c + 1} 章',
            paragraphs: <Paragraph>[
              for (final List<String> para in chapters[c])
                Paragraph(
                  sentences: <Sentence>[
                    for (final String s in para) Sentence(s),
                  ],
                ),
            ],
          ),
      ],
    );
  }

  group('LearnAnswer 解析', () {
    test('正常 JSON 全字段解析', () {
      final LearnAnswer a = LearnAnswer.fromJson(<String, dynamic>{
        'intent': 'concept',
        'concept': '价值规律',
        'example': '例子',
        'distinction': '对比',
        'definition': '定义',
        'boundary': '边界',
        'misreadings': <dynamic>['误读一'],
        'askBack': <String, dynamic>{'kind': 'retell', 'text': '复述一下'},
        'citations': <dynamic>[
          <String, dynamic>{
            'layer': 'primary',
            'work': '《资本论》第一卷',
            'locator': '第 3 章',
          },
        ],
        'confidence': '机制明确',
      });
      expect(a.intent, 'concept');
      expect(a.concept, '价值规律');
      expect(a.misreadings, <String>['误读一']);
      expect(a.askBack?.text, '复述一下');
      expect(a.citations.single.layerLabel, '一手');
      expect(a.confidence, '机制明确');
    });

    test('缺字段全部容错，不抛', () {
      final LearnAnswer a = LearnAnswer.fromJson(<String, dynamic>{});
      expect(a.intent, 'concept', reason: '缺 intent 时默认按概念讲');
      expect(a.concept, isNull);
      expect(a.misreadings, isEmpty);
      expect(a.citations, isEmpty);
      expect(a.askBack, isNull);
    });

    test('字段类型错也不崩', () {
      final LearnAnswer a = LearnAnswer.fromJson(<String, dynamic>{
        'intent': 123, // 不是字符串
        'concept': <String>['不是字符串'],
        'misreadings': '不是数组',
        'citations': '不是数组',
        'askBack': '不是对象',
      });
      expect(a.intent, 'concept');
      expect(a.concept, isNull);
      expect(a.misreadings, isEmpty);
      expect(a.citations, isEmpty);
      expect(a.askBack, isNull);
    });

    test('askBack 里 text 为空时视为没有', () {
      final LearnAnswer a = LearnAnswer.fromJson(<String, dynamic>{
        'askBack': <String, dynamic>{'kind': 'retell', 'text': '   '},
      });
      expect(a.askBack, isNull);
    });

    test('引用里没有 work 的条目被丢弃', () {
      final LearnAnswer a = LearnAnswer.fromJson(<String, dynamic>{
        'citations': <dynamic>[
          <String, dynamic>{'layer': 'primary', 'work': ''},
          <String, dynamic>{'layer': 'primary', 'work': '《资本论》'},
        ],
      });
      expect(a.citations.length, 1);
      expect(a.citations.single.work, '《资本论》');
    });

    test('四层次标签映射', () {
      expect(
        const LearnCitation(layer: 'classic', work: 'x').layerLabel,
        '经典阐释',
      );
      expect(
        const LearnCitation(layer: 'western', work: 'x').layerLabel,
        '西马阐释',
      );
      expect(
        const LearnCitation(layer: 'contemporary', work: 'x').layerLabel,
        '当代研究',
      );
    });

    test('copyWith(gap) 只改 gap', () {
      final LearnAnswer a = LearnAnswer.fromJson(<String, dynamic>{
        'intent': 'history',
        'event': '苏共二十大',
      });
      final LearnAnswer g = a.copyWith(gap: true);
      expect(g.gap, isTrue);
      expect(a.gap, isFalse);
      expect(g.event, '苏共二十大');
    });
  });

  group('内置知识命中', () {
    test('问题命中事件卡', () {
      final List<EventCard> hits = matchEvents('苏共二十大到底发生了什么');
      expect(hits.length, 1);
      expect(hits.single.name, '苏共二十大');
      expect(hits.single.asPrompt, contains('1956'));
    });

    test('别名也能命中', () {
      expect(matchEvents('秘密报告讲了什么').single.name, '苏共二十大');
    });

    test('一次最多附两张卡（不能把整个文件塞进 prompt）', () {
      final List<EventCard> hits = matchEvents('苏共二十大和文化大革命');
      expect(hits.length, lessThanOrEqualTo(2));
    });

    test('问题命中术语锚点', () {
      // 「剩余价值」会同时命中「剩余价值」与「绝对剩余价值」等锚点（包含匹配），
      // 所以这里断言包含，不去要求唯一
      final List<TermAnchor> hits = matchTerms('什么是剩余价值');
      expect(hits.map((TermAnchor t) => t.term), contains('剩余价值'));
      expect(hits.first.asPrompt, contains('阶梯'));
    });

    test('没命中返回空（不能乱给）', () {
      expect(matchEvents('今天天气怎么样'), isEmpty);
      expect(matchTerms('今天天气怎么样'), isEmpty);
    });

    test('所有事件卡都有别名与事实内容（防止以后加卡漏字段）', () {
      for (final EventCard c in eventCards) {
        expect(c.name, isNotEmpty);
        expect(c.aliases, isNotEmpty, reason: '${c.name} 缺别名');
        expect(c.when, isNotEmpty, reason: '${c.name} 缺时间');
        expect(c.summary.length, greaterThan(40), reason: '${c.name} 事实太短');
      }
    });

    test('所有术语锚点都有阶梯位置', () {
      for (final TermAnchor t in termAnchors) {
        expect(t.term, isNotEmpty);
        expect(t.gist.length, greaterThan(10), reason: '${t.term} 定义太短');
        expect(t.rung, contains('→'), reason: '${t.term} 缺阶梯');
      }
    });
  });

  group('本地证据拼装', () {
    LearnRequest req({
      required String question,
      String? quote,
      StructuredDocument? doc,
    }) =>
        LearnRequest(
          question: question,
          bookTitle: '测试书',
          chapter: 1,
          paragraph: 2,
          quote: quote,
          document: doc,
        );

    test('命中术语锚点 + 本书原文分布', () {
      final StructuredDocument doc = bookOf(<List<List<String>>>[
        <List<String>>[
          <String>['剩余价值是资本主义生产的直接目的。', '另一句。'],
        ],
      ]);
      final String ev = LearnEvidence.build(req(
        question: '什么是剩余价值？',
        doc: doc,
      ));
      expect(ev, contains('术语锚点'), reason: '应带上内置锚点');
      expect(ev, contains('本书原文'), reason: '应在书里检索到');
      expect(ev, contains('第 1 章第 1 段'), reason: '应给出首现位置');
    });

    test('问题命中事件卡时带卡', () {
      final String ev = LearnEvidence.build(
        req(question: '苏共二十大是怎么回事'),
      );
      expect(ev, contains('苏共二十大'));
      expect(ev, contains('1956'));
    });

    test('书里没有这个词时不留"本书原文"小标题', () {
      final StructuredDocument doc = bookOf(<List<List<String>>>[
        <List<String>>[
          <String>['这本书里没有别的词。'],
        ],
      ]);
      final String ev = LearnEvidence.build(req(
        question: '什么是剩余价值？',
        doc: doc,
      ));
      expect(ev, contains('术语锚点'), reason: '锚点仍应有');
      expect(ev, isNot(contains('【本书原文')), reason: '没有就别说有');
    });

    test('完全没有命中时返回空串（gap 判据依赖它）', () {
      final String ev = LearnEvidence.build(req(question: '今天天气怎么样'));
      expect(ev, isEmpty);
    });

    test('空问题返回空串', () {
      expect(LearnEvidence.build(req(question: '   ')), isEmpty);
    });

    test('证据里有原文时，调用方据 【本书原文 判断"有支撑"', () {
      final StructuredDocument doc = bookOf(<List<List<String>>>[
        <List<String>>[
          <String>['剩余价值被无偿占有。'],
        ],
      ]);
      final String ev = LearnEvidence.build(req(
        question: '剩余价值是什么',
        doc: doc,
      ));
      // DeepSeekBackend 就是靠这个子串决定 gap
      expect(ev.contains('【本书原文'), isTrue);
    });
  });

  group('请求拼装', () {
    test('带位置、引用、上下文与证据', () {
      final String msg = buildUserMessage(
        question: '这段什么意思',
        bookTitle: '苏联社会主义经济问题',
        chapter: 2,
        paragraph: 40,
        quote: '而被剥夺了生产资料的工人',
        context: '上下文在这里',
        evidenceBlock: '【本书原文】…',
      );
      expect(msg, contains('第 3 章'));
      expect(msg, contains('第 41 段'));
      expect(msg, contains('【选中的原文】'));
      expect(msg, contains('【本段上下文】'));
      expect(msg, contains('【本书原文】'));
      expect(msg, contains('【我的问题】这段什么意思'));
    });

    test('超长引用被截断（不能把整段塞进请求）', () {
      final String msg = buildUserMessage(
        question: 'q',
        bookTitle: 'b',
        quote: '字' * 1000,
      );
      expect(msg.length, lessThan(1200), reason: '引用应有上限');
      expect(msg, contains('…'));
    });

    test('没有位置时不留空括号', () {
      final String msg = buildUserMessage(question: 'q', bookTitle: 'b');
      expect(msg, contains('《b》'));
      expect(msg, isNot(contains('第 null 章')));
    });
  });

  group('提示词体积', () {
    test('常驻提示词不超过 12KB（否则每次请求都多付一遍钱）', () {
      final int bytes = utf8.encode(learnSystemPrompt).length;
      expect(bytes, lessThan(12 * 1024), reason: '当前 $bytes 字节');
    });

    test('提示词包含三类任务与引用四层次（防止以后改漏）', () {
      expect(learnSystemPrompt, contains('类型 A：名词'));
      expect(learnSystemPrompt, contains('类型 B：历史事件'));
      expect(learnSystemPrompt, contains('类型 C：结合时事'));
      expect(learnSystemPrompt, contains('primary'));
      expect(learnSystemPrompt, contains('不要编造书名'));
    });
  });

  group('DeepSeek 后端', () {
    test('没填 key 时直接给出可操作提示，不发请求', () async {
      final DeepSeekBackend backend = DeepSeekBackend(apiKey: '');
      await expectLater(
        backend.ask(const LearnRequest(question: 'q', bookTitle: 'b')),
        throwsA(predicate((Object e) =>
            e is LearnException &&
            !e.retryable &&
            e.message.contains('API key'))),
      );
    });

    test('连不上时抛可读错误', () async {
      final DeepSeekBackend backend = DeepSeekBackend(
        apiKey: 'sk-test',
        baseUrl: 'http://127.0.0.1:1', // 必然拒绝
        timeout: const Duration(milliseconds: 800),
      );
      await expectLater(
        backend.ask(const LearnRequest(question: 'q', bookTitle: 'b')),
        throwsA(isA<LearnException>()),
      );
    });
  });
}
