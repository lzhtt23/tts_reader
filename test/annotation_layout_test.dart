// 批注区间合并与取词（v1.25.0）
//
// 正文的 span 是线性的：一段字符只能有一种底色。同段多条批注（还可能重叠）
// 必须先裁成不重叠的切片，否则同一字符被两种底色覆盖，Flutter 只会随机显示一种。
import 'package:flutter_test/flutter_test.dart';
import 'package:tts_reader/models/annotation.dart';
import 'package:tts_reader/services/annotation_layout.dart';

void main() {
  Annotation a(int start, int end, {String id = 'a', int minute = 0}) =>
      Annotation(
        id: id,
        documentId: 'd',
        chapter: 0,
        paragraph: 0,
        charStart: start,
        charEnd: end,
        quote: '',
        note: '',
        tags: const <String>[],
        kind: AnnotationKind.highlight,
        at: DateTime(2024, 1, 1).add(Duration(minutes: minute)),
      );

  /// 把切片压成"无批注用 . 、有批注用 id 首字母"的字符串，方便断言
  ///
  /// ⚠️ 只用于单字符 id：多字符 id 会让每个字符重复 id 长度份，长度断言会莫名失败
  String shape(List<AnnotationSlice> slices, int length) {
    final StringBuffer buf = StringBuffer();
    for (final AnnotationSlice s in slices) {
      final String ch = s.hasNote ? s.annotation!.id : '.';
      buf.write(ch * s.length);
    }
    expect(buf.length, length, reason: '切片必须铺满整段');
    return buf.toString();
  }

  group('切片', () {
    test('没有批注 → 一整段无归属', () {
      final List<AnnotationSlice> s =
          sliceAnnotations(paragraphLength: 10, annotations: const <Annotation>[]);
      expect(s.length, 1);
      expect(s.first.hasNote, isFalse);
      expect(shape(s, 10), '.' * 10);
    });

    test('单条批注', () {
      final List<AnnotationSlice> s = sliceAnnotations(
        paragraphLength: 10,
        annotations: <Annotation>[a(3, 6, id: 'x')],
      );
      expect(shape(s, 10), '...xxx....');
    });

    test('首尾贴边的批注', () {
      final List<AnnotationSlice> head = sliceAnnotations(
        paragraphLength: 5,
        annotations: <Annotation>[a(0, 2, id: 'h')],
      );
      expect(shape(head, 5), 'hh...');
      final List<AnnotationSlice> tail = sliceAnnotations(
        paragraphLength: 5,
        annotations: <Annotation>[a(3, 5, id: 't')],
      );
      expect(shape(tail, 5), '...tt');
    });

    test('相邻但不重叠的两条 → 各自成段', () {
      final List<AnnotationSlice> s = sliceAnnotations(
        paragraphLength: 8,
        annotations: <Annotation>[a(0, 3, id: 'p'), a(3, 6, id: 'q')],
      );
      expect(shape(s, 8), 'pppqqq..');
    });

    test('重叠：后画的赢', () {
      final List<AnnotationSlice> s = sliceAnnotations(
        paragraphLength: 10,
        annotations: <Annotation>[
          a(0, 6, id: 'o', minute: 0),
          a(4, 9, id: 'n', minute: 5),
        ],
      );
      // 0-3 归旧批注，4-8 归新批注（后画的盖住），9 无
      expect(shape(s, 10), 'oooo' 'nnnnn' '.');
    });

    test('完全包含：后画的小区间盖住大区间中段', () {
      final List<AnnotationSlice> s = sliceAnnotations(
        paragraphLength: 10,
        annotations: <Annotation>[
          a(0, 10, id: 'b', minute: 0),
          a(4, 6, id: 's', minute: 3),
        ],
      );
      expect(shape(s, 10), 'bbbb' 'ss' 'bbbb');
    });

    test('越界区间被裁剪而不是崩', () {
      final List<AnnotationSlice> s = sliceAnnotations(
        paragraphLength: 6,
        annotations: <Annotation>[a(-5, 100, id: 'x')],
      );
      expect(shape(s, 6), 'xxxxxx');
    });

    test('空区间 / 反向区间被丢弃', () {
      final List<AnnotationSlice> s = sliceAnnotations(
        paragraphLength: 5,
        annotations: <Annotation>[a(2, 2, id: 'e'), a(4, 2, id: 'r')],
      );
      expect(shape(s, 5), '.....');
    });

    test('段落长度为 0 → 空结果', () {
      expect(
        sliceAnnotations(paragraphLength: 0, annotations: <Annotation>[a(0, 3)]),
        isEmpty,
      );
    });

    test('同样的输入永远同样的结果（at 相同时按 id 稳定）', () {
      final List<Annotation> same = <Annotation>[
        a(0, 5, id: 'b', minute: 0),
        a(0, 5, id: 'a', minute: 0),
      ];
      final String first = shape(
        sliceAnnotations(paragraphLength: 6, annotations: same),
        6,
      );
      final String again = shape(
        sliceAnnotations(paragraphLength: 6, annotations: same.reversed.toList()),
        6,
      );
      expect(first, again);
      expect(first, 'bbbbb.',
          reason: '时间相同就按 id 升序先画，靠后的覆盖靠前的 —— 只要确定即可');
    });
  });

  group('命中', () {
    test('落在批注内返回它，落在外面返回 null', () {
      final List<Annotation> list = <Annotation>[a(3, 6, id: 'x')];
      expect(annotationAt(charIndex: 3, annotations: list)?.id, 'x');
      expect(annotationAt(charIndex: 5, annotations: list)?.id, 'x');
      expect(annotationAt(charIndex: 6, annotations: list), isNull,
          reason: '半开区间，右端不算');
      expect(annotationAt(charIndex: 0, annotations: list), isNull);
    });

    test('重叠时取最晚画的那条', () {
      final List<Annotation> list = <Annotation>[
        a(0, 5, id: 'old', minute: 0),
        a(2, 8, id: 'new', minute: 1),
      ];
      expect(annotationAt(charIndex: 3, annotations: list)?.id, 'new');
    });
  });

  group('裁到句子', () {
    AnnotationSlice note(int start, int end, String id) => AnnotationSlice(
      start: start,
      end: end,
      annotation: a(start, end, id: id),
    );

    test('句子之外的批注被丢掉', () {
      final List<AnnotationSlice> out = clipToSentence(
        sentenceStart: 10,
        sentenceLength: 5,
        paragraphSlices: <AnnotationSlice>[
          note(0, 5, 'x'),   // 全在句子前
          note(11, 13, 'y'), // 落在 [10,15) 内
          note(20, 25, 'z'), // 全在句子后
        ],
      );
      expect(out.length, 1);
      expect(out.first.start, 1, reason: '转成句内相对偏移');
      expect(out.first.end, 3);
    });

    test('跨句的批注被裁到本句边界', () {
      final List<AnnotationSlice> out = clipToSentence(
        sentenceStart: 10,
        sentenceLength: 5,
        paragraphSlices: <AnnotationSlice>[note(8, 13, 'x')],
      );
      expect(out.single.start, 0);
      expect(out.single.end, 3);
    });

    test('无批注切片被忽略', () {
      final List<AnnotationSlice> out = clipToSentence(
        sentenceStart: 0,
        sentenceLength: 4,
        paragraphSlices: <AnnotationSlice>[
          const AnnotationSlice(start: 0, end: 4, annotation: null),
        ],
      );
      expect(out, isEmpty);
    });
  });

  group('句内切分', () {
    List<SpanPiece> split({
      required int length,
      ({int start, int end})? word,
      List<AnnotationSlice> notes = const <AnnotationSlice>[],
    }) => splitSentence(length: length, word: word, annotations: notes);

    test('没有任何标记 → 一整段', () {
      final List<SpanPiece> p = split(length: 6);
      expect(p.length, 1);
      expect(p.single.start, 0);
      expect(p.single.end, 6);
      expect(p.single.inWord, isFalse);
      expect(p.single.hasAnnotation, isFalse);
    });

    test('只有词 → 三段', () {
      final List<SpanPiece> p =
          split(length: 6, word: (start: 2, end: 4));
      expect(p.map((SpanPiece e) => '${e.start}-${e.end}'), <String>[
        '0-2',
        '2-4',
        '4-6',
      ]);
      expect(p[1].inWord, isTrue);
    });

    test('只有批注 → 三段，中间那段带批注', () {
      final List<SpanPiece> p = split(
        length: 6,
        notes: <AnnotationSlice>[
          AnnotationSlice(start: 2, end: 4, annotation: a(2, 4, id: 'x')),
        ],
      );
      expect(p.length, 3);
      expect(p[1].hasAnnotation, isTrue);
      expect(p[0].hasAnnotation, isFalse);
    });

    test('词与批注交叉 → 切点取并集，片段互不重叠且铺满', () {
      final List<SpanPiece> p = split(
        length: 10,
        word: (start: 3, end: 7),
        notes: <AnnotationSlice>[
          AnnotationSlice(start: 5, end: 9, annotation: a(5, 9, id: 'x')),
        ],
      );
      // 切点 0,3,5,7,9,10
      expect(p.map((SpanPiece e) => '${e.start}-${e.end}'), <String>[
        '0-3', '3-5', '5-7', '7-9', '9-10',
      ]);
      expect(p[1].inWord, isTrue);
      expect(p[1].hasAnnotation, isFalse);
      expect(p[2].inWord, isTrue, reason: '5-7 同时属于词和批注');
      expect(p[2].hasAnnotation, isTrue);
      expect(p[3].inWord, isFalse);
      expect(p[3].hasAnnotation, isTrue);
      // 铺满且不重叠
      int at = 0;
      for (final SpanPiece e in p) {
        expect(e.start, at);
        at = e.end;
      }
      expect(at, 10);
    });

    test('词区间越界被夹紧', () {
      final List<SpanPiece> p =
          split(length: 5, word: (start: -3, end: 99));
      expect(p.fold<int>(0, (int s, SpanPiece e) => s + e.length), 5);
      expect(p.every((SpanPiece e) => e.inWord), isTrue);
    });

    test('空的词区间退化成只有批注', () {
      final List<SpanPiece> p =
          split(length: 5, word: (start: 3, end: 3));
      expect(p.length, 1);
      expect(p.single.inWord, isFalse);
    });

    test('批注越界不影响铺满', () {
      final List<SpanPiece> p = split(
        length: 5,
        notes: <AnnotationSlice>[
          AnnotationSlice(start: -5, end: 99, annotation: a(-5, 99, id: 'x')),
        ],
      );
      expect(p.length, 1);
      expect(p.single.hasAnnotation, isTrue);
      expect(p.single.end, 5);
    });

    test('长度为 0 返回空', () {
      expect(split(length: 0), isEmpty);
    });
  });

  group('长按取词', () {
    test('中文连续片段', () {
      const String text = '商品的价值由社会必要劳动时间决定。';
      // 「价值」中间的「价」在下标 4
      final ({int start, int end}) r = wordAt(text: text, charIndex: 4);
      expect(text.substring(r.start, r.end), '商品的价值由社会必要劳动时间决定');
    });

    test('落在标点上就取该标点', () {
      const String text = '商品，价值';
      final ({int start, int end}) r = wordAt(text: text, charIndex: 2);
      expect(text.substring(r.start, r.end), '，');
    });

    test('英文与空格分隔', () {
      const String text = 'value is labor';
      final ({int start, int end}) r = wordAt(text: text, charIndex: 10);
      expect(text.substring(r.start, r.end), 'labor');
    });

    test('越界下标被夹住不崩', () {
      const String text = '剩余价值';
      expect(wordAt(text: text, charIndex: 99).end, lessThanOrEqualTo(4));
      expect(wordAt(text: text, charIndex: -3).start, greaterThanOrEqualTo(0));
    });

    test('空文本返回空区间', () {
      final ({int start, int end}) r = wordAt(text: '', charIndex: 0);
      expect(r.start, 0);
      expect(r.end, 0);
    });
  });
}
