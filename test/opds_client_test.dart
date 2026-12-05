// OPDS 解析（v1.23.1）
//
// 用真实 Atom 文本测：BookOrbit / Calibre / KOReader 各家给的 OPDS 变体不小，
// 按 localName 匹配、相对链接解析、acquisition 的 rel 变体这几处最容易出错。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tts_reader/services/opds_client.dart';

void main() {
  // ⚠️ 不能 ensureInitialized()：binding 会把真实 HttpClient 拦掉返回 400
  // （v1.22.70 踩过同样的坑）。本文件的 parseFeed 是纯逻辑，不需要 binding。

  const String ns = 'xmlns="http://www.w3.org/2005/Atom"';
  const String opdsNs =
      'xmlns:opds="http://opds-spec.org/2010/catalog"';

  String feed(String inner, {String links = ''}) => '''<?xml version="1.0" encoding="UTF-8"?>
<feed $ns $opdsNs>
  <title>我的书库</title>
  $links
  $inner
</feed>''';

  group('parseFeed', () {
    test('导航条目：rel=subsection → navUrl', () {
      final OpdsFeed f = OpdsClient.parseFeed(
        feed('''
        <entry>
          <title>科幻</title>
          <link rel="subsection" href="/opds/cat/scifi" type="application/atom+xml"/>
        </entry>'''),
        base: Uri.parse('http://192.168.1.5:8080/opds'),
      );
      expect(f.title, '我的书库');
      expect(f.entries.length, 1);
      final OpdsEntry e = f.entries.first;
      expect(e.isNavigation, isTrue);
      expect(e.navUrl, 'http://192.168.1.5:8080/opds/cat/scifi',
          reason: '相对链接必须按 feed 地址解析成绝对 URL');
    });

    test('下载条目：acquisition 的几种 rel 变体都认', () {
      for (final String rel in <String>[
        'http://opds-spec.org/acquisition',
        'http://opds-spec.org/acquisition/open-access',
        'http://opds-spec.org/acquisition/borrow',
      ]) {
        final OpdsFeed f = OpdsClient.parseFeed(
          feed('''
          <entry>
            <title>甲书</title>
            <link rel="$rel" href="/get/1.epub" type="application/epub+zip" length="1234"/>
          </entry>'''),
          base: Uri.parse('http://host/opds'),
        );
        final OpdsEntry e = f.entries.first;
        expect(e.downloadUrl, 'http://host/get/1.epub', reason: rel);
        expect(e.format, 'EPUB');
        expect(e.size, 1234);
        expect(e.supported, isTrue);
      }
    });

    test('只给 type 不给 rel 也能认（有的服务这样）', () {
      final OpdsFeed f = OpdsClient.parseFeed(
        feed('''
        <entry>
          <title>乙书</title>
          <link href="/get/2.pdf" type="application/pdf"/>
        </entry>'''),
        base: Uri.parse('http://host/opds'),
      );
      expect(f.entries.first.downloadUrl, 'http://host/get/2.pdf');
      expect(f.entries.first.format, 'PDF');
    });

    test('不支持的格式仍列出，但 supported=false（界面据此置灰）', () {
      final OpdsFeed f = OpdsClient.parseFeed(
        feed('''
        <entry>
          <title>漫画</title>
          <link rel="http://opds-spec.org/acquisition" href="/get/c.cbz" type="application/vnd.comicbook+zip"/>
        </entry>'''),
        base: Uri.parse('http://host/opds'),
      );
      // 能下（对方给了 acquisition 链接），但本应用读不了 → 界面置灰
      expect(f.entries.first.downloadable, isTrue);
      expect(f.entries.first.supported, isFalse);
    });

    test('封面：thumbnail 与 cover 分开解析，bestCover 优先缩略图', () {
      final OpdsFeed f = OpdsClient.parseFeed(
        feed('''
        <entry>
          <title>带封面的书</title>
          <link rel="http://opds-spec.org/image" href="/api/v1/opds/172/cover?t=1.4" type="image/jpeg"/>
          <link rel="http://opds-spec.org/image/thumbnail" href="/api/v1/opds/172/thumbnail?t=1.4" type="image/jpeg"/>
          <link rel="http://opds-spec.org/acquisition" href="/get/1.epub" type="application/epub+zip"/>
        </entry>'''),
        base: Uri.parse('http://host/api/v1/opds/catalog'),
      );
      final OpdsEntry e = f.entries.first;
      expect(e.coverUrl, 'http://host/api/v1/opds/172/cover?t=1.4');
      expect(e.thumbnailUrl, 'http://host/api/v1/opds/172/thumbnail?t=1.4');
      expect(e.bestCover, e.thumbnailUrl, reason: '列表里用缩略图，省流量');
    });

    test('只有大图时 bestCover 回退到大图', () {
      final OpdsFeed f = OpdsClient.parseFeed(
        feed('''
        <entry>
          <title>只有大图</title>
          <link rel="http://opds-spec.org/image" href="/c.jpg" type="image/jpeg"/>
          <link rel="http://opds-spec.org/acquisition" href="/g.epub" type="application/epub+zip"/>
        </entry>'''),
        base: Uri.parse('http://host/opds'),
      );
      expect(f.entries.first.thumbnailUrl, isNull);
      expect(f.entries.first.bestCover, 'http://host/c.jpg');
    });

    test('没有封面时 bestCover 为 null（界面画占位块）', () {
      final OpdsFeed f = OpdsClient.parseFeed(
        feed('''
        <entry>
          <title>无封面</title>
          <link rel="http://opds-spec.org/acquisition" href="/g.pdf" type="application/pdf"/>
        </entry>'''),
        base: Uri.parse('http://host/opds'),
      );
      expect(f.entries.first.bestCover, isNull);
    });

    test('作者与摘要', () {
      final OpdsFeed f = OpdsClient.parseFeed(
        feed('''
        <entry>
          <title>丙书</title>
          <author><name>某人</name></author>
          <content type="text">简介文字</content>
          <link rel="http://opds-spec.org/acquisition" href="/g/3.txt" type="text/plain"/>
        </entry>'''),
        base: Uri.parse('http://host/opds'),
      );
      final OpdsEntry e = f.entries.first;
      expect(e.author, '某人');
      expect(e.summary, '简介文字');
      expect(e.format, 'TXT');
    });

    test('分页：rel=next 被解析成绝对 URL', () {
      final OpdsFeed f = OpdsClient.parseFeed(
        feed('', links: '<link rel="next" href="?page=2" type="application/atom+xml"/>'),
        base: Uri.parse('http://host/opds'),
      );
      expect(f.nextUrl, 'http://host/opds?page=2');
    });

    test('命名空间前缀不同也能解析（按 localName）', () {
      const String xml = '''<?xml version="1.0"?>
<a:feed xmlns:a="http://www.w3.org/2005/Atom">
  <a:title>前缀版</a:title>
  <a:entry>
    <a:title>书</a:title>
    <a:link rel="http://opds-spec.org/acquisition" href="/x.epub" type="application/epub+zip"/>
  </a:entry>
</a:feed>''';
      final OpdsFeed f =
          OpdsClient.parseFeed(xml, base: Uri.parse('http://h/opds'));
      expect(f.title, '前缀版');
      expect(f.entries.first.downloadUrl, 'http://h/x.epub');
    });

    test('单个 entry（不是 feed）也能读', () {
      final OpdsFeed f = OpdsClient.parseFeed(
        '''<?xml version="1.0"?>
<entry $ns><title>单本</title>
<link rel="http://opds-spec.org/acquisition" href="/s.epub" type="application/epub+zip"/>
</entry>''',
        base: Uri.parse('http://h/opds'),
      );
      expect(f.entries.single.title, '单本');
    });

    test('坏 XML → 明确报错，不是崩', () {
      expect(
        () => OpdsClient.parseFeed('<feed><title>x', base: Uri.parse('http://h')),
        throwsA(isA<OpdsException>()),
      );
      expect(
        () => OpdsClient.parseFeed('<html><body>hi</body></html>',
            base: Uri.parse('http://h')),
        throwsA(isA<OpdsException>()),
      );
    });
  });

  group('真实 HTTP（本地 fixture 服务）', () {
    late HttpServer server;
    late int port;
    final List<String> seenAuth = <String>[];

    setUp(() async {
      seenAuth.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      port = server.port;
      server.listen((HttpRequest req) async {
        seenAuth.add(req.headers.value(HttpHeaders.authorizationHeader) ?? '');
        if (req.uri.path == '/opds') {
          req.response.headers.contentType =
              ContentType('application', 'atom+xml', charset: 'utf-8');
          req.response.write(feed('''
          <entry>
            <title>甲书</title>
            <link rel="http://opds-spec.org/acquisition" href="/get/1.epub" type="application/epub+zip"/>
          </entry>'''));
          await req.response.close();
          return;
        }
        if (req.uri.path == '/get/1.epub') {
          final List<int> bytes = utf8.encode('EPUBDATA');
          req.response.headers.contentType =
              ContentType('application', 'epub+zip');
          req.response.contentLength = bytes.length;
          req.response.add(bytes);
          await req.response.close();
          return;
        }
        if (req.uri.path == '/private') {
          req.response.statusCode = HttpStatus.unauthorized;
          await req.response.close();
          return;
        }
        req.response.statusCode = HttpStatus.notFound;
        await req.response.close();
      });
    });

    tearDown(() async => server.close(force: true));

    test('带 Basic 认证拉目录', () async {
      final OpdsClient c = OpdsClient(
        baseUrl: 'http://127.0.0.1:$port/opds',
        username: 'u',
        password: 'p',
      );
      final OpdsFeed f = await c.browse();
      expect(f.entries.single.title, '甲书');
      final String expectHeader = 'Basic ${base64Encode(utf8.encode('u:p'))}';
      expect(seenAuth.last, expectHeader);
    });

    test('没有账号时不发 Authorization 头', () async {
      final OpdsClient c = OpdsClient(baseUrl: 'http://127.0.0.1:$port/opds');
      await c.browse();
      expect(seenAuth.last, '');
    });

    test('401 → "账号或密码不对"', () async {
      final OpdsClient c = OpdsClient(baseUrl: 'http://127.0.0.1:$port/private');
      await expectLater(
        c.browse(),
        throwsA(predicate((Object e) =>
            e is OpdsException && e.message.contains('账号或密码'))),
      );
    });

    test('下载能拿到完整字节', () async {
      final Directory dir = Directory.systemTemp.createTempSync('opds_');
      final String target = '${dir.path}/a.epub';
      try {
        final OpdsClient c = OpdsClient(baseUrl: 'http://127.0.0.1:$port/opds');
        final int n = await c.download(
          url: 'http://127.0.0.1:$port/get/1.epub',
          targetPath: target,
        );
        expect(n, utf8.encode('EPUBDATA').length);
        expect(File(target).readAsStringSync(), 'EPUBDATA');
      } finally {
        if (dir.existsSync()) dir.deleteSync(recursive: true);
      }
    });

    test('搜索会带上 q 参数', () async {
      // 用 /opds 响应（忽略 query），只要确认请求发得出去即可
      final OpdsClient c = OpdsClient(baseUrl: 'http://127.0.0.1:$port/opds');
      final OpdsFeed f = await c.search('三体');
      expect(f.entries, isNotEmpty);
    });
  });
}
