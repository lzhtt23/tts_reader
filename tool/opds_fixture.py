"""最小 OPDS 服务（本地验收用，不属于应用代码）

模拟 BookOrbit 的私有 OPDS 目录：
  GET /opds            根目录：一个子目录 + 一本书
  GET /opds/nav        子目录：两本书（一本 epub、一本不支持的 cbz）
  GET /get/<name>      下载字节

启动：python opds_fixture.py
"""
import base64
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
            data = b"EPUBDATA\n"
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
