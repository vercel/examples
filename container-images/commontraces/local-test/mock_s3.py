# Minimal stdlib-only S3-compatible mock for local smoke testing (no real AWS/R2 keys required).
import datetime
import sys
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from xml.sax.saxutils import escape

STORE: dict[str, tuple[bytes, dict[str, str], datetime.datetime]] = {}
LOCK = threading.Lock()


class S3MockHandler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def _key(self) -> tuple[str, str, dict[str, list[str]]]:
        parsed = urllib.parse.urlsplit(self.path)
        parts = parsed.path.lstrip("/").split("/", 1)
        bucket = parts[0] if parts else ""
        key = urllib.parse.unquote(parts[1]) if len(parts) > 1 else ""
        qs = urllib.parse.parse_qs(parsed.query)
        return bucket, key, qs

    def _send(self, code: int, body: bytes = b"", headers: dict[str, str] | None = None):
        hdrs = dict(headers or {})
        self.send_response(code)
        for k, v in hdrs.items():
            self.send_header(k, v)
        if not any(k.lower() == "content-length" for k in hdrs):
            self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if self.command != "HEAD" and body:
            self.wfile.write(body)

    def do_PUT(self):
        bucket, key, _ = self._key()
        copy_src = self.headers.get("x-amz-copy-source")
        if copy_src:
            src_path = urllib.parse.unquote(copy_src).lstrip("/")
            with LOCK:
                item = STORE.get(src_path)
                if not item:
                    self._send(404, b"<Error><Code>NoSuchKey</Code></Error>", {"Content-Type": "application/xml"})
                    return
                STORE[f"{bucket}/{key}"] = (item[0], dict(item[1]), datetime.datetime.now(datetime.timezone.utc))
            print(f"MOCK_S3 COPY {src_path} -> {bucket}/{key}", flush=True)
            body = b"<CopyObjectResult><ETag>\"mock\"</ETag></CopyObjectResult>"
            self._send(200, body, {"Content-Type": "application/xml", "ETag": '"mock"'})
            return

        length = int(self.headers.get("Content-Length", "0"))
        data = self.rfile.read(length)
        meta = {}
        for h in ("Content-Type", "Content-Encoding"):
            if self.headers.get(h):
                meta[h] = self.headers[h]
        with LOCK:
            STORE[f"{bucket}/{key}"] = (data, meta, datetime.datetime.now(datetime.timezone.utc))
        print(f"MOCK_S3 PUT {bucket}/{key} ({len(data)} bytes)", flush=True)
        self._send(200, b"", {"ETag": '"mock"'})

    def do_HEAD(self):
        bucket, key, _ = self._key()
        with LOCK:
            item = STORE.get(f"{bucket}/{key}")
        if not item:
            self._send(404)
            return
        data, meta, _ = item
        print(f"MOCK_S3 HEAD {bucket}/{key} ({len(data)} bytes)", flush=True)
        self._send(200, b"", {**meta, "Content-Length": str(len(data)), "ETag": '"mock"'})

    def do_GET(self):
        bucket, key, qs = self._key()
        if not key or "list-type" in qs:
            prefix = qs.get("prefix", [""])[0]
            full_prefix = f"{bucket}/{prefix}"
            items = []
            with LOCK:
                for k, (data, _, ts) in STORE.items():
                    if k.startswith(full_prefix):
                        rel = k[len(bucket) + 1 :]
                        items.append(
                            f"<Contents><Key>{escape(rel)}</Key>"
                            f"<LastModified>{ts.strftime('%Y-%m-%dT%H:%M:%S.000Z')}</LastModified>"
                            f"<Size>{len(data)}</Size></Contents>"
                        )
            xml = (
                f'<?xml version="1.0" encoding="UTF-8"?>'
                f'<ListBucketResult><Name>{escape(bucket)}</Name>'
                f'<IsTruncated>false</IsTruncated>{"".join(items)}</ListBucketResult>'
            ).encode()
            self._send(200, xml, {"Content-Type": "application/xml"})
            return

        with LOCK:
            item = STORE.get(f"{bucket}/{key}")
        if not item:
            self._send(404, b"<Error><Code>NoSuchKey</Code></Error>", {"Content-Type": "application/xml"})
            return
        data, meta, _ = item
        print(f"MOCK_S3 GET {bucket}/{key} ({len(data)} bytes)", flush=True)
        self._send(200, data, meta)

    def do_DELETE(self):
        bucket, key, _ = self._key()
        with LOCK:
            STORE.pop(f"{bucket}/{key}", None)
        print(f"MOCK_S3 DELETE {bucket}/{key}", flush=True)
        self._send(204)


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9999
    ThreadingHTTPServer(("0.0.0.0", port), S3MockHandler).serve_forever()
