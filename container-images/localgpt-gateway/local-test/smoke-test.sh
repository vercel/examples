#!/usr/bin/env bash
# Smoke-test the localGPT gateway container image against a fake OpenAI-compatible upstream.
# Usage (from this example's folder, after `docker build -t localgpt-gateway-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-localgpt-gateway-on-vercel}
GATEWAY_PORT=${GATEWAY_PORT:-8080}
MOCK_PORT=${MOCK_PORT:-9999}
CLIENT_KEY=lgd_test_client_key
UPSTREAM_KEY=sk-mock-upstream
HERE=$(cd "$(dirname "$0")" && pwd)
BASE=http://localhost:$GATEWAY_PORT
BODY_FILE=$(mktemp)

python3 "$HERE/mock_openai.py" "$MOCK_PORT" &
MOCK_PID=$!
NAME=localgpt-smoke-$$
cleanup() {
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  kill "$MOCK_PID" 2>/dev/null || true
  rm -f "$BODY_FILE"
}
trap cleanup EXIT

# Linux: share host network. macOS/Windows: reach host via host.docker.internal.
if [ "$(uname)" = Linux ]; then
  NET=(--network host)
  UPSTREAM=http://127.0.0.1:$MOCK_PORT/v1
else
  NET=(-p "$GATEWAY_PORT:$GATEWAY_PORT")
  UPSTREAM=http://host.docker.internal:$MOCK_PORT/v1
fi

docker run -d --name "$NAME" "${NET[@]}" \
  -e PORT="$GATEWAY_PORT" \
  -e UPSTREAM_URL="$UPSTREAM" \
  -e UPSTREAM_API_KEY="$UPSTREAM_KEY" \
  -e LOCALGPT_CLIENT_KEYS="$CLIENT_KEY" \
  -e LOCALGPT_UPSTREAM_LABEL="Mock OpenAI" \
  "$IMAGE" >/dev/null

for _ in $(seq 1 30); do
  curl -sf "$BASE/localgpt/health" >/dev/null && break
  sleep 0.25
done

fail=0
check() { # name, expected HTTP status, curl args...
  local name=$1 want=$2
  shift 2
  local got
  got=$(curl -s -o "$BODY_FILE" -w '%{http_code}' "$@")
  if [ "$got" = "$want" ]; then
    echo "PASS  $name ($got)"
  else
    echo "FAIL  $name (got $got, want $want)"
    cat "$BODY_FILE"
    echo
    fail=1
  fi
}
JSON=(-H 'content-type: application/json')

check "health"                        200 "$BASE/localgpt/health"
check "rejects missing client key"    401 "$BASE/v1/models"
check "rejects invalid client key"    401 -H "Authorization: Bearer wrong-key" "$BASE/v1/models"
check "gateway info"                  200 -H "Authorization: Bearer $CLIENT_KEY" "$BASE/localgpt/info"
check "blocks unlisted route"         404 -H "Authorization: Bearer $CLIENT_KEY" "$BASE/v1/files"
check "lists models (key isolated)"   200 -H "Authorization: Bearer $CLIENT_KEY" "$BASE/v1/models"
grep -q '"mock-llm"' "$BODY_FILE" && echo "PASS  models payload includes mock-llm" || { echo "FAIL  models payload missing mock-llm"; fail=1; }
check "chat completion"               200 -H "Authorization: Bearer $CLIENT_KEY" "${JSON[@]}" \
  -d '{"model":"mock-llm","messages":[{"role":"user","content":"hi"}]}' "$BASE/v1/chat/completions"
grep -q 'Hello from the mock upstream' "$BODY_FILE" && echo "PASS  chat completion text" || { echo "FAIL  unexpected chat completion body"; fail=1; }
check "streaming chat completion"     200 -H "Authorization: Bearer $CLIENT_KEY" "${JSON[@]}" \
  -d '{"model":"mock-llm","stream":true,"messages":[{"role":"user","content":"hi"}]}' "$BASE/v1/chat/completions"
grep -q '\[DONE\]' "$BODY_FILE" && echo "PASS  stream ends with [DONE]" || { echo "FAIL  stream did not end with [DONE]"; fail=1; }

[ "$fail" = 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
