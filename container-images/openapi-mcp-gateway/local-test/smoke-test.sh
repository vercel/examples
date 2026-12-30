#!/usr/bin/env bash
# Smoke-test the OpenAPI MCP Gateway container image against a local stdlib-only mock API.
# No real API keys or external network calls are used.
# Usage (from this example's folder, after `docker build -t openapi-mcp-gateway-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-openapi-mcp-gateway-on-vercel}
SERVER_PORT=${SERVER_PORT:-8080}
MOCK_PORT=${MOCK_PORT:-9001}
HERE=$(cd "$(dirname "$0")" && pwd)
BASE="http://127.0.0.1:${SERVER_PORT}"
BODY_FILE="/tmp/omgw-smoke-body-$$"
HDR_FILE="/tmp/omgw-smoke-hdr-$$"
MOCK_LOG="/tmp/omgw-smoke-api-$$"

NAME="omgw-smoke-$$"
RO_NAME="omgw-smoke-ro-$$"
MOCK_PID=""

UPSTREAM_KEY="mock-upstream-secret"
READER_SECRET="mock-reader-secret"
WRITER_SECRET="mock-writer-secret"

cleanup() {
  docker rm -f "$NAME" "$RO_NAME" >/dev/null 2>&1 || true
  [ -n "$MOCK_PID" ] && kill "$MOCK_PID" 2>/dev/null || true
  rm -f "$BODY_FILE" "$HDR_FILE" "$MOCK_LOG"
}
trap cleanup EXIT

fail=0
pass() { echo "PASS  $1"; }
fail_msg() { echo "FAIL  $1"; fail=1; }

check() { # name, expected HTTP status, curl args...
  local name=$1 want=$2; shift 2
  local got
  got=$(curl -s -D "$HDR_FILE" -o "$BODY_FILE" -w '%{http_code}' "$@")
  if [ "$got" = "$want" ]; then
    pass "$name ($got)"
  else
    fail_msg "$name (got $got, want $want)"
    cat "$BODY_FILE"
    echo
  fi
}

# Parse a JSON or SSE ("data: {...}") MCP Streamable HTTP response file to JSON.
mcp_eval() { # body_file, python_snippet (reads `msg` dict)
  python3 - "$1" "$2" <<'PY'
import json, sys

raw = open(sys.argv[1], "r", encoding="utf-8").read().strip()
if raw.startswith("{"):
    payload = raw
else:
    payload = None
    for line in raw.splitlines():
        if line.startswith("data:"):
            data = line[len("data:"):].strip()
            if data:
                payload = data
    if payload is None:
        raise SystemExit(f"no JSON/SSE payload found in: {raw[:200]!r}")

msg = json.loads(payload)
exec(sys.argv[2], {"msg": msg, "json": json})
PY
}

# 1. Fail closed when required secrets are missing.
if docker run --rm \
  -v "$HERE:/test-config:ro" \
  -e GATEWAY_CONFIG=/test-config/config.yml \
  "$IMAGE" >/dev/null 2>&1; then
  fail_msg "rejects missing upstream/client secrets at startup (expected non-zero exit)"
else
  pass "rejects missing upstream/client secrets at startup"
fi

# 2. Start stdlib-only mock OpenAPI server.
MOCK_UPSTREAM_TOKEN="$UPSTREAM_KEY" python3 "$HERE/mock_api.py" "$MOCK_PORT" >"$MOCK_LOG" 2>&1 &
MOCK_PID=$!

for _ in $(seq 1 30); do
  if curl -sf -H "Authorization: Bearer ${UPSTREAM_KEY}" "http://127.0.0.1:${MOCK_PORT}/items" >/dev/null 2>&1; then
    break
  fi
  sleep 0.1
done

if [ "$(uname)" = Linux ]; then
  NET=(--network host)
  UPSTREAM_URL="http://127.0.0.1:${MOCK_PORT}"
else
  NET=(-p "${SERVER_PORT}:${SERVER_PORT}")
  UPSTREAM_URL="http://host.docker.internal:${MOCK_PORT}"
fi

# 3. Start OpenAPI MCP Gateway container with Vercel-style env vars.
docker run -d --name "$NAME" "${NET[@]}" \
  -v "$HERE:/test-config:ro" \
  -e PORT="$SERVER_PORT" \
  -e GATEWAY_CONFIG=/test-config/config.yml \
  -e GATEWAY_PUBLIC_URL="$BASE" \
  -e GATEWAY_UPSTREAM_BASE_URL="$UPSTREAM_URL" \
  -e UPSTREAM_API_KEY="$UPSTREAM_KEY" \
  -e READER_CLIENT_SECRET="$READER_SECRET" \
  -e WRITER_CLIENT_SECRET="$WRITER_SECRET" \
  "$IMAGE" >/dev/null

ready=0
for _ in $(seq 1 40); do
  if curl -sf "$BASE/healthz" >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 0.25
done
if [ "$ready" != 1 ]; then
  echo "Container failed to become ready. Logs:"
  docker logs "$NAME" || true
  exit 1
fi

MCP_HEADERS=(-H 'Content-Type: application/json' -H 'Accept: application/json, text/event-stream')

# 4. Health check and mounted server summary.
check "healthz endpoint" 200 "$BASE/healthz"
python3 - "$BODY_FILE" <<'PY' && pass "healthz lists catalog and dynamic servers" || fail_msg "healthz body mismatch"
import json, sys
d = json.load(open(sys.argv[1]))
assert d["status"] == "ok", d
names = {s["name"] for s in d["servers"]}
assert {"catalog", "dynamic"}.issubset(names), names
PY

# 5. Unauthenticated MCP request is rejected with 401 and RFC 9728 metadata challenge.
check "unauthenticated MCP request rejected" 401 "${MCP_HEADERS[@]}" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"smoke","version":"1.0"}}}' \
  "$BASE/catalog/mcp"
grep -qi '^www-authenticate:.*resource_metadata=' "$HDR_FILE" \
  && pass "401 includes RFC 9728 WWW-Authenticate metadata header" \
  || fail_msg "401 missing resource_metadata header"

# 6. OAuth 2.1 discovery documents advertise configured public URL.
check "OAuth authorization server metadata" 200 "$BASE/.well-known/oauth-authorization-server/catalog"
python3 - "$BODY_FILE" "$BASE" <<'PY' && pass "OAuth metadata advertises public token_endpoint" || fail_msg "OAuth metadata mismatch"
import json, sys
d = json.load(open(sys.argv[1]))
assert d["token_endpoint"].startswith(sys.argv[2]), d
PY

check "OAuth protected resource metadata" 200 "$BASE/.well-known/oauth-protected-resource/catalog/mcp"

# 7. Reject wrong client secret and mint scoped OAuth tokens for reader & writer.
check "rejects wrong OAuth client secret" 401 \
  -X POST "$BASE/catalog/token" \
  -H 'Content-Type: application/x-www-form-urlencoded' \
  -d 'grant_type=client_credentials&client_id=reader&client_secret=wrong-secret&scope=items:read'

check "mints reader OAuth token (items:read)" 200 \
  -X POST "$BASE/catalog/token" \
  -H 'Content-Type: application/x-www-form-urlencoded' \
  -d "grant_type=client_credentials&client_id=reader&client_secret=${READER_SECRET}&scope=items:read"
READER_TOKEN=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["access_token"])' "$BODY_FILE")

check "mints writer OAuth token (items:read items:write)" 200 \
  -X POST "$BASE/catalog/token" \
  -H 'Content-Type: application/x-www-form-urlencoded' \
  -d "grant_type=client_credentials&client_id=writer&client_secret=${WRITER_SECRET}&scope=items:read%20items:write"
WRITER_TOKEN=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["access_token"])' "$BODY_FILE")

# 8. Reader MCP session: initialize -> tools/list sees read tools only, tenant param hidden.
check "reader MCP initialize" 200 "${MCP_HEADERS[@]}" \
  -H "Authorization: Bearer ${READER_TOKEN}" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"reader-agent","version":"1.0"}}}' \
  "$BASE/catalog/mcp"
READER_SID=$(awk 'tolower($1)=="mcp-session-id:"{gsub(/\r/,"",$2); print $2}' "$HDR_FILE")

curl -s -o /dev/null "${MCP_HEADERS[@]}" \
  -H "Authorization: Bearer ${READER_TOKEN}" \
  -H "Mcp-Session-Id: ${READER_SID}" \
  -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  "$BASE/catalog/mcp"

check "reader MCP tools/list" 200 "${MCP_HEADERS[@]}" \
  -H "Authorization: Bearer ${READER_TOKEN}" \
  -H "Mcp-Session-Id: ${READER_SID}" \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
  "$BASE/catalog/mcp"
mcp_eval "$BODY_FILE" '
tools = {t["name"]: t for t in msg["result"]["tools"]}
assert set(tools.keys()) == {"list_items", "get_item"}, tools.keys()
props = tools["list_items"]["inputSchema"].get("properties", {})
assert "tenant" not in props, props
assert "category" in props, props
' && pass "reader sees read tools only and hidden tenant param is omitted" || fail_msg "reader tools/list mismatch"

# 9. Reader calls list_items -> gateway injects pinned tenant=acme, upstream Bearer key, and applies JSONata response shaping.
check "reader calls list_items" 200 "${MCP_HEADERS[@]}" \
  -H "Authorization: Bearer ${READER_TOKEN}" \
  -H "Mcp-Session-Id: ${READER_SID}" \
  -d '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"list_items","arguments":{}}}' \
  "$BASE/catalog/mcp"
mcp_eval "$BODY_FILE" '
res = msg["result"]
assert not res.get("isError"), res
payload = json.loads(res["content"][0]["text"])
assert payload["tenant"] == "acme", payload
assert payload["count"] == 2, payload
assert payload["names"] == ["Edge Router", "Fluid Runner"], payload
' && pass "list_items returns JSONata-shaped acme items only" || fail_msg "list_items response mismatch"

grep -q 'MOCK_API GET /items tenant=acme category= auth=ok -> 200' "$MOCK_LOG" \
  && pass "mock upstream received pinned tenant=acme and shared Bearer credential" \
  || { fail_msg "mock upstream log missing expected GET"; cat "$MOCK_LOG"; }

# 10. Reader is blocked from calling create_item (missing items:write scope).
check "reader blocked from create_item" 200 "${MCP_HEADERS[@]}" \
  -H "Authorization: Bearer ${READER_TOKEN}" \
  -H "Mcp-Session-Id: ${READER_SID}" \
  -d '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"create_item","arguments":{"name":"Unauthorized","category":"compute"}}}' \
  "$BASE/catalog/mcp"
mcp_eval "$BODY_FILE" '
res = msg["result"]
assert res.get("isError") is True, res
text = res["content"][0]["text"]
assert "items:write" in text, text
' && pass "scope enforcement rejects reader create_item (requires items:write)" || fail_msg "scope enforcement mismatch"

# 11. Writer MCP session sees create_item and creates an item upstream.
check "writer MCP initialize" 200 "${MCP_HEADERS[@]}" \
  -H "Authorization: Bearer ${WRITER_TOKEN}" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"writer-agent","version":"1.0"}}}' \
  "$BASE/catalog/mcp"
WRITER_SID=$(awk 'tolower($1)=="mcp-session-id:"{gsub(/\r/,"",$2); print $2}' "$HDR_FILE")

curl -s -o /dev/null "${MCP_HEADERS[@]}" \
  -H "Authorization: Bearer ${WRITER_TOKEN}" \
  -H "Mcp-Session-Id: ${WRITER_SID}" \
  -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  "$BASE/catalog/mcp"

check "writer MCP tools/list" 200 "${MCP_HEADERS[@]}" \
  -H "Authorization: Bearer ${WRITER_TOKEN}" \
  -H "Mcp-Session-Id: ${WRITER_SID}" \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
  "$BASE/catalog/mcp"
mcp_eval "$BODY_FILE" '
names = {t["name"] for t in msg["result"]["tools"]}
assert names == {"list_items", "get_item", "create_item"}, names
' && pass "writer sees read+write tools (delete blocked by policy)" || fail_msg "writer tools/list mismatch"

check "writer calls create_item" 200 "${MCP_HEADERS[@]}" \
  -H "Authorization: Bearer ${WRITER_TOKEN}" \
  -H "Mcp-Session-Id: ${WRITER_SID}" \
  -d '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"create_item","arguments":{"name":"Sandbox VM","category":"compute"}}}' \
  "$BASE/catalog/mcp"
grep -q 'MOCK_API POST /items name=Sandbox VM category=compute auth=ok -> 201' "$MOCK_LOG" \
  && pass "mock upstream created item with shared Bearer credential" \
  || { fail_msg "mock upstream log missing expected POST"; cat "$MOCK_LOG"; }

# 12. Dynamic exposure endpoint exposes 3 meta-tools and searches operations.
check "dynamic MCP initialize" 200 "${MCP_HEADERS[@]}" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"dynamic-agent","version":"1.0"}}}' \
  "$BASE/dynamic/mcp"
DYN_SID=$(awk 'tolower($1)=="mcp-session-id:"{gsub(/\r/,"",$2); print $2}' "$HDR_FILE")

curl -s -o /dev/null "${MCP_HEADERS[@]}" \
  -H "Mcp-Session-Id: ${DYN_SID}" \
  -d '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  "$BASE/dynamic/mcp"

check "dynamic MCP tools/list" 200 "${MCP_HEADERS[@]}" \
  -H "Mcp-Session-Id: ${DYN_SID}" \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
  "$BASE/dynamic/mcp"
mcp_eval "$BODY_FILE" '
names = [t["name"] for t in msg["result"]["tools"]]
assert len(names) == 3, names
' && pass "dynamic endpoint exposes 3 context-efficient meta-tools" || fail_msg "dynamic tools/list mismatch"

# 13. Clean SIGTERM shutdown (Uvicorn is PID 1 via exec).
START_S=$(date +%s)
docker stop -t 10 "$NAME" >/dev/null
EXIT_CODE=$(docker inspect -f '{{.State.ExitCode}}' "$NAME")
END_S=$(date +%s)
ELAPSED=$((END_S - START_S))
if [ "$EXIT_CODE" = "0" ]; then
  pass "clean SIGTERM shutdown (exit 0 in ${ELAPSED}s)"
else
  fail_msg "SIGTERM shutdown exited with code ${EXIT_CODE}"
fi

# 14. Default PORT=80 on read-only rootfs with ephemeral /tmp.
docker run -d --name "$RO_NAME" \
  --read-only \
  --tmpfs /tmp:rw,nosuid,size=64m \
  -p 18080:80 \
  -v "$HERE:/test-config:ro" \
  -e GATEWAY_CONFIG=/test-config/config.yml \
  -e UPSTREAM_API_KEY="$UPSTREAM_KEY" \
  -e READER_CLIENT_SECRET="$READER_SECRET" \
  -e WRITER_CLIENT_SECRET="$WRITER_SECRET" \
  "$IMAGE" >/dev/null

ro_ready=0
for _ in $(seq 1 40); do
  if curl -sf "http://127.0.0.1:18080/healthz" -o "$BODY_FILE" 2>/dev/null; then
    ro_ready=1
    break
  fi
  sleep 0.25
done
if [ "$ro_ready" = 1 ] && grep -q '"status":"ok"' "$BODY_FILE"; then
  pass "default PORT=80 on read-only rootfs (200)"
else
  fail_msg "default PORT=80 on read-only rootfs failed"
  docker logs "$RO_NAME" || true
fi

[ "$fail" = 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
