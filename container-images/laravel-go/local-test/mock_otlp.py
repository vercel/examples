# Stdlib-only mock OTLP/HTTP trace collector for local smoke testing.
# Accepts POST /v1/traces, logs the request path, payload length, and auth header, and returns 200.
import json
import os
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG_PATH = os.environ.get("MOCK_OTLP_LOG", "/tmp/laravel-go-otlp.log")


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_POST(self):
        length = int(self.headers.get("content-length", 0))
        body = self.rfile.read(length) if length > 0 else b""
        auth = self.headers.get("x-otlp-token", "")
        ctype = self.headers.get("content-type", "")
        line = f"OTLP POST {self.path} bytes={len(body)} content-type={ctype} token={auth}"
        print(line, flush=True)
        with open(LOG_PATH, "a", encoding="utf-8") as f:
            f.write(line + "\n")
        resp = json.dumps({"partialSuccess": {}}).encode("utf-8")
        self.send_response(200)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(resp)))
        self.end_headers()
        self.wfile.write(resp)


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 14318
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
