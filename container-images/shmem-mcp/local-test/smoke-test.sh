#!/usr/bin/env bash
set -euo pipefail

IMAGE="${IMAGE:-shmem-mcp-on-vercel}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

MOCK_PORT="${MOCK_PORT:-19001}"
APP_PORT="${APP_PORT:-18705}"
PORT80_HOST="${PORT80_HOST:-18080}"
MOCK_API_KEY="sk-mock-provider-key-999"
ALICE_TOKEN="sk-alice-smoke-test-token"
BOB_TOKEN="sk-bob-smoke-test-token"

CONTAINER_MAIN="shmem-mcp-smoke-main-$$"
CONTAINER_P80="shmem-mcp-smoke-p80-$$"
MOCK_PID=""
FAILURES=0

pass() { printf "PASS  %s\n" "$1"; }
fail() { printf "FAIL  %s\n" "$1"; FAILURES=$((FAILURES + 1)); }

cleanup() {
  docker rm -f "$CONTAINER_MAIN" "$CONTAINER_P80" >/dev/null 2>&1 || true
  if [[ -n "$MOCK_PID" ]]; then
    kill "$MOCK_PID" >/dev/null 2>&1 || true
    wait "$MOCK_PID" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

# 1. Fail-closed startup check when no auth env var is configured
set +e
no_auth_out="$(docker run --rm "$IMAGE" 2>&1)"
no_auth_rc=$?
set -e
if [[ "$no_auth_rc" -ne 0 ]] && [[ "$no_auth_out" == *"authentication required"* ]]; then
  pass "rejects startup without auth configuration (exit $no_auth_rc)"
else
  fail "expected non-zero exit without auth (rc=$no_auth_rc, out=$no_auth_out)"
fi

# Start stdlib-only mock OpenAI server on host
MOCK_PORT="$MOCK_PORT" MOCK_API_KEY="$MOCK_API_KEY" python3 "$SCRIPT_DIR/mock_openai.py" >/tmp/shmem-mock-openai.log 2>&1 &
MOCK_PID=$!

for _ in $(seq 1 30); do
  if curl -fsS "http://127.0.0.1:${MOCK_PORT}/__health" >/dev/null 2>&1; then
    break
  fi
  sleep 0.2
done

# Detect host address reachable from Docker containers
HOST_ADDR="host.docker.internal"
DOCKER_HOST_FLAG=(--add-host=host.docker.internal:host-gateway)

KEYS_JSON="$(cat <<EOF
{"keys":{"${ALICE_TOKEN}":{"user":"alice@acme","agent":"claude-code","root":"/tmp/shmem/users/alice"},"${BOB_TOKEN}":{"user":"bob@acme","agent":"codex","root":"/tmp/shmem/users/bob"}}}
EOF
)"

# 2. Start container on read-only rootfs with multi-user keys.json and mock OpenAI endpoint
docker run -d \
  --name "$CONTAINER_MAIN" \
  --read-only \
  --tmpfs /tmp:rw,noexec,nosuid,size=64m \
  "${DOCKER_HOST_FLAG[@]}" \
  -p "127.0.0.1:${APP_PORT}:8080" \
  -e "PORT=8080" \
  -e "SHMEM_KEYS_JSON=${KEYS_JSON}" \
  -e "SHMEM_PROVIDER=openai" \
  -e "SHMEM_OPENAI_BASE_URL=http://${HOST_ADDR}:${MOCK_PORT}/v1" \
  -e "OPENAI_API_KEY=${MOCK_API_KEY}" \
  -e "SHMEM_MODEL=mock-qa-model" \
  "$IMAGE" >/dev/null

# Wait for /ready
ready_ok=0
for _ in $(seq 1 50); do
  if curl -fsS "http://127.0.0.1:${APP_PORT}/ready" >/dev/null 2>&1; then
    ready_ok=1
    break
  fi
  sleep 0.2
done
if [[ "$ready_ok" -ne 1 ]]; then
  echo "--- container logs ---"
  docker logs "$CONTAINER_MAIN" || true
  fail "container failed to become ready"
  exit 1
fi

# 3. Health and readiness endpoints (unauthenticated)
health_code="$(curl -sS -o /tmp/shmem-health.json -w '%{http_code}' "http://127.0.0.1:${APP_PORT}/health")"
if [[ "$health_code" == "200" ]] && grep -q '"status":"ok"' /tmp/shmem-health.json && grep -q '"version":"0.3.48"' /tmp/shmem-health.json; then
  pass "GET /health (200, v0.3.48)"
else
  fail "GET /health expected 200 ok v0.3.48 (got $health_code: $(cat /tmp/shmem-health.json))"
fi

ready_code="$(curl -sS -o /tmp/shmem-ready.json -w '%{http_code}' "http://127.0.0.1:${APP_PORT}/ready")"
if [[ "$ready_code" == "200" ]] && grep -q '"status":"ready"' /tmp/shmem-ready.json; then
  pass "GET /ready (200)"
else
  fail "GET /ready expected 200 ready (got $ready_code: $(cat /tmp/shmem-ready.json))"
fi

# 4. Rejects missing and invalid bearer tokens
unauth_code="$(curl -sS -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:${APP_PORT}/mcp" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"smoke","version":"1.0"}}}')"
if [[ "$unauth_code" == "401" ]]; then
  pass "rejects unauthenticated MCP request (401)"
else
  fail "expected 401 for unauthenticated MCP request (got $unauth_code)"
fi

bad_code="$(curl -sS -o /dev/null -w '%{http_code}' -X POST "http://127.0.0.1:${APP_PORT}/mcp" \
  -H "Authorization: Bearer sk-wrong-token" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"smoke","version":"1.0"}}}')"
if [[ "$bad_code" == "401" ]]; then
  pass "rejects invalid bearer token (401)"
else
  fail "expected 401 for invalid bearer token (got $bad_code)"
fi

mcp_call() {
  local token="$1"
  local session_id="$2"
  local body="$3"
  local out_file="$4"
  local hdr_file="$5"
  local args=(
    -sS -D "$hdr_file" -o "$out_file" -w '%{http_code}'
    -X POST "http://127.0.0.1:${APP_PORT}/mcp"
    -H "Authorization: Bearer ${token}"
    -H "Content-Type: application/json"
    -H "Accept: application/json, text/event-stream"
  )
  if [[ -n "$session_id" ]]; then
    args+=(-H "Mcp-Session-Id: ${session_id}")
  fi
  args+=(-d "$body")
  curl "${args[@]}"
}

# 5. Alice MCP initialize
alice_init_code="$(mcp_call "$ALICE_TOKEN" "" \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"smoke-alice","version":"1.0"}}}' \
  /tmp/alice-init.json /tmp/alice-init.hdr)"
ALICE_SESSION="$(awk 'tolower($1)=="mcp-session-id:" {gsub("\r",""); print $2}' /tmp/alice-init.hdr)"
if [[ "$alice_init_code" == "200" ]] && [[ -n "$ALICE_SESSION" ]]; then
  pass "Alice MCP initialize (200)"
else
  fail "Alice MCP initialize failed (code=$alice_init_code session=$ALICE_SESSION body=$(cat /tmp/alice-init.json))"
fi

# Send initialized notification
mcp_call "$ALICE_TOKEN" "$ALICE_SESSION" \
  '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
  /tmp/alice-notif.json /tmp/alice-notif.hdr >/dev/null

# 6. Alice tools/list
alice_tools_code="$(mcp_call "$ALICE_TOKEN" "$ALICE_SESSION" \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
  /tmp/alice-tools.json /tmp/alice-tools.hdr)"
if [[ "$alice_tools_code" == "200" ]] && python3 -c '
import json, sys
d = json.load(open("/tmp/alice-tools.json"))
names = {t["name"] for t in d.get("result", {}).get("tools", [])}
needed = {"add_memory", "recall_memory", "ask_memory", "delete_memory"}
assert needed.issubset(names), f"missing {needed - names}"
' 2>/dev/null; then
  pass "Alice tools/list exposes memory tools (200)"
else
  fail "Alice tools/list failed (code=$alice_tools_code body=$(cat /tmp/alice-tools.json))"
fi

# 7. Alice add_memory
alice_add_code="$(mcp_call "$ALICE_TOKEN" "$ALICE_SESSION" \
  '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"add_memory","arguments":{"content":"Auth decision: switched the API from server-side sessions to stateless JWTs with httpOnly refresh cookies so it can scale horizontally.","project":"payments"}}}' \
  /tmp/alice-add.json /tmp/alice-add.hdr)"
if [[ "$alice_add_code" == "200" ]] && python3 -c '
import json
d = json.load(open("/tmp/alice-add.json"))
assert "error" not in d, d
assert not d.get("result", {}).get("isError", False), d
' 2>/dev/null; then
  pass "Alice add_memory stores fact (200)"
else
  fail "Alice add_memory failed (code=$alice_add_code body=$(cat /tmp/alice-add.json))"
fi

# 8. Alice recall_memory retrieves stored fact
alice_recall_code="$(mcp_call "$ALICE_TOKEN" "$ALICE_SESSION" \
  '{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"recall_memory","arguments":{"query":"stateless JWTs httpOnly","project":"payments"}}}' \
  /tmp/alice-recall.json /tmp/alice-recall.hdr)"
if [[ "$alice_recall_code" == "200" ]] && grep -q "stateless JWTs" /tmp/alice-recall.json && grep -q "httpOnly refresh cookies" /tmp/alice-recall.json; then
  pass "Alice recall_memory retrieves stored fact (200)"
else
  fail "Alice recall_memory failed (code=$alice_recall_code body=$(cat /tmp/alice-recall.json))"
fi

# 9. Bob MCP session is isolated from Alice's private memories
bob_init_code="$(mcp_call "$BOB_TOKEN" "" \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"smoke-bob","version":"1.0"}}}' \
  /tmp/bob-init.json /tmp/bob-init.hdr)"
BOB_SESSION="$(awk 'tolower($1)=="mcp-session-id:" {gsub("\r",""); print $2}' /tmp/bob-init.hdr)"
mcp_call "$BOB_TOKEN" "$BOB_SESSION" '{"jsonrpc":"2.0","method":"notifications/initialized"}' /tmp/bob-notif.json /tmp/bob-notif.hdr >/dev/null
bob_recall_code="$(mcp_call "$BOB_TOKEN" "$BOB_SESSION" \
  '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"recall_memory","arguments":{"query":"stateless JWTs httpOnly","project":"payments"}}}' \
  /tmp/bob-recall.json /tmp/bob-recall.hdr)"
if [[ "$bob_init_code" == "200" ]] && [[ "$bob_recall_code" == "200" ]] && ! grep -q "httpOnly refresh cookies" /tmp/bob-recall.json; then
  pass "per-user isolation hides Alice's facts from Bob (200)"
else
  fail "per-user isolation failed (bob_code=$bob_recall_code body=$(cat /tmp/bob-recall.json))"
fi

# 10. Alice ask_memory synthesizes grounded answer via mock OpenAI upstream
alice_ask_code="$(mcp_call "$ALICE_TOKEN" "$ALICE_SESSION" \
  '{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"ask_memory","arguments":{"question":"Why did we switch from sessions to JWTs?","project":"payments"}}}' \
  /tmp/alice-ask.json /tmp/alice-ask.hdr)"
if [[ "$alice_ask_code" == "200" ]] && python3 -c '
import json
d = json.load(open("/tmp/alice-ask.json"))
assert "error" not in d, d
assert not d.get("result", {}).get("isError", False), d
text = " ".join(c.get("text", "") for c in d.get("result", {}).get("content", []))
assert "JWT" in text, text
' 2>/dev/null; then
  pass "Alice ask_memory synthesizes answer via OpenAI-compatible upstream (200)"
else
  fail "Alice ask_memory failed (code=$alice_ask_code body=$(cat /tmp/alice-ask.json))"
fi

# 11. Verify mock upstream received provider API key, never client bearer token
curl -fsS "http://127.0.0.1:${MOCK_PORT}/__requests" -o /tmp/mock-reqs.json
if EXPECTED="$MOCK_API_KEY" python3 -c '
import json, os
d = json.load(open("/tmp/mock-reqs.json"))
assert d["count"] >= 1, d
for r in d["requests"]:
    assert r["auth"] == "Bearer " + os.environ["EXPECTED"], r
    assert r["model"] == "mock-qa-model", r
' 2>/dev/null; then
  pass "upstream received provider API key only (never client token)"
else
  fail "mock upstream request check failed ($(cat /tmp/mock-reqs.json))"
fi

# 12. Clean SIGTERM shutdown
stop_start=$(date +%s)
docker stop -t 10 "$CONTAINER_MAIN" >/dev/null
stop_end=$(date +%s)
exit_code="$(docker inspect "$CONTAINER_MAIN" --format '{{.State.ExitCode}}')"
stop_elapsed=$((stop_end - stop_start))
if [[ "$exit_code" == "0" ]]; then
  pass "clean SIGTERM shutdown (exit 0 in ${stop_elapsed}s)"
else
  fail "expected exit 0 on SIGTERM (got exit $exit_code in ${stop_elapsed}s)"
fi
docker rm -f "$CONTAINER_MAIN" >/dev/null 2>&1 || true

# 13. Default PORT=80 with single SHMEM_CLIENT_TOKEN on read-only rootfs
docker run -d \
  --name "$CONTAINER_P80" \
  --read-only \
  --tmpfs /tmp:rw,noexec,nosuid,size=32m \
  -p "127.0.0.1:${PORT80_HOST}:80" \
  -e "SHMEM_CLIENT_TOKEN=${ALICE_TOKEN}" \
  "$IMAGE" >/dev/null

p80_ready=0
for _ in $(seq 1 40); do
  if curl -fsS "http://127.0.0.1:${PORT80_HOST}/ready" >/dev/null 2>&1; then
    p80_ready=1
    break
  fi
  sleep 0.2
done
p80_code="$(curl -sS -o /dev/null -w '%{http_code}' "http://127.0.0.1:${PORT80_HOST}/health" || true)"
if [[ "$p80_ready" -eq 1 ]] && [[ "$p80_code" == "200" ]]; then
  pass "default PORT=80 with SHMEM_CLIENT_TOKEN on read-only rootfs (200)"
else
  echo "--- port 80 logs ---"
  docker logs "$CONTAINER_P80" || true
  fail "default PORT=80 failed (ready=$p80_ready code=$p80_code)"
fi

if [[ "$FAILURES" -ne 0 ]]; then
  echo "${FAILURES} check(s) failed."
  exit 1
fi
echo "All checks passed."
