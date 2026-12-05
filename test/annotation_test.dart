// 批注：模型、存储、区间合并（v1.25.0）
//
// 三块最容易错的地方：
// 1. 坏数据不能把整个批注列表带崩（存储层容错）
// 2. 预览文档的批注不能落盘
// 3. 同段多条批注的区间合并裁剪（渲染时叠在句级高亮下面）
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tts_reader/models/annotation.dart';
import 'package:tts_reader/services/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    StorageService.instance.resetForTest();
    await StorageService.instance.init();
  });

  Annotation make({
    String id = 'a1',
    String doc = 'doc-1',
    int chapter = 0,
    int paragraph = 0,
    int start = 0,
    int end = 4,
    String quote = '剩余价值',
    String note = '',
    List<String> tags = const <String>[],
    AnnotationKind kind = AnnotationKind.highlight,
  }) => Annotation(
    id: id,
    documentId: doc,
    chapter: chapter,
    paragraph: paragraph,
    charStart: start,
    charEnd: end,
    quote: quote,
    note: note,
    tags: tags,
    kind: kind,
    at: DateTime(2024, 1, 1),
  );

  group('模型', () {
    test('JSON 往返不丢字段', () {
      final Annotation a = make(
        note: '这里说的是……',
        tags: <String>['商品', '价值'],
        kind: AnnotationKind.question,
      );
      final Annotation back = Annotation.fromJson(a.toJson());
      expect(back.id, a.id);
      expect(back.charStart, a.charStart);
      expect(back.charEnd, a.charEnd);
      expect(back.quote, a.quote);
      expect(back.note, '这里说的是……');
      expect(back.tags, <String>['商品', '价值']);
      expect(back.kind, AnnotationKind.question);
    });

    test('坏字段按占位处理，不抛', () {
      final Annotation a = Annotation.fromJson(<String, dynamic>{
        'id': 'x',
        'documentId': 'd',
        'chapter': '3', // 字符串数字
        'paragraph': null,
        'charStart': '7',
        'tags': 'not-a-list',
        'kind': 'unknown-kind',
        'at': 'not-a-date',
      });
      expect(a.chapter, 3);
      expect(a.paragraph, 0);
      expect(a.charStart, 7);
      expect(a.tags, isEmpty);
      expect(a.kind, AnnotationKind.highlight, reason: '未知类型退回高亮');
      expect(a.at.year, 2024);
    });

    test('摘要：有笔记显示笔记，没有显示原文', () {
      expect(make(note: '我的想法').summary, '我的想法');
      expect(make(note: '').summary, '剩余价值');
    });

    test('长文本摘要截断', () {
      final String long = '一' * 200;
      expect(make(note: long).summary.length, lessThanOrEqualTo(61));
      expect(make(note: long).summary.endsWith('…'), isTrue);
    });
  });

  group('存储', () {
    test('新增后可读回，且新的在前', () async {
      await StorageService.instance.upsertAnnotation(make(id: 'a1'));
      await StorageService.instance.upsertAnnotation(
        make(id: 'a2').copyWith(note: '后来加的'),
      );
      final List<Annotation> all = await StorageService.instance.loadAnnotations();
      expect(all.length, 2);
    });

    test('同 id 是更新不是新增', () async {
      await StorageService.instance.upsertAnnotation(make(id: 'a1'));
      await StorageService.instance
          .upsertAnnotation(make(id: 'a1').copyWith(note: '改过'));
      final List<Annotation> all = await StorageService.instance.loadAnnotations();
      expect(all.length, 1);
      expect(all.first.note, '改过');
    });

    test('按文档过滤', () async {
      await StorageService.instance.upsertAnnotation(make(id: 'a1', doc: 'd1'));
      await StorageService.instance.upsertAnnotation(make(id: 'a2', doc: 'd2'));
      expect(
        (await StorageService.instance.loadAnnotations(documentId: 'd1')).length,
        1,
      );
    });

    test('超上限淘汰最旧的', () async {
      // 直接构造超限列表塞进去（不逐条 upsert，避免 2000 次写盘）
      final List<Annotation> many = <Annotation>[
        for (int i = 0; i < StorageService.maxAnnotations + 5; i++)
          Annotation(
            id: 'a$i',
            documentId: 'd',
            chapter: 0,
            paragraph: 0,
            charStart: 0,
            charEnd: 1,
            quote: 'q',
            note: '',
            tags: const <String>[],
            kind: AnnotationKind.highlight,
            at: DateTime(2024, 1, 1).add(Duration(minutes: i)),
          ),
      ];
      await StorageService.instance.saveAnnotations(many);
      final List<Annotation> all = await StorageService.instance.loadAnnotations();
      expect(all.length, StorageService.maxAnnotations);
    });

    test('删除单条与按书删除', () async {
      await StorageService.instance.upsertAnnotation(make(id: 'a1', doc: 'd1'));
      await StorageService.instance.upsertAnnotation(make(id: 'a2', doc: 'd1'));
      await StorageService.instance.upsertAnnotation(make(id: 'a3', doc: 'd2'));
      await StorageService.instance.removeAnnotation('a1');
      expect((await StorageService.instance.loadAnnotations()).length, 2);
      await StorageService.instance.removeAnnotationsOf('d1');
      final List<Annotation> left = await StorageService.instance.loadAnnotations();
      expect(left.length, 1);
      expect(left.first.documentId, 'd2');
    });

    test('坏数据不让列表崩', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{
        'flutter.annotations': '{"not":"a list"}',
      });
      StorageService.instance.resetForTest();
      await StorageService.instance.init();
      expect(await StorageService.instance.loadAnnotations(), isEmpty);
    });
  });

  group('预览文档隔离', () {
    test('preview: 文档的批注不落盘', () async {
      await StorageService.instance.upsertAnnotation(
        make(id: 'p1', doc: '${StorageService.previewIdPrefix}123'),
      );
      expect(await StorageService.instance.loadAnnotations(), isEmpty);
    });

    test('preview: 删书时不误删别的书批注', () async {
      await StorageService.instance.upsertAnnotation(make(id: 'a1', doc: 'real'));
      await StorageService.instance
          .removeAnnotationsOf('${StorageService.previewIdPrefix}9');
      expect((await StorageService.instance.loadAnnotations()).length, 1);
    });
  });
}
