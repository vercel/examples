#!/usr/bin/env python3
"""Stdlib-only fake OpenAI-compatible server (embeddings + chat completions) for local smoke testing."""

import hashlib
import json
import math
import re
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

EMBED_DIM = 1024
WORD_RE = re.compile(r"[a-z0-9]+")
BLOCK_RE = re.compile(
    r"^\[(c\d+)\][^\n]*\n([\s\S]*?)(?=^\[c\d+\]|^\S+:\s*$|^Question:|^</mirabase_context>|\Z)",
    re.MULTILINE,
)


def embed_text(text: str, dim: int = EMBED_DIM) -> list[float]:
    vec = [0.0] * dim
    tokens = WORD_RE.findall(text.lower()) or ["empty"]
    for tok in tokens:
        digest = hashlib.sha256(tok.encode("utf-8")).digest()
        idx = int.from_bytes(digest[:4], "big") % dim
        sign = 1.0 if (digest[4] & 1) == 0 else -1.0
        vec[idx] += sign
    norm = math.sqrt(sum(v * v for v in vec)) or 1.0
    return [round(v / norm, 6) for v in vec]


def extract_text(content) -> str:
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return "".join(
            p if isinstance(p, str) else str(p.get("text", ""))
            for p in content
            if isinstance(p, (str, dict))
        )
    return ""


def answer_from_messages(messages: list[dict], response_format) -> str:
    joined = "\n".join(extract_text(m.get("content", "")) for m in messages)
    if isinstance(response_format, dict) and response_format.get("type") in ("json_object", "json_schema"):
        return json.dumps({"memories": [], "facts": [], "summary": "Mock summary."})
    blocks = BLOCK_RE.findall(joined)
    if blocks:
        cid, body = blocks[0]
        lines = [ln.strip().lstrip("#>-* ") for ln in body.splitlines() if ln.strip() and not ln.strip().startswith(("Time:", "Source:", "Attribution:"))]
        snippet = (lines[0] if lines else "Verified from mock evidence.")[:200]
        return f"{snippet} [{cid}]"
    return "Hello from the mock OpenAI upstream."


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def _send(self, code: int, body: bytes | str, ctype: str = "application/json"):
        data = body.encode("utf-8") if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("content-type", ctype)
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        print(f"UPSTREAM GET {self.path}", flush=True)
        if self.path.endswith("/models"):
            self._send(200, json.dumps({
                "object": "list",
                "data": [
                    {"id": "mock-embed", "object": "model"},
                    {"id": "mock-chat", "object": "model"},
                ],
            }))
        else:
            self._send(200, json.dumps({"ok": True}))

    def do_POST(self):
        length = int(self.headers.get("content-length", 0))
        req = json.loads(self.rfile.read(length) or b"{}")
        auth = self.headers.get("authorization", "")[:24]
        print(f"UPSTREAM POST {self.path} auth={auth} model={req.get('model')} stream={req.get('stream')}", flush=True)

        if self.path.endswith("/embeddings"):
            inp = req.get("input", [])
            texts = [inp] if isinstance(inp, str) else list(inp)
            dim = int(req.get("dimensions") or EMBED_DIM)
            data = [
                {"object": "embedding", "index": i, "embedding": embed_text(str(t), dim)}
                for i, t in enumerate(texts)
            ]
            self._send(200, json.dumps({
                "object": "list",
                "data": data,
                "model": req.get("model", "mock-embed"),
                "usage": {"prompt_tokens": len(texts) * 4, "total_tokens": len(texts) * 4},
            }))
            return

        if self.path.endswith("/chat/completions"):
            model = req.get("model", "mock-chat")
            reply = answer_from_messages(req.get("messages", []), req.get("response_format"))
            if req.get("stream"):
                self.send_response(200)
                self.send_header("content-type", "text/event-stream")
                self.end_headers()
                for i, word in enumerate(reply.split(" ")):
                    delta = ({"role": "assistant"} if i == 0 else {}) | {"content": ("" if i == 0 else " ") + word}
                    chunk = {
                        "id": "chatcmpl-mock",
                        "object": "chat.completion.chunk",
                        "created": int(time.time()),
                        "model": model,
                        "choices": [{"index": 0, "delta": delta, "finish_reason": None}],
                    }
                    self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode("utf-8"))
                    self.wfile.flush()
                done = {
                    "id": "chatcmpl-mock",
                    "object": "chat.completion.chunk",
                    "created": int(time.time()),
                    "model": model,
                    "choices": [{"index": 0, "delta": {}, "finish_reason": "stop"}],
                    "usage": {"prompt_tokens": 12, "completion_tokens": 8, "total_tokens": 20},
                }
                self.wfile.write(f"data: {json.dumps(done)}\n\ndata: [DONE]\n\n".encode("utf-8"))
                self.wfile.flush()
                return

            self._send(200, json.dumps({
                "id": "chatcmpl-mock",
                "object": "chat.completion",
                "created": int(time.time()),
                "model": model,
                "choices": [{"index": 0, "message": {"role": "assistant", "content": reply}, "finish_reason": "stop"}],
                "usage": {"prompt_tokens": 12, "completion_tokens": 8, "total_tokens": 20},
            }))
            return

        self._send(404, json.dumps({"error": {"message": f"mock: unknown path {self.path}"}}))


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9999
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
