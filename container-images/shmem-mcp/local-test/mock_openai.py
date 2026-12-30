#!/usr/bin/env python3
"""Stdlib-only mock OpenAI Chat Completions server for local smoke tests."""

from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
import sys

PORT = int(os.environ.get("MOCK_PORT", "19001"))
EXPECTED_KEY = os.environ.get("MOCK_API_KEY", "sk-mock-provider-key")
REQUESTS = []


class Handler(BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        sys.stderr.write("[mock-openai] " + (fmt % args) + "\n")

    def _send_json(self, status, payload):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        if self.path == "/__health":
            self._send_json(200, {"ok": True})
            return
        if self.path == "/__requests":
            self._send_json(200, {"count": len(REQUESTS), "requests": REQUESTS})
            return
        self._send_json(404, {"error": "not found"})

    def do_POST(self):
        if self.path not in ("/v1/chat/completions", "/chat/completions"):
            self._send_json(404, {"error": "not found"})
            return

        auth = self.headers.get("Authorization", "")
        if auth != f"Bearer {EXPECTED_KEY}":
            self._send_json(401, {"error": {"message": "invalid api key"}})
            return

        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length) if length > 0 else b"{}"
        req = json.loads(raw.decode("utf-8"))
        messages = req.get("messages", [])
        joined = "\n".join(str(m.get("content", "")) for m in messages)
        resp_fmt = (req.get("response_format") or {}).get("type", "")

        REQUESTS.append(
            {
                "path": self.path,
                "model": req.get("model"),
                "auth": auth,
                "response_format": resp_fmt,
                "message_count": len(messages),
                "prompt_preview": joined[:300],
            }
        )

        # Return JSON when the caller requests structured output (e.g., query classification),
        # otherwise return a grounded answer citing fact [1].
        if resp_fmt == "json_object":
            content = json.dumps(
                {
                    "type": "single_fact",
                    "question_type": "factual",
                    "keywords": ["JWT", "sessions", "stateless"],
                    "time_filter": None,
                }
            )
        else:
            content = (
                "The API switched from server-side sessions to stateless JWTs with "
                "httpOnly refresh cookies so it can scale horizontally [1]."
            )

        self._send_json(
            200,
            {
                "id": f"chatcmpl-mock-{len(REQUESTS)}",
                "object": "chat.completion",
                "created": 1700000000,
                "model": req.get("model", "mock-qa-model"),
                "choices": [
                    {
                        "index": 0,
                        "message": {"role": "assistant", "content": content},
                        "finish_reason": "stop",
                    }
                ],
                "usage": {
                    "prompt_tokens": 32,
                    "completion_tokens": 24,
                    "total_tokens": 56,
                },
            },
        )


if __name__ == "__main__":
    server = HTTPServer(("0.0.0.0", PORT), Handler)
    sys.stderr.write(f"[mock-openai] listening on 0.0.0.0:{PORT}\n")
    server.serve_forever()
