import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:xml/xml.dart';

/// OPDS 目录里的一个条目（v1.23.1）
///
/// OPDS 用 Atom 表达：`<entry>` 里既有"目录"（rel=subsection），
/// 也有"可下载的书"（rel=acquisition / 带 type 的 link）。
/// 这里把两者统一成一个类型，靠 [isNavigation] 区分。
class OpdsEntry {
  const OpdsEntry({
    required this.title,
    this.author = '',
    this.summary = '',
    this.navUrl,
    this.downloadUrl,
    this.format = '',
    this.size = 0,
    this.coverUrl,
    this.thumbnailUrl,
  });

  final String title;
  final String author;
  final String summary;

  /// 点进去看的目录地址（绝对 URL）
  final String? navUrl;

  /// 可下载地址（绝对 URL）
  final String? downloadUrl;

  /// `EPUB` / `PDF` / `TXT` …（由 MIME 推出来，给界面显示）
  final String format;

  /// 字节数（对端没给就是 0）
  final int size;

  /// 封面大图（`rel=.../image`）
  final String? coverUrl;

  /// 封面缩略图（`rel=.../image/thumbnail`）—— 列表里用它，省流量
  final String? thumbnailUrl;

  /// 列表/详情都可以用这个，优先缩略图
  String? get bestCover => thumbnailUrl ?? coverUrl;

  bool get isNavigation => navUrl != null && downloadUrl == null;

  bool get downloadable => downloadUrl != null;

  /// 本应用能读吗（epub/pdf/txt）
  bool get supported => const <String>{'EPUB', 'PDF', 'TXT'}.contains(format);

  String get subtitle {
    final List<String> parts = <String>[
      if (format.isNotEmpty) format,
      if (author.isNotEmpty) author,
      if (size > 0)
        size >= 1024 * 1024
            ? '${(size / (1024 * 1024)).toStringAsFixed(1)} MB'
            : '${(size / 1024).toStringAsFixed(0)} KB',
    ];
    return parts.join(' · ');
  }
}

/// 一页 OPDS 目录
class OpdsFeed {
  const OpdsFeed({
    required this.title,
    required this.entries,
    this.nextUrl,
    this.selfUrl,
  });

  final String title;
  final List<OpdsEntry> entries;

  /// `rel="next"`（分页）
  final String? nextUrl;

  final String? selfUrl;
}

/// OPDS 客户端（v1.23.1）
///
/// 目标是能连上 **BookOrbit** 这类自托管书库（它把书库暴露成私有 OPDS 目录），
/// 也顺带支持任何标准 OPDS 1.x 服务。
///
/// 实现要点：
/// - 用 `xml`（项目已有依赖）而不是正则：OPDS 的命名空间前缀千奇百怪，
///   按 **localName** 匹配才稳；
/// - 相对链接用 `Uri.resolve` 解析（服务端经常给 `/opds/xxx` 这种）；
/// - Basic 认证；https 自签证书**只对目标 host** 放行，不做全局跳过校验。
class OpdsClient {
  OpdsClient({
    required this.baseUrl,
    this.username = '',
    this.password = '',
    this.trustSelfSigned = false,
    this.timeout = const Duration(seconds: 20),
  });

  /// 根目录地址（BookOrbit 里 Settings → OPDS 给的那个 endpoint）
  final String baseUrl;
  final String username;
  final String password;

  /// 自签 https 时打开（只放行 [baseUrl] 的 host）
  final bool trustSelfSigned;

  final Duration timeout;

  /// 给 `Image.network` 之类的取图用的请求头
  ///
  /// 封面链接和 feed 一样要认证，而 `Image.network` 只能靠 headers 传，
  /// 所以这里把拼好的头暴露出去（空用户名时返回空表）。
  Map<String, String> get authHeaders => _authHeader.isEmpty
      ? const <String, String>{}
      : <String, String>{'Authorization': _authHeader};

  String get _authHeader {
    if (username.isEmpty) return '';
    final String raw = '$username:$password';
    return 'Basic ${base64Encode(utf8.encode(raw))}';
  }

  HttpClient _client() {
    final HttpClient client = HttpClient()..connectionTimeout = timeout;
    if (trustSelfSigned) {
      final String host = Uri.tryParse(baseUrl)?.host ?? '';
      client.badCertificateCallback =
          (X509Certificate cert, String certHost, int port) =>
              certHost == host;
    }
    return client;
  }

  /// 拉一页目录；[url] 为空则用 [baseUrl]
  Future<OpdsFeed> browse({String? url}) async {
    final Uri target = Uri.parse(url ?? baseUrl);
    final HttpClient client = _client();
    try {
      final HttpClientRequest req =
          await client.getUrl(target).timeout(timeout);
      req.headers.set(HttpHeaders.acceptHeader,
          'application/atom+xml,application/xml;q=0.9,*/*;q=0.8');
      if (_authHeader.isNotEmpty) req.headers.set(HttpHeaders.authorizationHeader, _authHeader);
      final HttpClientResponse res = await req.close().timeout(timeout);
      if (res.statusCode == HttpStatus.unauthorized) {
        throw OpdsException('账号或密码不对');
      }
      if (res.statusCode == HttpStatus.forbidden) {
        throw OpdsException('这个账号没有权限看这个目录');
      }
      if (res.statusCode != 200) {
        throw OpdsException('拉目录失败（HTTP ${res.statusCode}）');
      }
      final String body =
          await res.transform(utf8.decoder).join().timeout(timeout);
      return parseFeed(body, base: target);
    } on SocketException catch (e) {
      throw OpdsException('连不上：${e.message}');
    } on HandshakeException catch (e) {
      throw OpdsException('TLS 握手失败（自签证书请打开"信任此服务器"）：${e.message}');
    } on TimeoutException {
      throw OpdsException('对方没响应（超时）');
    } on FormatException catch (e) {
      throw OpdsException('返回内容不是有效的目录：${e.message}');
    } finally {
      client.close(force: true);
    }
  }

  /// 搜索（OPDS 常用 `?q=`；由服务端决定支持与否）
  Future<OpdsFeed> search(String keyword) async {
    final Uri base = Uri.parse(baseUrl);
    final Uri url = base.replace(
      queryParameters: <String, String>{
        ...base.queryParameters,
        'q': keyword,
      },
    );
    return browse(url: url.toString());
  }

  /// 下载到 [targetPath]（流式；字节数不符就删）
  Future<int> download({
    required String url,
    required String targetPath,
    void Function(int received, int total)? onProgress,
    bool Function()? isCancelled,
  }) async {
    final HttpClient client = _client();
    IOSink? sink;
    bool completed = false;
    try {
      final HttpClientRequest req =
          await client.getUrl(Uri.parse(url)).timeout(timeout);
      if (_authHeader.isNotEmpty) {
        req.headers.set(HttpHeaders.authorizationHeader, _authHeader);
      }
      final HttpClientResponse res = await req.close().timeout(timeout);
      if (res.statusCode == HttpStatus.unauthorized) {
        throw OpdsException('账号或密码不对');
      }
      if (res.statusCode == HttpStatus.conflict) {
        // BookOrbit 在"这本书的交付变体状态不一致"时回 409。
        // 重试没用（同一链接每次都 409），所以直接把话说明白，别让用户反复点。
        throw OpdsException(
          '这本书在书库里状态异常（HTTP 409），换一本或请在 BookOrbit 里重新扫描该书',
        );
      }
      if (res.statusCode != 200) {
        throw OpdsException('下载失败（HTTP ${res.statusCode}）');
      }
      final int total = res.contentLength;
      final File out = File(targetPath);
      out.parent.createSync(recursive: true);
      sink = out.openWrite();
      int received = 0;
      await for (final List<int> chunk in res) {
        if (isCancelled?.call() == true) throw OpdsException('已取消');
        received += chunk.length;
        sink.add(chunk);
        onProgress?.call(received, total);
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (total > 0 && received != total) {
        throw OpdsException('文件不完整（$received / $total 字节）');
      }
      if (received == 0) throw OpdsException('对方返回了空文件');
      completed = true;
      return received;
    } on SocketException catch (e) {
      throw OpdsException('下载中断：${e.message}');
    } finally {
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      client.close(force: true);
      if (!completed) {
        try {
          final File f = File(targetPath);
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
    }
  }

  /// 解析一页 Atom
  ///
  /// 抽成 static 是为了**能单测**：不需要起服务器就能覆盖各种 OPDS 变体。
  static OpdsFeed parseFeed(String xmlText, {required Uri base}) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(xmlText);
    } on XmlException catch (e) {
      throw OpdsException('返回内容不是有效的目录：${e.message}');
    }

    String resolve(String? href) {
      if (href == null || href.isEmpty) return '';
      final Uri? uri = Uri.tryParse(href);
      if (uri == null) return '';
      return uri.hasScheme ? uri.toString() : base.resolveUri(uri).toString();
    }

    XmlElement? root = doc.rootElement.name.local == 'feed'
        ? doc.rootElement
        : _descendants(doc, 'feed').firstOrNull;
    if (root == null) {
      // 有些服务对单本书直接返回 <entry>
      final XmlElement? single = _descendants(doc, 'entry').firstOrNull;
      if (single == null) throw OpdsException('返回内容里没有 feed/entry');
      return OpdsFeed(
        title: _textOf(single, 'title'),
        entries: <OpdsEntry>[_entryOf(single, resolve)],
      );
    }

    final List<OpdsEntry> entries = <OpdsEntry>[
      for (final XmlElement e in _children(root, 'entry')) _entryOf(e, resolve),
    ];

    String? next;
    String? self;
    for (final XmlElement link in _children(root, 'link')) {
      final String rel = link.getAttribute('rel') ?? '';
      if (rel == 'next') next = resolve(link.getAttribute('href'));
      if (rel == 'self') self = resolve(link.getAttribute('href'));
    }

    return OpdsFeed(
      title: _textOf(root, 'title'),
      entries: entries,
      nextUrl: (next != null && next.isNotEmpty) ? next : null,
      selfUrl: (self != null && self.isNotEmpty) ? self : null,
    );
  }

  static OpdsEntry _entryOf(XmlElement e, String Function(String?) resolve) {
    String nav = '';
    String dl = '';
    String format = '';
    int size = 0;
    String thumb = '';
    String cover = '';

    for (final XmlElement link in _children(e, 'link')) {
      final String rel = link.getAttribute('rel') ?? '';
      final String type = (link.getAttribute('type') ?? '').toLowerCase();
      final String href = link.getAttribute('href') ?? '';
      if (href.isEmpty) continue;

      // 封面：OPDS 标准用 opds-spec 的 image / image/thumbnail
      if (rel.endsWith('/image') || rel.endsWith('/image/thumbnail')) {
        final String resolved = resolve(href);
        if (resolved.isNotEmpty) {
          if (rel.endsWith('/thumbnail')) {
            thumb = resolved;
          } else {
            cover = resolved;
          }
        }
        continue;
      }
      // 目录
      if (rel == 'subsection' || type.contains('kind=navigation')) {
        if (nav.isEmpty) nav = resolve(href);
        continue;
      }
      // 下载（acquisition 的几种 rel 变体都要认）
      final bool acquisition = rel.contains('acquisition');
      final String? guessed = _formatOf(type, href);
      if (acquisition || guessed != null) {
        if (dl.isEmpty) {
          dl = resolve(href);
          format = guessed ?? format;
          final String? len = link.getAttribute('length');
          if (len != null) size = int.tryParse(len) ?? size;
        }
        continue;
      }
      // 有些服务只给 type 不给 rel
      if (type.contains('epub') || type.contains('pdf') || type == 'text/plain') {
        if (dl.isEmpty) {
          dl = resolve(href);
          format = _formatOf(type, href) ?? format;
        }
      }
    }

    return OpdsEntry(
      title: _textOf(e, 'title'),
      author: _authorOf(e),
      summary: _textOf(e, 'content').isNotEmpty
          ? _textOf(e, 'content')
          : _textOf(e, 'summary'),
      navUrl: nav.isEmpty ? null : nav,
      downloadUrl: dl.isEmpty ? null : dl,
      format: format,
      size: size,
      thumbnailUrl: thumb.isEmpty ? null : thumb,
      coverUrl: cover.isEmpty ? null : cover,
    );
  }

  /// 由 MIME / 扩展名推格式；不认识返回 null（→ 不当成可下载项）
  static String? _formatOf(String type, String href) {
    final String lower = href.toLowerCase();
    if (type.contains('epub') || lower.endsWith('.epub')) return 'EPUB';
    if (type.contains('pdf') || lower.endsWith('.pdf')) return 'PDF';
    if (type == 'text/plain' || lower.endsWith('.txt')) return 'TXT';
    return null;
  }

  /// 按 localName 取直接子元素
  ///
  /// ⚠️ 不能用 `element.findElements('entry')`：它匹配的是**带前缀的名字**，
  /// `a:entry` 就匹配不到 —— 而各家 OPDS 服务的前缀五花八门。
  static Iterable<XmlElement> _children(XmlElement parent, String local) =>
      parent.childElements.where((XmlElement e) => e.name.local == local);

  /// 按 localName 取所有后代（用于找根 `<feed>`）
  static Iterable<XmlElement> _descendants(XmlDocument doc, String local) =>
      doc.descendantElements.where((XmlElement e) => e.name.local == local);

  /// 取直接子元素文本（按 localName，忽略命名空间前缀）
  static String _textOf(XmlElement parent, String localName) {
    for (final XmlElement child in parent.childElements) {
      if (child.name.local == localName) {
        final String text = child.innerText.trim();
        if (text.isNotEmpty) return text;
      }
    }
    return '';
  }

  static String _authorOf(XmlElement entry) {
    for (final XmlElement child in entry.childElements) {
      if (child.name.local != 'author') continue;
      final String name = _textOf(child, 'name');
      if (name.isNotEmpty) return name;
      final String text = child.innerText.trim();
      if (text.isNotEmpty) return text;
    }
    return '';
  }
}

/// OPDS 相关的可预期错误
class OpdsException implements Exception {
  OpdsException(this.message);

  final String message;

  @override
  String toString() => message;
}
