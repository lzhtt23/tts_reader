// 预览文档（BookOrbit 试读）不落库（v1.24.0）
//
// 试读的书**不在文档库里**：临时下载、读完即删。但阅读页会照常触发
// 进度写回 / 文本模式 / PDF 位置 / 裁剪 / 书签这些持久化动作。
//
// 这组用例守的是**数据层入口的拦截**：只要有一处漏了，库里就会多出一条
// 「预览-xxx」，下次打开还找不到文件（临时文件早被删了）。
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:tts_reader/models/bookmark.dart';
import 'package:tts_reader/models/document.dart';
import 'package:tts_reader/services/storage_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const String previewId = 'preview:123456';

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    StorageService.instance.resetForTest();
    await StorageService.instance.init();
  });

  Document doc(String id, {String title = '书'}) => Document(
        id: id,
        title: title,
        path: '/tmp/$id.epub',
        type: DocumentType.epub,
        importedAt: DateTime(2024),
      );

  group('id 判定', () {
    test('只有 preview: 前缀算预览', () {
      expect(StorageService.isPreviewId('preview:1'), isTrue);
      expect(StorageService.isPreviewId('1795274305240207_0'), isFalse);
      expect(StorageService.isPreviewId(''), isFalse);
      expect(StorageService.isPreviewId('PREVIEW:1'), isFalse,
          reason: '大小写敏感，别让普通 id 误中');
    });
  });

  group('upsertDocument', () {
    test('预览文档不会进库', () async {
      await StorageService.instance.upsertDocument(doc(previewId));
      final List<Document> all = await StorageService.instance.loadDocuments();
      expect(all, isEmpty, reason: '试读的书一旦进库，下次打开就是死链接');
    });

    test('预览文档也不会覆盖同名同路径的正式书', () async {
      await StorageService.instance.upsertDocument(doc('real-1', title: '真书'));
      // 同路径、不同（预览）id：正常逻辑里"同 path"会被当成同一本覆盖
      await StorageService.instance.upsertDocument(
        doc(previewId, title: '预览'),
      );
      final List<Document> all = await StorageService.instance.loadDocuments();
      expect(all.length, 1);
      expect(all.first.id, 'real-1');
      expect(all.first.title, '真书', reason: '预览不能把真书改名');
    });

    test('正式文档照常入库（拦截不能误伤）', () async {
      await StorageService.instance.upsertDocument(doc('real-2'));
      expect((await StorageService.instance.loadDocuments()).length, 1);
    });
  });

  group('其它写入口', () {
    test('setTextMode 不落盘', () async {
      await StorageService.instance.setTextMode(previewId, true);
      expect(StorageService.instance.isTextMode(previewId), isFalse);
    });

    test('setPdfReadingSpot 不落盘', () async {
      await StorageService.instance.setPdfReadingSpot(
        previewId,
        pageIndex: 5,
        sentenceIndex: 2,
        pageCount: 100,
      );
      expect(StorageService.instance.pdfReadingSpot(previewId), isNull);
    });

    test('setPdfCrop 不落盘', () async {
      await StorageService.instance.setPdfCrop(
        previewId,
        left: 0.1,
        top: 0.1,
        right: 0.1,
        bottom: 0.1,
      );
      expect(StorageService.instance.pdfCrop(previewId), isNull);
    });

    test('addDocBookmark 不落盘', () async {
      await StorageService.instance.addDocBookmark(
        Bookmark(
          id: 'bm-1',
          documentId: previewId,
          documentTitle: '预览',
          chapter: 0,
          paragraph: 0,
          sentence: 0,
          preview: '',
          createdAt: DateTime(2024),
        ),
      );
      expect(await StorageService.instance.loadDocBookmarks(), isEmpty);
    });

    test('removeDocBookmarksOf 不落盘（也不会误删别的书的书签）', () async {
      await StorageService.instance.addDocBookmark(
        Bookmark(
          id: 'bm-real',
          documentId: 'real-3',
          documentTitle: '真书',
          chapter: 0,
          paragraph: 0,
          sentence: 0,
          preview: '',
          createdAt: DateTime(2024),
        ),
      );
      await StorageService.instance.removeDocBookmarksOf(previewId);
      final List<Bookmark> left =
          await StorageService.instance.loadDocBookmarks();
      expect(left.length, 1);
      expect(left.first.documentId, 'real-3');
    });
  });
}
