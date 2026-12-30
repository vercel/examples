#!/usr/bin/env bash
# Smoke-test the Kinference gatewayd image against a local mock OpenAI + Anthropic upstream.
# No real API keys are used.
# Usage (from this example's folder, after `docker build -t kinference-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-kinference-on-vercel}
GATEWAY_PORT=${GATEWAY_PORT:-8080}
MOCK_PORT=${MOCK_PORT:-9999}
CLIENT_KEY=test-client-key
HERE=$(cd "$(dirname "$0")" && pwd)
BASE=http://127.0.0.1:$GATEWAY_PORT
MOCK_LOG=/tmp/kinference-mock-$$.log
BODY_FILE=/tmp/kinference-smoke-body-$$

python3 "$HERE/mock_upstreams.py" "$MOCK_PORT" >"$MOCK_LOG" 2>&1 &
MOCK_PID=$!
NAME=kinference-smoke-$$
PORT80_NAME=kinference-port80-$$
cleanup() {
  docker rm -f "$NAME" "$PORT80_NAME" >/dev/null 2>&1 || true
  kill "$MOCK_PID" 2>/dev/null || true
  rm -f "$MOCK_LOG" "$BODY_FILE"
}
trap cleanup EXIT

if [ "$(uname)" = Linux ]; then
  NET=(--network host)
  UPSTREAM_HOST=127.0.0.1
else
  NET=(-p "$GATEWAY_PORT:$GATEWAY_PORT")
  UPSTREAM_HOST=host.docker.internal
fi

docker run -d --name "$NAME" "${NET[@]}" \
  -e PORT="$GATEWAY_PORT" \
  -e KINFERENCE_CLIENT_KEY="$CLIENT_KEY" \
  -e OPENAI_API_KEY=sk-mock-openai \
  -e OPENAI_UPSTREAM_HOST="$UPSTREAM_HOST" \
  -e OPENAI_UPSTREAM_PORT="$MOCK_PORT" \
  -e OPENAI_UPSTREAM_TLS=false \
  -e ANTHROPIC_API_KEY=sk-ant-mock-upstream \
  -e ANTHROPIC_UPSTREAM_HOST="$UPSTREAM_HOST" \
  -e ANTHROPIC_UPSTREAM_PORT="$MOCK_PORT" \
  -e ANTHROPIC_UPSTREAM_TLS=false \
  "$IMAGE" >/dev/null

for _ in $(seq 1 30); do
  curl -sf "$BASE/healthz/ready" >/dev/null && break
  sleep 0.25
done

fail=0
check() { # name, expected HTTP status, curl args...
  local name=$1 want=$2; shift 2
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

check "healthz readiness"            200 "$BASE/healthz/ready"
check "rejects missing client key"   404 "$BASE/v1/models"
check "rejects wrong client key"     404 -H "Authorization: Bearer wrong-key" "$BASE/v1/models"
check "rejects unauthenticated metrics" 404 "$BASE/metrics"
check "OpenMetrics endpoint"         200 -H "Authorization: Bearer $CLIENT_KEY" "$BASE/metrics"
grep -q 'gateway_' "$BODY_FILE" && echo "PASS  metrics exposes gateway_* series" || { echo "FAIL  metrics missing gateway_* series"; fail=1; }

check "OpenAI list models"           200 -H "Authorization: Bearer $CLIENT_KEY" "$BASE/v1/models"
check "OpenAI chat completion"       200 -H "Authorization: Bearer $CLIENT_KEY" "${JSON[@]}" \
  -d '{"model":"gpt-mock","messages":[{"role":"user","content":"hi"}]}' "$BASE/v1/chat/completions"
grep -q 'Hello from the mock upstream' "$BODY_FILE" && echo "PASS  OpenAI completion body" || { echo "FAIL  OpenAI completion body mismatch"; fail=1; }

check "OpenAI SSE streaming"         200 -H "Authorization: Bearer $CLIENT_KEY" "${JSON[@]}" \
  -d '{"model":"gpt-mock","stream":true,"messages":[{"role":"user","content":"hi"}]}' "$BASE/v1/chat/completions"
grep -q '\[DONE\]' "$BODY_FILE" && echo "PASS  stream ends with [DONE]" || { echo "FAIL  stream did not end with [DONE]"; fail=1; }

check "OpenAI Responses API"         200 -H "Authorization: Bearer $CLIENT_KEY" "${JSON[@]}" \
  -d '{"model":"gpt-mock","input":"hi"}' "$BASE/v1/responses"

check "Anthropic Messages API"       200 -H "x-api-key: $CLIENT_KEY" -H 'anthropic-version: 2023-06-01' "${JSON[@]}" \
  -d '{"model":"claude-mock","max_tokens":64,"messages":[{"role":"user","content":"hi"}]}' "$BASE/v1/messages"
grep -q '"type": "message"' "$BODY_FILE" && echo "PASS  Anthropic response body" || { echo "FAIL  Anthropic response body mismatch"; fail=1; }

if grep -q "$CLIENT_KEY" "$MOCK_LOG"; then
  echo "FAIL  client key leaked to upstream"
  fail=1
else
  echo "PASS  client key never sent to upstream"
fi

# Verify startup guard refuses to boot without KINFERENCE_CLIENT_KEY.
if docker run --rm -e OPENAI_API_KEY=sk-mock-openai "$IMAGE" >/dev/null 2>&1; then
  echo "FAIL  refuses start without KINFERENCE_CLIENT_KEY"
  fail=1
else
  echo "PASS  refuses start without KINFERENCE_CLIENT_KEY"
fi

# Verify default PORT=80 as non-root user and clean SIGTERM shutdown.
docker run -d --name "$PORT80_NAME" -p 18080:80 \
  -e KINFERENCE_CLIENT_KEY="$CLIENT_KEY" \
  -e OPENAI_API_KEY=sk-mock-openai \
  "$IMAGE" >/dev/null
for _ in $(seq 1 30); do
  curl -sf http://127.0.0.1:18080/healthz/ready >/dev/null && break
  sleep 0.25
done
check "default PORT=80 as non-root"  200 http://127.0.0.1:18080/healthz/ready

STOP_START=$(date +%s%3N)
docker stop -t 10 "$PORT80_NAME" >/dev/null
STOP_END=$(date +%s%3N)
EXIT_CODE=$(docker inspect -f '{{.State.ExitCode}}' "$PORT80_NAME")
STOP_MS=$((STOP_END - STOP_START))
if [ "$EXIT_CODE" = "0" ]; then
  echo "PASS  clean SIGTERM shutdown (exit 0 in ${STOP_MS}ms)"
else
  echo "FAIL  SIGTERM shutdown exit code $EXIT_CODE (${STOP_MS}ms)"
  fail=1
fi

echo
echo "--- Upstream mock log ---"
cat "$MOCK_LOG"
echo "-------------------------"

[ "$fail" = 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
