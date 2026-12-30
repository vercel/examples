# Stdlib-only mock OpenAI + Anthropic upstream for local testing.
# Logs every call with the auth header it received so tests can confirm client keys never leak.
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def _send(self, code, body, content_type="application/json"):
        data = body.encode() if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("content-type", content_type)
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        auth = self.headers.get("authorization", "")
        print(f"UPSTREAM GET {self.path} auth={auth}", flush=True)
        if self.path.endswith("/v1/models"):
            self._send(
                200,
                json.dumps(
                    {
                        "object": "list",
                        "data": [{"id": "gpt-mock", "object": "model"}],
                    }
                ),
            )
            return
        self._send(404, json.dumps({"error": {"message": f"mock: unknown GET {self.path}"}}))

    def do_POST(self):
        length = int(self.headers.get("content-length", 0))
        req = json.loads(self.rfile.read(length) or b"{}")
        auth = self.headers.get("authorization", "")
        x_api_key = self.headers.get("x-api-key", "")
        print(
            f"UPSTREAM POST {self.path} auth={auth} x-api-key={x_api_key} "
            f"model={req.get('model')} stream={req.get('stream')}",
            flush=True,
        )
        text = "Hello from the mock upstream"

        if self.path.endswith("/v1/chat/completions"):
            if auth != "Bearer sk-mock-openai":
                self._send(401, json.dumps({"error": {"message": "wrong upstream openai key"}}))
                return
            if req.get("stream"):
                self.send_response(200)
                self.send_header("content-type", "text/event-stream")
                self.send_header("cache-control", "no-cache")
                self.end_headers()
                for i, word in enumerate(text.split(" ")):
                    delta = {"content": ("" if i == 0 else " ") + word}
                    if i == 0:
                        delta["role"] = "assistant"
                    chunk = {
                        "id": "chatcmpl-mock",
                        "object": "chat.completion.chunk",
                        "created": int(time.time()),
                        "model": req.get("model", "gpt-mock"),
                        "choices": [{"index": 0, "delta": delta, "finish_reason": None}],
                    }
                    self.wfile.write(f"data: {json.dumps(chunk)}\n\n".encode())
                    self.wfile.flush()
                end = {
                    "id": "chatcmpl-mock",
                    "object": "chat.completion.chunk",
                    "created": int(time.time()),
                    "model": req.get("model", "gpt-mock"),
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
                        "model": req.get("model", "gpt-mock"),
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
            return

        if self.path.endswith("/v1/responses"):
            if auth != "Bearer sk-mock-openai":
                self._send(401, json.dumps({"error": {"message": "wrong upstream openai key"}}))
                return
            self._send(
                200,
                json.dumps(
                    {
                        "id": "resp-mock",
                        "object": "response",
                        "created_at": int(time.time()),
                        "status": "completed",
                        "model": req.get("model", "gpt-mock"),
                        "output": [
                            {
                                "type": "message",
                                "id": "msg-mock",
                                "role": "assistant",
                                "status": "completed",
                                "content": [{"type": "output_text", "text": text, "annotations": []}],
                            }
                        ],
                        "usage": {"input_tokens": 5, "output_tokens": 5, "total_tokens": 10},
                    }
                ),
            )
            return

        if self.path.endswith("/v1/messages"):
            if x_api_key != "sk-ant-mock-upstream" or auth:
                self._send(401, json.dumps({"error": {"message": "wrong upstream anthropic auth"}}))
                return
            self._send(
                200,
                json.dumps(
                    {
                        "id": "msg-mock",
                        "type": "message",
                        "role": "assistant",
                        "model": req.get("model", "claude-mock"),
                        "content": [{"type": "text", "text": text}],
                        "stop_reason": "end_turn",
                        "usage": {"input_tokens": 5, "output_tokens": 5},
                    }
                ),
            )
            return

        self._send(404, json.dumps({"error": {"message": f"mock: unknown POST {self.path}"}}))


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9999
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
