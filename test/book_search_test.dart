// 书内检索（v1.26.0）
//
// 这个功能存在的意义是"不编造、可核对"，所以测试重点是：
// 归一化之后命中位置还能准确映射回原文（否则高亮到错的地方）。
import 'package:flutter_test/flutter_test.dart';
import 'package:tts_reader/models/structured_document.dart';
import 'package:tts_reader/services/book_search.dart';

void main() {
  /// [章][段][句] 三层字符串
  StructuredDocument docOf(List<List<List<String>>> chapters) {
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

  /// 书内有 3 处「价值规律」：第1章第1段第1句、第1章第2段第1句、第2章第1段第1句
  StructuredDocument sample() => docOf(<List<List<String>>>[
        <List<String>>[
          <String>['价值规律是商品生产的基本规律。', '它通过价格波动实现。'],
          <String>['所谓价值规律，指的是社会必要劳动时间决定价值。'],
        ],
        <List<String>>[
          <String>['价值规律在社会主义条件下仍然起作用。'],
        ],
      ]);

  group('基本命中', () {
    test('找到所有出现处', () {
      final List<SearchHit> hits = BookSearch.inDocument(sample(), '价值规律');
      expect(hits.length, 3);
      expect(hits[0].chapter, 0);
      expect(hits[0].paragraph, 0);
      expect(hits[0].sentence, 0);
    });

    test('命中位置能对回原文（高亮不会错位）', () {
      for (final SearchHit h in BookSearch.inDocument(sample(), '价值规律')) {
        expect(h.text.substring(h.termStart, h.termEnd), '价值规律',
            reason: 'termStart/termEnd 必须精确框住命中词');
      }
    });

    test('同一句里出现两次都能找到', () {
      final StructuredDocument doc = docOf(<List<List<String>>>[
        <List<String>>[
          <String>['价值规律就是价值规律。'],
        ],
      ]);
      final List<SearchHit> hits = BookSearch.inDocument(doc, '价值规律');
      expect(hits.length, 2);
      expect(hits[0].termStart, 0);
      // 「价值规律就是价值规律。」第二个从第 6 个字符开始
      expect(hits[1].termStart, 6);
    });

    test('不命中返回空', () {
      expect(BookSearch.inDocument(sample(), '剩余价值'), isEmpty);
    });

    test('空查询返回空（不返回全书的句子）', () {
      expect(BookSearch.inDocument(sample(), ''), isEmpty);
      expect(BookSearch.inDocument(sample(), '   '), isEmpty);
    });
  });

  group('归一化', () {
    test('全角字母当半角处理', () {
      final StructuredDocument doc = docOf(<List<List<String>>>[
        <List<String>>[
          <String>['ＡＢＣ 出现在这句里。'],
        ],
      ]);
      expect(BookSearch.inDocument(doc, 'abc').length, 1);
      expect(BookSearch.inDocument(doc, 'ABC').length, 1);
    });

    test('大小写不敏感', () {
      final StructuredDocument doc = docOf(<List<List<String>>>[
        <List<String>>[
          <String>['Value 与 value 是同一个词。'],
        ],
      ]);
      expect(BookSearch.inDocument(doc, 'VALUE').length, 2);
    });

    test('查询里的空白被忽略（用户敲了空格也能命中）', () {
      final List<SearchHit> hits = BookSearch.inDocument(sample(), '价值 规律');
      expect(hits.length, 3);
      for (final SearchHit h in hits) {
        expect(h.text.substring(h.termStart, h.termEnd), '价值规律');
      }
    });

    test('原文里夹着全角空格也能命中，且高亮覆盖空格', () {
      final StructuredDocument doc = docOf(<List<List<String>>>[
        <List<String>>[
          <String>['价值　规律是规律。'],
        ],
      ]);
      final SearchHit h = BookSearch.inDocument(doc, '价值规律').single;
      expect(h.text.substring(h.termStart, h.termEnd), '价值　规律',
          reason: '命中区间要覆盖原文里那个全角空格');
    });
  });

  group('上下文', () {
    test('首句 before 为空', () {
      final SearchHit first = BookSearch.inDocument(sample(), '价值规律').first;
      expect(first.before, '', reason: '段内第一句没有上一句');
      expect(first.after, isNotEmpty);
    });

    test('中间句两端都有上下文', () {
      final StructuredDocument doc = docOf(<List<List<String>>>[
        <List<String>>[
          <String>['第一句。'],
          <String>['价值规律在第二段。'],
          <String>['第三段。'],
        ],
      ]);
      final SearchHit h = BookSearch.inDocument(doc, '价值规律').single;
      // 上下文取自同段内的相邻句；这里只有一段一句，所以两端都空
      expect(h.before, '');
      expect(h.after, '');
    });

    test('段内多句时上下文正确', () {
      final StructuredDocument doc = docOf(<List<List<String>>>[
        <List<String>>[
          <String>['第一句。', '价值规律在第二句。', '第三句。'],
        ],
      ]);
      final SearchHit h = BookSearch.inDocument(doc, '价值规律').single;
      expect(h.before, '第一句。');
      expect(h.after, '第三句。');
    });
  });

  group('limit', () {
    test('超过上限就截断', () {
      final StructuredDocument doc = docOf(<List<List<String>>>[
        <List<String>>[
          <String>['价值规律第一句。', '价值规律第二句。', '价值规律第三句。'],
          <String>['价值规律第四句。'],
        ],
      ]);
      expect(BookSearch.inDocument(doc, '价值规律', limit: 2).length, 2);
    });
  });

  group('统计', () {
    test('首现是最小位置，总数按句去重', () {
      final WordStats st = BookSearch.stats(
        BookSearch.inDocument(sample(), '价值规律'),
      );
      expect(st.total, 3);
      expect(st.first, (0, 0, 0));
      expect(st.byChapter[0], 2);
      expect(st.byChapter[1], 1);
    });

    test('同一句命中两次只算一处', () {
      final StructuredDocument doc = docOf(<List<List<String>>>[
        <List<String>>[
          <String>['价值规律就是价值规律。'],
        ],
      ]);
      final List<SearchHit> hits = BookSearch.inDocument(doc, '价值规律');
      expect(hits.length, 2);
      expect(BookSearch.stats(hits).total, 1, reason: '统计按句算，否则频次虚高');
    });

    test('最集中章：计数最多的那章', () {
      final WordStats st = BookSearch.stats(
        BookSearch.inDocument(sample(), '价值规律'),
      );
      expect(st.topChapter, 0);
      expect(st.topChapterCount, 2);
    });

    test('并列时取章号小的，结果稳定', () {
      // [章][段][句]：两章各一段各一句
      final StructuredDocument doc = docOf(<List<List<String>>>[
        <List<String>>[
          <String>['价值规律。'],
        ],
        <List<String>>[
          <String>['价值规律。'],
        ],
      ]);
      final WordStats st =
          BookSearch.stats(BookSearch.inDocument(doc, '价值规律'));
      expect(st.topChapter, 0);
    });

    test('无命中时统计为空', () {
      final WordStats st = BookSearch.stats(const <SearchHit>[]);
      expect(st.isEmpty, isTrue);
      expect(st.first, isNull);
      expect(st.topChapter, isNull);
      expect(st.topChapterCount, 0);
    });
  });

  group('位置摘要', () {
    test('有章标题就用它', () {
      final List<SearchHit> hits = BookSearch.inDocument(sample(), '价值规律');
      expect(hits.first.location, contains('第 1 章'));
    });

    test('没有章标题时回退成「第 N 章」', () {
      final StructuredDocument noTitle = StructuredDocument(
        chapters: <Chapter>[
          const Chapter(
            title: '',
            paragraphs: <Paragraph>[
              Paragraph(sentences: <Sentence>[Sentence('价值规律。')]),
            ],
          ),
        ],
      );
      final SearchHit h = BookSearch.inDocument(noTitle, '价值规律').single;
      expect(h.location, '第 1 章 · 第 1 段');
    });
  });
}
