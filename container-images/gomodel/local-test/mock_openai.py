# Fake OpenAI upstream for local testing: logs each call, answers Models, Chat Completions, and Responses.
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def _send(self, code, body, ctype="application/json"):
        data = body.encode() if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("content-type", ctype)
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        print(
            "UPSTREAM GET",
            self.path,
            "auth=" + self.headers.get("authorization", "")[:16],
            flush=True,
        )
        if self.path.endswith("/models"):
            self._send(
                200,
                json.dumps(
                    {
                        "object": "list",
                        "data": [
                            {
                                "id": "gpt-mock",
                                "object": "model",
                                "created": 1700000000,
                                "owned_by": "openai",
                            }
                        ],
                    }
                ),
            )
            return
        self._send(404, json.dumps({"error": {"message": "mock: unknown path " + self.path}}))

    def do_POST(self):
        length = int(self.headers.get("content-length", 0))
        req = json.loads(self.rfile.read(length) or b"{}")
        print(
            "UPSTREAM POST",
            self.path,
            "auth=" + self.headers.get("authorization", "")[:16],
            "model=" + str(req.get("model")),
            "stream=" + str(req.get("stream")),
            flush=True,
        )
        text = "Hello from the mock upstream"
        model = req.get("model", "gpt-mock")
        if self.path.endswith("/chat/completions"):
            if req.get("stream"):
                self.send_response(200)
                self.send_header("content-type", "text/event-stream")
                self.send_header("cache-control", "no-cache")
                self.end_headers()
                for i, word in enumerate(text.split(" ")):
                    delta = ({"role": "assistant"} if i == 0 else {}) | {
                        "content": ("" if i == 0 else " ") + word
                    }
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
                    "usage": {"prompt_tokens": 5, "completion_tokens": 5, "total_tokens": 10},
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
                        "choices": [
                            {
                                "index": 0,
                                "message": {"role": "assistant", "content": text},
                                "finish_reason": "stop",
                            }
                        ],
                        "usage": {"prompt_tokens": 5, "completion_tokens": 5, "total_tokens": 10},
                    }
                ),
            )
        elif self.path.endswith("/responses"):
            self._send(
                200,
                json.dumps(
                    {
                        "id": "resp-mock",
                        "object": "response",
                        "created_at": int(time.time()),
                        "status": "completed",
                        "model": model,
                        "output": [
                            {
                                "type": "message",
                                "id": "msg-mock",
                                "role": "assistant",
                                "status": "completed",
                                "content": [
                                    {"type": "output_text", "text": text, "annotations": []}
                                ],
                            }
                        ],
                        "usage": {"input_tokens": 5, "output_tokens": 5, "total_tokens": 10},
                    }
                ),
            )
        else:
            self._send(404, json.dumps({"error": {"message": "mock: unknown path " + self.path}}))


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9999
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
