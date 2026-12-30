# Stdlib-only in-memory S3-compatible mock for local duckparq testing.
# Supports path-style PUT, GET (with Range), HEAD, DELETE, ListObjectsV2, and S3 multipart uploads.
import hashlib
import sys
import threading
import urllib.parse
import uuid
import xml.etree.ElementTree as ET
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.Lock()
OBJECTS = {}   # key -> bytes
UPLOADS = {}   # upload_id -> {key, parts: {part_num: bytes}}


def _etag(data: bytes) -> str:
    return f'"{hashlib.md5(data).hexdigest()}"'


class MockS3Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _read_body(self) -> bytes:
        if self.headers.get("transfer-encoding", "").lower() == "chunked":
            chunks = []
            while True:
                line = self.rfile.readline().strip()
                size = int(line.split(b";", 1)[0], 16)
                if size == 0:
                    self.rfile.readline()
                    break
                chunks.append(self.rfile.read(size))
                self.rfile.readline()
            return b"".join(chunks)
        length = int(self.headers.get("content-length", "0"))
        return self.rfile.read(length) if length > 0 else b""

    def _send(self, code: int, body: bytes = b"", ctype: str = "application/octet-stream", extra_headers=None):
        self.send_response(code)
        if ctype:
            self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        if extra_headers:
            for k, v in extra_headers.items():
                self.send_header(k, v)
        self.end_headers()
        if body and self.command != "HEAD":
            self.wfile.write(body)

    def _parse(self):
        parsed = urllib.parse.urlsplit(self.path)
        qs = urllib.parse.parse_qs(parsed.query, keep_blank_values=True)
        path = urllib.parse.unquote(parsed.path).lstrip("/")
        parts = path.split("/", 1)
        bucket = parts[0] if parts else ""
        key = parts[1] if len(parts) > 1 else ""
        return bucket, key, qs

    def do_PUT(self):
        bucket, key, qs = self._parse()
        body = self._read_body()
        if "uploadId" in qs and "partNumber" in qs:
            uid = qs["uploadId"][0]
            pnum = int(qs["partNumber"][0])
            with LOCK:
                UPLOADS[uid]["parts"][pnum] = body
            self._send(200, b"", extra_headers={"ETag": _etag(body)})
            return
        full_key = f"{bucket}/{key}"
        with LOCK:
            OBJECTS[full_key] = body
        print(f"MOCK-S3 PUT /{full_key} ({len(body)} bytes)", flush=True)
        self._send(200, b"", extra_headers={"ETag": _etag(body)})

    def do_POST(self):
        bucket, key, qs = self._parse()
        body = self._read_body()
        if "uploads" in qs:
            uid = uuid.uuid4().hex
            with LOCK:
                UPLOADS[uid] = {"key": f"{bucket}/{key}", "parts": {}}
            xml = (
                f'<?xml version="1.0" encoding="UTF-8"?>'
                f'<InitiateMultipartUploadResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
                f'<Bucket>{bucket}</Bucket><Key>{key}</Key><UploadId>{uid}</UploadId>'
                f'</InitiateMultipartUploadResult>'
            ).encode()
            self._send(200, xml, ctype="application/xml")
            return
        if "uploadId" in qs:
            uid = qs["uploadId"][0]
            with LOCK:
                up = UPLOADS.pop(uid)
                data = b"".join(up["parts"][k] for k in sorted(up["parts"]))
                OBJECTS[up["key"]] = data
            print(f"MOCK-S3 COMPLETE /{up['key']} ({len(data)} bytes)", flush=True)
            xml = (
                f'<?xml version="1.0" encoding="UTF-8"?>'
                f'<CompleteMultipartUploadResult xmlns="http://s3.amazonaws.com/doc/2006-03-01/">'
                f'<Bucket>{bucket}</Bucket><Key>{key}</Key><ETag>{_etag(data)}</ETag>'
                f'</CompleteMultipartUploadResult>'
            ).encode()
            self._send(200, xml, ctype="application/xml")
            return
        self._send(404, b"")

    def do_HEAD(self):
        bucket, key, _ = self._parse()
        full_key = f"{bucket}/{key}"
        with LOCK:
            data = OBJECTS.get(full_key)
        if data is None:
            self._send(404, b"")
            return
        self._send(200, b"", extra_headers={
            "Content-Length": str(len(data)),
            "ETag": _etag(data),
            "Accept-Ranges": "bytes",
        })

    def do_GET(self):
        if self.path == "/_mock/list":
            with LOCK:
                keys = sorted(OBJECTS.keys())
            self._send(200, ("\n".join(keys) + ("\n" if keys else "")).encode(), ctype="text/plain")
            return
        bucket, key, qs = self._parse()
        if key == "" or "list-type" in qs:
            prefix = qs.get("prefix", [""])[0]
            full_prefix = f"{bucket}/{prefix}"
            with LOCK:
                matches = [(k[len(bucket) + 1:], len(v), _etag(v)) for k, v in sorted(OBJECTS.items()) if k.startswith(full_prefix)]
            root = ET.Element("ListBucketResult", xmlns="http://s3.amazonaws.com/doc/2006-03-01/")
            ET.SubElement(root, "Name").text = bucket
            ET.SubElement(root, "Prefix").text = prefix
            ET.SubElement(root, "KeyCount").text = str(len(matches))
            ET.SubElement(root, "IsTruncated").text = "false"
            for obj_key, size, etag in matches:
                c = ET.SubElement(root, "Contents")
                ET.SubElement(c, "Key").text = obj_key
                ET.SubElement(c, "Size").text = str(size)
                ET.SubElement(c, "ETag").text = etag
            self._send(200, ET.tostring(root, encoding="utf-8", xml_declaration=True), ctype="application/xml")
            return

        full_key = f"{bucket}/{key}"
        with LOCK:
            data = OBJECTS.get(full_key)
        if data is None:
            self._send(404, b"<Error><Code>NoSuchKey</Code></Error>", ctype="application/xml")
            return

        rng = self.headers.get("range")
        if rng and rng.startswith("bytes="):
            spec = rng[6:].split(",")[0]
            start_s, end_s = spec.split("-", 1)
            total = len(data)
            if start_s == "":
                suffix = int(end_s)
                start = max(0, total - suffix)
                end = total - 1
            else:
                start = int(start_s)
                end = int(end_s) if end_s else total - 1
            end = min(end, total - 1)
            part = data[start:end + 1]
            self._send(206, part, extra_headers={
                "Content-Range": f"bytes {start}-{end}/{total}",
                "Accept-Ranges": "bytes",
                "ETag": _etag(data),
            })
            return

        self._send(200, data, extra_headers={"ETag": _etag(data), "Accept-Ranges": "bytes"})

    def do_DELETE(self):
        bucket, key, qs = self._parse()
        if "uploadId" in qs:
            with LOCK:
                UPLOADS.pop(qs["uploadId"][0], None)
            self._send(204, b"")
            return
        full_key = f"{bucket}/{key}"
        with LOCK:
            OBJECTS.pop(full_key, None)
        self._send(204, b"")


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9999
    ThreadingHTTPServer(("0.0.0.0", port), MockS3Handler).serve_forever()
