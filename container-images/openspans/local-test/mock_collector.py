#!/usr/bin/env python3
"""Stdlib-only mock OTLP/HTTP collector for OpenSpans local smoke tests."""
import gzip
import json
import sys
import threading
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOCK = threading.Lock()
RECORDS: dict[str, list[dict]] = {}


def record(path: str, content_type: str, raw: bytes) -> None:
    text = raw.decode("utf-8", errors="replace")
    with LOCK:
        RECORDS.setdefault(path, []).append(
            {"content_type": content_type, "bytes": len(raw), "body": text}
        )


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def _send(self, code: int, body: bytes, ctype: str = "application/json") -> None:
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        if self.path == "/stats":
            with LOCK:
                summary = {
                    k: {"count": len(v), "bodies": [item["body"] for item in v]}
                    for k, v in RECORDS.items()
                }
            self._send(200, json.dumps(summary).encode())
            return
        self._send(404, b'{"error":"not found"}')

    def do_POST(self) -> None:
        if self.path == "/reset":
            with LOCK:
                RECORDS.clear()
            self._send(200, b'{"ok":true}')
            return

        length = int(self.headers.get("Content-Length", "0") or "0")
        raw = self.rfile.read(length) if length else b""
        enc = (self.headers.get("Content-Encoding") or "").lower().strip()
        if enc == "gzip" and raw:
            raw = gzip.decompress(raw)

        ctype = (self.headers.get("Content-Type") or "application/json").split(";")[0].strip()
        record(self.path, ctype, raw)
        print(f"COLLECTOR POST {self.path} type={ctype} bytes={len(raw)}", flush=True)

        if self.path.startswith("/failing/"):
            self._send(500, b'{"code":13,"message":"mock downstream error"}')
            return

        if ctype == "application/x-protobuf":
            self._send(200, b"", "application/x-protobuf")
        else:
            self._send(200, b"{}", "application/json")


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9999
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
