#!/usr/bin/env python3
"""Fake OpenAI-compatible upstream for local smoke tests. Stdlib only; no real API keys used."""
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

EXPECTED_UPSTREAM_KEY = "sk-mock-upstream"


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def _send(self, code: int, body: str, ctype: str = "application/json"):
        data = body.encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _check_auth(self) -> bool:
        auth = self.headers.get("Authorization", "")
        print(f"UPSTREAM {self.command} {self.path} auth={auth[:16]}", flush=True)
        if auth != f"Bearer {EXPECTED_UPSTREAM_KEY}":
            self._send(401, json.dumps({"error": {"message": "unexpected upstream auth"}}))
            return False
        return True

    def do_GET(self):
        if not self._check_auth():
            return
        if self.path == "/v1/models":
            self._send(200, json.dumps({"object": "list", "data": [{"id": "mock-llm", "object": "model"}]}))
        else:
            self._send(404, json.dumps({"error": {"message": "mock: unknown path " + self.path}}))

    def do_POST(self):
        if not self._check_auth():
            return
        length = int(self.headers.get("Content-Length", "0") or "0")
        req = json.loads(self.rfile.read(length) or b"{}")
        model = req.get("model", "mock-llm")
        text = "Hello from the mock upstream"
        if self.path == "/v1/chat/completions":
            if req.get("stream"):
                self.send_response(200)
                self.send_header("Content-Type", "text/event-stream")
                self.send_header("Cache-Control", "no-cache")
                self.end_headers()
                for i, word in enumerate(text.split(" ")):
                    delta = ({"role": "assistant"} if i == 0 else {}) | {"content": ("" if i == 0 else " ") + word}
                    chunk = {
                        "id": "chatcmpl-mock",
                        "object": "chat.completion.chunk",
                        "created": int(time.time()),
                        "model": model,
                        "choices": [{"index": 0, "delta": delta, "finish_reason": None}],
                    }
                    self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
                    self.wfile.flush()
                end = {
                    "id": "chatcmpl-mock",
                    "object": "chat.completion.chunk",
                    "created": int(time.time()),
                    "model": model,
                    "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
                }
                self.wfile.write(f"data: {json.dumps(end)}\n\ndata: [DONE]\n\n".encode())
                self.wfile.flush()
                return
            self._send(
                200,
                json.dumps(
                    {
                        "id": "chatcmpl-mock",
                        "object": "chat.completion",
                        "created": int(time.time()),
                        "model": model,
                        "choices": [{"index": 0, "message": {"role": "assistant", "content": text}, "finish_reason": "stop"}],
                    }
                ),
            )
            return
        self._send(404, json.dumps({"error": {"message": "mock: unknown path " + self.path}}))


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9999
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
