# Stdlib-only mock S3 (path-style) and mock OIDC discovery server for local testing.
# Stores uploaded objects in memory and logs each request to stdout.
import email.utils
import hashlib
import json
import sys
import threading
import time
import urllib.parse
import xml.etree.ElementTree as ET
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.Lock()
OBJECTS: dict[str, dict] = {}
BUCKET = "dropshelf"
ISSUER = "http://127.0.0.1:9999"


def _xml_escape(s: str) -> str:
    return (
        s.replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace('"', "&quot;")
    )


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _send(self, code: int, body: bytes, content_type: str = "application/xml", extra_headers: dict | None = None):
        self.send_response(code)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD" and body:
            self.wfile.write(body)

    def _read_body(self) -> bytes:
        te = (self.headers.get("Transfer-Encoding") or "").lower()
        if "chunked" in te:
            chunks = []
            while True:
                line = self.rfile.readline()
                if not line:
                    break
                size = int(line.split(b";", 1)[0].strip(), 16)
                if size == 0:
                    self.rfile.readline()
                    break
                chunks.append(self.rfile.read(size))
                self.rfile.readline()
            return b"".join(chunks)
        length = int(self.headers.get("Content-Length", "0"))
        return self.rfile.read(length) if length > 0 else b""

    def _split_s3(self):
        parsed = urllib.parse.urlsplit(self.path)
        parts = parsed.path.lstrip("/").split("/", 1)
        bucket = urllib.parse.unquote(parts[0]) if parts and parts[0] else ""
        key = urllib.parse.unquote(parts[1]) if len(parts) > 1 else ""
        qs = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
        return parsed.path, bucket, key, qs

    def do_HEAD(self):
        path, bucket, key, _ = self._split_s3()
        if bucket != BUCKET:
            self._send(404, b"")
            return
        if not key:
            print(f"MOCK S3 HEAD /{bucket}", flush=True)
            self._send(200, b"")
            return
        with LOCK:
            obj = OBJECTS.get(key)
        if not obj:
            self._send(404, b"")
            return
        print(f"MOCK S3 HEAD /{bucket}/{key}", flush=True)
        self._send(
            200,
            b"",
            content_type=obj["content_type"],
            extra_headers={
                "Content-Length": str(len(obj["data"])),
                "ETag": obj["etag"],
                "Last-Modified": obj["last_modified"],
            },
        )

    def do_GET(self):
        path, bucket, key, qs = self._split_s3()

        # OIDC discovery endpoints
        if path == "/.well-known/openid-configuration":
            print("MOCK OIDC GET /.well-known/openid-configuration", flush=True)
            doc = {
                "issuer": ISSUER,
                "authorization_endpoint": f"{ISSUER}/authorize",
                "token_endpoint": f"{ISSUER}/token",
                "userinfo_endpoint": f"{ISSUER}/userinfo",
                "jwks_uri": f"{ISSUER}/jwks.json",
                "response_types_supported": ["code"],
                "subject_types_supported": ["public"],
                "id_token_signing_alg_values_supported": ["RS256"],
                "scopes_supported": ["openid", "profile", "email"],
            }
            self._send(200, json.dumps(doc).encode(), content_type="application/json")
            return

        if path == "/jwks.json":
            print("MOCK OIDC GET /jwks.json", flush=True)
            self._send(200, json.dumps({"keys": []}).encode(), content_type="application/json")
            return

        if bucket != BUCKET:
            self._send(404, b"<Error><Code>NoSuchBucket</Code></Error>")
            return

        if not key:
            prefix = (qs.get("prefix") or [""])[0]
            print(f"MOCK S3 LIST /{bucket} prefix={prefix}", flush=True)
            with LOCK:
                items = [(k, v) for k, v in sorted(OBJECTS.items()) if k.startswith(prefix)]
            entries = []
            for k, v in items:
                entries.append(
                    f"<Contents><Key>{_xml_escape(k)}</Key>"
                    f"<LastModified>{v['iso_time']}</LastModified>"
                    f"<ETag>{_xml_escape(v['etag'])}</ETag>"
                    f"<Size>{len(v['data'])}</Size></Contents>"
                )
            xml = (
                '<?xml version="1.0" encoding="UTF-8"?>'
                '<ListBucketResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
                f"<Name>{_xml_escape(bucket)}</Name>"
                f"<Prefix>{_xml_escape(prefix)}</Prefix>"
                f"<KeyCount>{len(items)}</KeyCount>"
                "<IsTruncated>false</IsTruncated>"
                + "".join(entries)
                + "</ListBucketResult>"
            )
            self._send(200, xml.encode())
            return

        with LOCK:
            obj = OBJECTS.get(key)
        if not obj:
            self._send(404, b"<Error><Code>NoSuchKey</Code></Error>")
            return

        data = obj["data"]
        rng = self.headers.get("Range")
        if rng and rng.startswith("bytes="):
            spec = rng[len("bytes="):].split(",", 1)[0]
            start_s, end_s = spec.split("-", 1)
            start = int(start_s) if start_s else 0
            end = int(end_s) if end_s else len(data) - 1
            end = min(end, len(data) - 1)
            chunk = data[start : end + 1]
            print(f"MOCK S3 GET /{bucket}/{key} range={start}-{end}", flush=True)
            self._send(
                206,
                chunk,
                content_type=obj["content_type"],
                extra_headers={
                    "Content-Range": f"bytes {start}-{end}/{len(data)}",
                    "ETag": obj["etag"],
                    "Last-Modified": obj["last_modified"],
                },
            )
            return

        print(f"MOCK S3 GET /{bucket}/{key} ({len(data)} bytes)", flush=True)
        self._send(
            200,
            data,
            content_type=obj["content_type"],
            extra_headers={
                "ETag": obj["etag"],
                "Last-Modified": obj["last_modified"],
            },
        )

    def do_PUT(self):
        _, bucket, key, _ = self._split_s3()
        if bucket != BUCKET or not key:
            self._send(404, b"<Error><Code>NoSuchBucket</Code></Error>")
            return

        copy_src = self.headers.get("x-amz-copy-source")
        if copy_src:
            src_unquoted = urllib.parse.unquote(copy_src).lstrip("/")
            src_bucket, _, src_key = src_unquoted.partition("/")
            with LOCK:
                orig = OBJECTS.get(src_key) if src_bucket == BUCKET else None
                if not orig:
                    self._send(404, b"<Error><Code>NoSuchKey</Code></Error>")
                    return
                data = orig["data"]
                ctype = self.headers.get("Content-Type") or orig["content_type"]
                now = time.time()
                etag = '"' + hashlib.md5(data).hexdigest() + '"'
                OBJECTS[key] = {
                    "data": data,
                    "content_type": ctype,
                    "etag": etag,
                    "last_modified": email.utils.formatdate(now, usegmt=True),
                    "iso_time": time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(now)),
                }
            print(f"MOCK S3 COPY /{bucket}/{src_key} -> /{bucket}/{key}", flush=True)
            xml = (
                '<?xml version="1.0" encoding="UTF-8"?>'
                f"<CopyObjectResult><ETag>{_xml_escape(etag)}</ETag></CopyObjectResult>"
            )
            self._send(200, xml.encode())
            return

        data = self._read_body()
        ctype = self.headers.get("Content-Type") or "application/octet-stream"
        now = time.time()
        etag = '"' + hashlib.md5(data).hexdigest() + '"'
        with LOCK:
            OBJECTS[key] = {
                "data": data,
                "content_type": ctype,
                "etag": etag,
                "last_modified": email.utils.formatdate(now, usegmt=True),
                "iso_time": time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(now)),
            }
        print(f"MOCK S3 PUT /{bucket}/{key} ({len(data)} bytes)", flush=True)
        self._send(200, b"", extra_headers={"ETag": etag})

    def do_POST(self):
        _, bucket, _, qs = self._split_s3()
        if bucket != BUCKET:
            self._send(404, b"<Error><Code>NoSuchBucket</Code></Error>")
            return
        body = self._read_body()
        if "delete" in qs:
            deleted = 0
            try:
                root = ET.fromstring(body)
                with LOCK:
                    for el in root.iter():
                        if el.tag.endswith("Key") and el.text:
                            if OBJECTS.pop(el.text, None) is not None:
                                deleted += 1
            except Exception:
                pass
            print(f"MOCK S3 DELETE_BATCH /{bucket} ({deleted} removed)", flush=True)
            xml = '<?xml version="1.0" encoding="UTF-8"?><DeleteResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/"></DeleteResult>'
            self._send(200, xml.encode())
            return
        self._send(404, b"")

    def do_DELETE(self):
        _, bucket, key, _ = self._split_s3()
        if bucket != BUCKET:
            self._send(404, b"<Error><Code>NoSuchBucket</Code></Error>")
            return
        with LOCK:
            OBJECTS.pop(key, None)
        print(f"MOCK S3 DELETE /{bucket}/{key}", flush=True)
        self._send(204, b"")


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9999
    if len(sys.argv) > 2:
        ISSUER = sys.argv[2].rstrip("/")
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
