"""最小 OPDS 服务（本地验收用，不属于应用代码）

模拟 BookOrbit 的私有 OPDS 目录：
  GET /opds            根目录：一个子目录 + 一本书
  GET /opds/nav        子目录：两本书（一本 epub、一本不支持的 cbz）
  GET /get/<name>      下载字节

启动：python opds_fixture.py
"""
import base64
import io as _io
import zipfile
from http.server import BaseHTTPRequestHandler, HTTPServer

NS = 'xmlns="http://www.w3.org/2005/Atom" xmlns:opds="http://opds-spec.org/2010/catalog"'
AUTH = "Basic " + base64.b64encode(b"bookorbit:pass123").decode()


def feed(title, entries, links=""):
    return f'''<?xml version="1.0" encoding="UTF-8"?>
<feed {NS}>
  <title>{title}</title>
  <id>urn:fixture:{title}</id>
  {links}
  {entries}
</feed>'''.encode("utf-8")


NAV_ENTRY = '''
<entry>
  <title>科幻</title>
  <id>urn:cat:scifi</id>
  <link rel="subsection" href="/opds/nav" type="application/atom+xml"/>
</entry>
'''

BOOK_ENTRY = '''
<entry>
  <title>桃花源测试书</title>
  <id>urn:book:1</id>
  <author><name>测试作者</name></author>
  <content type="text">这是一本用于验收 OPDS 下载的测试书。</content>
  <link rel="http://opds-spec.org/acquisition/open-access"
        href="/get/test.epub" type="application/epub+zip" length="9"/>
</entry>
'''

NAV_BOOK2 = '''
<entry>
  <title>不支持的漫画</title>
  <id>urn:book:2</id>
  <link rel="http://opds-spec.org/acquisition" href="/get/c.cbz"
        type="application/vnd.comicbook+zip"/>
</entry>
'''


def build_epub() -> bytes:
    """一个能真正被解析的最小 EPUB（1 章，几百字）"""
    buf = _io.BytesIO()
    with zipfile.ZipFile(buf, "w", zipfile.ZIP_DEFLATED) as z:
        # mimetype 必须是第一个且不压缩
        z.writestr(
            zipfile.ZipInfo("mimetype"),
            "application/epub+zip",
            compress_type=zipfile.ZIP_STORED,
        )
        z.writestr(
            "META-INF/container.xml",
            """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>""",
        )
        z.writestr(
            "OEBPS/content.opf",
            """<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="bookid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>桃花源测试书</dc:title>
    <dc:creator>测试作者</dc:creator>
    <dc:language>zh-CN</dc:language>
    <dc:identifier id="bookid">urn:uuid:test-book-1</dc:identifier>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="c1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="c1"/>
  </spine>
</package>""",
        )
        z.writestr(
            "OEBPS/toc.ncx",
            """<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <head><meta name="dtb:uid" content="urn:uuid:test-book-1"/></head>
  <docTitle><text>桃花源测试书</text></docTitle>
  <navMap>
    <navPoint id="n1" playOrder="1">
      <navLabel><text>第一章</text></navLabel>
      <content src="chapter1.xhtml"/>
    </navPoint>
  </navMap>
</ncx>""",
        )
        z.writestr(
            "OEBPS/chapter1.xhtml",
            """<?xml version="1.0" encoding="utf-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>第一章</title></head>
<body>
<h1>第一章</h1>
<p>这是用于验收预览功能的第一段文字。预览的书不会进入文档库。</p>
<p>第二段：退出预览后，临时文件会被删除，书库里也不会多出任何条目。</p>
<p>第三段：如果你想把这本书留下来，请回到列表勾选它并点「下载」。</p>
</body></html>""",
        )
    return buf.getvalue()


EPUB_BYTES = build_epub()


class Handler(BaseHTTPRequestHandler):
    def _auth_ok(self) -> bool:
        return self.headers.get("Authorization") == AUTH

    def do_GET(self):  # noqa: N802
        if self.path.startswith("/opds"):
            if not self._auth_ok():
                self.send_response(401)
                self.send_header("WWW-Authenticate", 'Basic realm="bookorbit"')
                self.end_headers()
                return
            if self.path.startswith("/opds/nav"):
                body = feed("科幻", BOOK_ENTRY + NAV_BOOK2)
            else:
                body = feed("我的书库", NAV_ENTRY + BOOK_ENTRY)
            self.send_response(200)
            self.send_header("Content-Type", "application/atom+xml; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return

        if self.path.startswith("/get/test.epub"):
            data = EPUB_BYTES
            self.send_response(200)
            self.send_header("Content-Type", "application/epub+zip")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)
            return

        self.send_response(404)
        self.end_headers()

    def log_message(self, fmt, *args):
        print("[opds]", fmt % args)


if __name__ == "__main__":
    host, port = "0.0.0.0", 8765
    print(f"OPDS fixture: http://192.168.10.18:{port}/opds  账号 bookorbit / pass123")
    HTTPServer((host, port), Handler).serve_forever()
