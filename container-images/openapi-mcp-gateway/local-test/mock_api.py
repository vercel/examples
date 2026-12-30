# Stdlib-only mock OpenAPI upstream server for local openapi-mcp-gateway smoke tests.
# Verifies Bearer authentication and records incoming requests (headers and query params)
# so smoke-test.sh can confirm upstream credentials and pinned guardrails were enforced.
import json
import os
import sys
import threading
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

EXPECTED_TOKEN = os.environ.get("MOCK_UPSTREAM_TOKEN", "mock-upstream-secret")
LOCK = threading.Lock()
ITEMS = [
    {"id": "item-1", "name": "Edge Router", "category": "network", "tenant": "acme", "internal_cost": 42},
    {"id": "item-2", "name": "Fluid Runner", "category": "compute", "tenant": "acme", "internal_cost": 99},
    {"id": "item-3", "name": "Other Tenant Item", "category": "compute", "tenant": "other", "internal_cost": 10},
]


class MockAPIHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def _send_json(self, code, payload):
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)

    def _require_auth(self):
        auth = self.headers.get("Authorization", "")
        if auth != f"Bearer {EXPECTED_TOKEN}":
            print(f"MOCK_API {self.command} {self.path} -> 401 auth={auth!r}", flush=True)
            self._send_json(401, {"error": "unauthorized"})
            return False
        return True

    def do_GET(self):
        if not self._require_auth():
            return
        parsed = urllib.parse.urlsplit(self.path)
        qs = urllib.parse.parse_qs(parsed.query)
        tenant = qs.get("tenant", [""])[0]
        category = qs.get("category", [""])[0]

        if parsed.path == "/items":
            with LOCK:
                matched = [
                    it for it in ITEMS
                    if (not tenant or it["tenant"] == tenant)
                    and (not category or it["category"] == category)
                ]
            print(
                f"MOCK_API GET {parsed.path} tenant={tenant} category={category} auth=ok -> 200 ({len(matched)} items)",
                flush=True,
            )
            self._send_json(200, {"tenant": tenant, "items": matched})
            return

        if parsed.path.startswith("/items/"):
            item_id = parsed.path[len("/items/"):]
            with LOCK:
                found = next((it for it in ITEMS if it["id"] == item_id), None)
            if not found:
                print(f"MOCK_API GET {parsed.path} auth=ok -> 404", flush=True)
                self._send_json(404, {"error": "not found"})
                return
            print(f"MOCK_API GET {parsed.path} auth=ok -> 200", flush=True)
            self._send_json(200, found)
            return

        self._send_json(404, {"error": "unknown route"})

    def do_POST(self):
        if not self._require_auth():
            return
        parsed = urllib.parse.urlsplit(self.path)
        if parsed.path != "/items":
            self._send_json(404, {"error": "unknown route"})
            return
        length = int(self.headers.get("Content-Length", "0") or "0")
        raw = self.rfile.read(length) if length > 0 else b"{}"
        data = json.loads(raw.decode("utf-8"))
        with LOCK:
            new_item = {
                "id": f"item-{len(ITEMS) + 1}",
                "name": data.get("name", ""),
                "category": data.get("category", ""),
                "tenant": "acme",
                "internal_cost": 0,
            }
            ITEMS.append(new_item)
        print(
            f"MOCK_API POST /items name={new_item['name']} category={new_item['category']} auth=ok -> 201",
            flush=True,
        )
        self._send_json(201, new_item)

    def do_DELETE(self):
        if not self._require_auth():
            return
        self._send_json(403, {"error": "delete should be blocked by gateway policy"})


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 9001
    ThreadingHTTPServer(("0.0.0.0", port), MockAPIHandler).serve_forever()
