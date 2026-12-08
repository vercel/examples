# Stdlib-only mock S3 HTTP server for local Floe smoke tests.
# Supports PUT (with If-None-Match / If-Match ETag CAS), GET (full and Range),
# HEAD, DELETE, and ListObjectsV2 XML listing. No real cloud accounts or keys are used.
import hashlib
import re
import sys
import threading
import urllib.parse
from datetime import datetime, timezone
from email.utils import formatdate
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from xml.etree import ElementTree as ET
from xml.sax.saxutils import escape

STORE = {}
LOCK = threading.Lock()


def parse_bucket_key(raw_path):
    path = urllib.parse.unquote(raw_path.lstrip("/"))
    if "/" not in path:
        return path, ""
    bucket, key = path.split("/", 1)
    return bucket, key


def strip_etag(value):
    return value.strip().strip('"')


class MockS3Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _log_op(self, method, target, status):
        auth = self.headers.get("Authorization", "")
        cred = ""
        m = re.search(r"Credential=([^/,]+)", auth)
        if m:
            cred = f" access_key={m.group(1)}"
        print(f"MOCK_S3 {method} {target} -> {status}{cred}", flush=True)

    def _send(self, code, body=b"", content_type="application/xml", extra_headers=None):
        data = body.encode("utf-8") if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "close")
        for k, v in (extra_headers or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if data and self.command != "HEAD":
            self.wfile.write(data)

    def _send_error(self, code, err_code, message):
        xml = (
            '<?xml version="1.0" encoding="UTF-8"?>'
            f"<Error><Code>{escape(err_code)}</Code><Message>{escape(message)}</Message></Error>"
        )
        self._send(code, xml, "application/xml")

    def _read_body(self):
        if self.headers.get("Transfer-Encoding", "").lower() == "chunked":
            chunks = []
            while True:
                line = self.rfile.readline().strip()
                if not line:
                    continue
                size = int(line.split(b";", 1)[0], 16)
                if size == 0:
                    self.rfile.readline()
                    break
                chunks.append(self.rfile.read(size))
                self.rfile.readline()
            return b"".join(chunks)
        length = int(self.headers.get("Content-Length", "0") or "0")
        return self.rfile.read(length) if length > 0 else b""

    def do_PUT(self):
        parsed = urllib.parse.urlsplit(self.path)
        bucket, key = parse_bucket_key(parsed.path)
        body = self._read_body()
        if not bucket or not key:
            self._log_op("PUT", parsed.path, 400)
            self._send_error(400, "InvalidRequest", "bucket and key are required")
            return

        if_none_match = self.headers.get("If-None-Match")
        if_match = self.headers.get("If-Match")

        with LOCK:
            existing = STORE.get((bucket, key))
            if if_none_match == "*" and existing is not None:
                self._log_op("PUT", f"/{bucket}/{key}", 412)
                self._send_error(412, "PreconditionFailed", "object already exists")
                return
            if if_match is not None:
                if existing is None or strip_etag(existing["etag"]) != strip_etag(if_match):
                    self._log_op("PUT", f"/{bucket}/{key}", 412)
                    self._send_error(412, "PreconditionFailed", "etag mismatch")
                    return

            etag = f'"{hashlib.md5(body).hexdigest()}"'
            now = datetime.now(timezone.utc)
            STORE[(bucket, key)] = {
                "data": body,
                "etag": etag,
                "last_modified_http": formatdate(now.timestamp(), usegmt=True),
                "last_modified_iso": now.strftime("%Y-%m-%dT%H:%M:%S.000Z"),
            }

        self._log_op("PUT", f"/{bucket}/{key}", 200)
        self._send(200, b"", "application/octet-stream", {"ETag": etag})

    def do_GET(self):
        parsed = urllib.parse.urlsplit(self.path)
        qs = urllib.parse.parse_qs(parsed.query)
        bucket, key = parse_bucket_key(parsed.path)

        if "list-type" in qs or key == "":
            prefix = qs.get("prefix", [""])[0]
            with LOCK:
                matches = sorted(
                    (k, v)
                    for (b, k), v in STORE.items()
                    if b == bucket and k.startswith(prefix)
                )
            contents = []
            for k, v in matches:
                contents.append(
                    "<Contents>"
                    f"<Key>{escape(k)}</Key>"
                    f"<LastModified>{escape(v['last_modified_iso'])}</LastModified>"
                    f"<ETag>{escape(v['etag'])}</ETag>"
                    f"<Size>{len(v['data'])}</Size>"
                    "<StorageClass>STANDARD</StorageClass>"
                    "</Contents>"
                )
            xml = (
                '<?xml version="1.0" encoding="UTF-8"?>'
                '<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
                f"<Name>{escape(bucket)}</Name>"
                f"<Prefix>{escape(prefix)}</Prefix>"
                f"<KeyCount>{len(matches)}</KeyCount>"
                "<MaxKeys>1000</MaxKeys>"
                "<IsTruncated>false</IsTruncated>"
                + "".join(contents)
                + "</ListBucketResult>"
            )
            self._log_op("LIST", f"/{bucket}?prefix={prefix}", 200)
            self._send(200, xml, "application/xml")
            return

        with LOCK:
            item = STORE.get((bucket, key))
        if item is None:
            self._log_op("GET", f"/{bucket}/{key}", 404)
            self._send_error(404, "NoSuchKey", "key not found")
            return

        data = item["data"]
        range_hdr = self.headers.get("Range")
        if range_hdr and range_hdr.startswith("bytes="):
            spec = range_hdr[len("bytes="):].split(",", 1)[0].strip()
            start_s, end_s = spec.split("-", 1)
            total = len(data)
            start = int(start_s) if start_s else 0
            end = int(end_s) if end_s else total - 1
            end = min(end, total - 1)
            if start > end or start >= total:
                self._log_op("GET", f"/{bucket}/{key}", 416)
                self._send(416, b"", "application/octet-stream", {"Content-Range": f"bytes */{total}"})
                return
            sliced = data[start : end + 1]
            self._log_op("GET_RANGE", f"/{bucket}/{key}[{start}-{end}]", 206)
            self._send(
                206,
                sliced,
                "application/octet-stream",
                {
                    "ETag": item["etag"],
                    "Last-Modified": item["last_modified_http"],
                    "Accept-Ranges": "bytes",
                    "Content-Range": f"bytes {start}-{end}/{total}",
                },
            )
            return

        self._log_op("GET", f"/{bucket}/{key}", 200)
        self._send(
            200,
            data,
            "application/octet-stream",
            {
                "ETag": item["etag"],
                "Last-Modified": item["last_modified_http"],
                "Accept-Ranges": "bytes",
            },
        )

    def do_HEAD(self):
        parsed = urllib.parse.urlsplit(self.path)
        bucket, key = parse_bucket_key(parsed.path)
        with LOCK:
            item = STORE.get((bucket, key))
        if item is None:
            self._log_op("HEAD", f"/{bucket}/{key}", 404)
            self._send(404, b"", "application/xml")
            return
        self._log_op("HEAD", f"/{bucket}/{key}", 200)
        self.send_response(200)
        self.send_header("Content-Type", "application/octet-stream")
        self.send_header("Content-Length", str(len(item["data"])))
        self.send_header("ETag", item["etag"])
        self.send_header("Last-Modified", item["last_modified_http"])
        self.send_header("Connection", "close")
        self.end_headers()

    def do_DELETE(self):
        parsed = urllib.parse.urlsplit(self.path)
        bucket, key = parse_bucket_key(parsed.path)
        with LOCK:
            STORE.pop((bucket, key), None)
        self._log_op("DELETE", f"/{bucket}/{key}", 204)
        self._send(204, b"", "application/octet-stream")

    def do_POST(self):
        parsed = urllib.parse.urlsplit(self.path)
        qs = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
        bucket, _ = parse_bucket_key(parsed.path)
        body = self._read_body()
        if "delete" in qs:
            deleted = []
            try:
                root = ET.fromstring(body)
                for elem in root.iter():
                    if elem.tag.endswith("Key") and elem.text:
                        with LOCK:
                            STORE.pop((bucket, elem.text), None)
                        deleted.append(elem.text)
            except ET.ParseError:
                self._log_op("POST", parsed.path, 400)
                self._send_error(400, "MalformedXML", "invalid delete XML")
                return
            items = "".join(f"<Deleted><Key>{escape(k)}</Key></Deleted>" for k in deleted)
            xml = (
                '<?xml version="1.0" encoding="UTF-8"?>'
                '<DeleteResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
                + items
                + "</DeleteResult>"
            )
            self._log_op("POST_DELETE", f"/{bucket}?delete ({len(deleted)} keys)", 200)
            self._send(200, xml, "application/xml")
            return
        self._log_op("POST", parsed.path, 404)
        self._send_error(404, "NotImplemented", "unsupported POST operation")


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9000
    ThreadingHTTPServer(("0.0.0.0", port), MockS3Handler).serve_forever()
