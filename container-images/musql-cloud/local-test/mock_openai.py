# Fake OpenAI Chat Completions upstream for local AI SQL testing. Stdlib-only, no real API keys.
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def _send(self, code, body):
        data = body.encode() if isinstance(body, str) else body
        self.send_response(code)
        self.send_header("content-type", "application/json")
        self.send_header("content-length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_POST(self):
        length = int(self.headers.get("content-length", 0))
        req = json.loads(self.rfile.read(length) or b"{}")
        auth = self.headers.get("authorization", "")
        print(
            "MOCK POST",
            self.path,
            "auth=" + auth[:20],
            "model=" + str(req.get("model")),
            flush=True,
        )
        if self.path.endswith("/chat/completions"):
            reply = "```sql\nSELECT name, score FROM items WHERE score > 50;\n```"
            self._send(
                200,
                json.dumps(
                    {
                        "id": "chatcmpl-mock-1",
                        "object": "chat.completion",
                        "created": int(time.time()),
                        "model": req.get("model", "gpt-mock"),
                        "choices": [
                            {
                                "index": 0,
                                "message": {"role": "assistant", "content": reply},
                                "finish_reason": "stop",
                            }
                        ],
                        "usage": {
                            "prompt_tokens": 24,
                            "completion_tokens": 14,
                            "total_tokens": 38,
                        },
                    }
                ),
            )
        else:
            self._send(404, json.dumps({"error": {"message": "unknown path: " + self.path}}))


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9999
    ThreadingHTTPServer(("0.0.0.0", port), Handler).serve_forever()
