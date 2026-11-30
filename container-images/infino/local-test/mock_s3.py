# Minimal stdlib-only in-memory S3 server for local testing of Infino over s3://.
import email.utils
import hashlib
import re
import sys
import threading
import time
import urllib.parse
import xml.sax.saxutils as xmlutils
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.Lock()
OBJECTS = {}  # (bucket, key) -> (bytes, etag, iso_mtime, http_mtime)


def _now():
    ts = time.time()
    iso = time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(ts))
    http = email.utils.formatdate(ts, usegmt=True)
    return iso, http


def _split_path(raw_path):
    path = urllib.parse.unquote(raw_path.split("?", 1)[0]).lstrip("/")
    if not path:
        return "", ""
    parts = path.split("/", 1)
    return parts[0], (parts[1] if len(parts) > 1 else "")


class S3Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _send(self, code, body=b"", ctype="application/xml", headers=None):
        data = body.encode("utf-8") if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        if headers:
            for k, v in headers.items():
                self.send_header(k, v)
        self.end_headers()
        if data and self.command != "HEAD":
            self.wfile.write(data)

    def _not_found(self, key):
        xml = (
            '<?xml version="1.0" encoding="UTF-8"?>'
            f"<Error><Code>NoSuchKey</Code><Message>Not found</Message><Key>{xmlutils.escape(key)}</Key></Error>"
        )
        self._send(404, xml)

    def do_HEAD(self):
        bucket, key = _split_path(self.path)
        if not key:
            return self._send(200, b"", "application/octet-stream")
        with LOCK:
            item = OBJECTS.get((bucket, key))
        if not item:
            return self._send(404, b"", "application/xml")
        data, etag, _iso, http_dt = item
        self._send(
            200,
            b"",
            "application/octet-stream",
            {"Content-Length": str(len(data)), "ETag": etag, "Last-Modified": http_dt, "Accept-Ranges": "bytes"},
        )

    def do_GET(self):
        parsed = urllib.parse.urlsplit(self.path)
        bucket, key = _split_path(parsed.path)
        qs = urllib.parse.parse_qs(parsed.query)

        if not key:
            prefix = qs.get("prefix", [""])[0]
            delimiter = qs.get("delimiter", [""])[0]
            with LOCK:
                keys = sorted(k for (b, k) in OBJECTS if b == bucket and k.startswith(prefix))
                contents = []
                common_prefixes = set()
                for k in keys:
                    if delimiter:
                        rest = k[len(prefix) :]
                        if delimiter in rest:
                            common_prefixes.add(prefix + rest.split(delimiter, 1)[0] + delimiter)
                            continue
                    data, etag, iso_dt, _ = OBJECTS[(bucket, k)]
                    contents.append((k, len(data), etag, iso_dt))
            print(f"S3 LIST s3://{bucket}/{prefix} ({len(contents)} objects)", flush=True)
            items_xml = "".join(
                f"<Contents><Key>{xmlutils.escape(k)}</Key><LastModified>{iso}</LastModified>"
                f"<ETag>{xmlutils.escape(etag)}</ETag><Size>{sz}</Size><StorageClass>STANDARD</StorageClass></Contents>"
                for k, sz, etag, iso in contents
            )
            cp_xml = "".join(
                f"<CommonPrefixes><Prefix>{xmlutils.escape(p)}</Prefix></CommonPrefixes>"
                for p in sorted(common_prefixes)
            )
            xml = (
                '<?xml version="1.0" encoding="UTF-8"?>'
                '<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
                f"<Name>{xmlutils.escape(bucket)}</Name>"
                f"<Prefix>{xmlutils.escape(prefix)}</Prefix>"
                f"<KeyCount>{len(contents) + len(common_prefixes)}</KeyCount>"
                "<MaxKeys>1000</MaxKeys>"
                "<IsTruncated>false</IsTruncated>"
                f"{items_xml}{cp_xml}"
                "</ListBucketResult>"
            )
            return self._send(200, xml)

        with LOCK:
            item = OBJECTS.get((bucket, key))
        if not item:
            return self._not_found(key)
        data, etag, _iso, http_dt = item
        total = len(data)
        rng = self.headers.get("Range")
        if rng and rng.startswith("bytes="):
            spec = rng[6:].split(",", 1)[0].strip()
            start_s, end_s = spec.split("-", 1)
            if start_s == "":
                suffix = int(end_s)
                start = max(0, total - suffix)
                end = total - 1
            else:
                start = int(start_s)
                end = int(end_s) if end_s else total - 1
            end = min(end, total - 1)
            if start > end or start >= total:
                return self._send(416, b"", "application/xml", {"Content-Range": f"bytes */{total}"})
            chunk = data[start : end + 1]
            print(f"S3 GET  s3://{bucket}/{key} bytes={start}-{end}/{total}", flush=True)
            return self._send(
                206,
                chunk,
                "application/octet-stream",
                {
                    "ETag": etag,
                    "Last-Modified": http_dt,
                    "Accept-Ranges": "bytes",
                    "Content-Range": f"bytes {start}-{end}/{total}",
                },
            )
        print(f"S3 GET  s3://{bucket}/{key} ({total} bytes)", flush=True)
        return self._send(
            200,
            data,
            "application/octet-stream",
            {"ETag": etag, "Last-Modified": http_dt, "Accept-Ranges": "bytes"},
        )

    def do_PUT(self):
        bucket, key = _split_path(self.path)
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length) if length > 0 else b""
        if not key:
            return self._send(200, b"")
        if_none_match = self.headers.get("If-None-Match")
        if_match = self.headers.get("If-Match")
        etag = '"' + hashlib.md5(body).hexdigest() + '"'
        iso_dt, http_dt = _now()
        with LOCK:
            existing = OBJECTS.get((bucket, key))
            if if_none_match == "*" and existing is not None:
                return self._send(
                    412,
                    '<?xml version="1.0" encoding="UTF-8"?><Error><Code>PreconditionFailed</Code></Error>',
                )
            if if_match and (existing is None or existing[1].strip('"') != if_match.strip('"')):
                return self._send(
                    412,
                    '<?xml version="1.0" encoding="UTF-8"?><Error><Code>PreconditionFailed</Code></Error>',
                )
            OBJECTS[(bucket, key)] = (body, etag, iso_dt, http_dt)
        print(f"S3 PUT  s3://{bucket}/{key} ({len(body)} bytes)", flush=True)
        self._send(200, b"", "application/octet-stream", {"ETag": etag})

    def do_DELETE(self):
        bucket, key = _split_path(self.path)
        if key:
            with LOCK:
                OBJECTS.pop((bucket, key), None)
            print(f"S3 DEL  s3://{bucket}/{key}", flush=True)
        self._send(204, b"")

    def do_POST(self):
        parsed = urllib.parse.urlsplit(self.path)
        bucket, _key = _split_path(parsed.path)
        length = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(length).decode("utf-8", errors="ignore") if length > 0 else ""
        deleted = []
        if "delete" in parsed.query:
            keys = re.findall(r"<Key>(.*?)</Key>", body)
            with LOCK:
                for k in keys:
                    k = xmlutils.unescape(k)
                    OBJECTS.pop((bucket, k), None)
                    deleted.append(k)
            xml = (
                '<?xml version="1.0" encoding="UTF-8"?>'
                '<DeleteResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
                + "".join(f"<Deleted><Key>{xmlutils.escape(k)}</Key></Deleted>" for k in deleted)
                + "</DeleteResult>"
            )
            return self._send(200, xml)
        self._send(400, '<?xml version="1.0" encoding="UTF-8"?><Error><Code>InvalidRequest</Code></Error>')


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9999
    ThreadingHTTPServer(("0.0.0.0", port), S3Handler).serve_forever()
