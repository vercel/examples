#!/usr/bin/env bash
# Smoke-test the OpenSpans container image against a stdlib-only mock OTLP collector.
# Usage (from this example's folder, after `docker build -t openspans-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-openspans-on-vercel}
ROUTER_PORT=${ROUTER_PORT:-4318}
MOCK_PORT=${MOCK_PORT:-9999}
INGEST_KEY=openspans_test_key_0123456789abcdef
HERE=$(cd "$(dirname "$0")" && pwd)
BASE=http://localhost:$ROUTER_PORT
MOCK_BASE=http://127.0.0.1:$MOCK_PORT
BODY_FILE=$(mktemp)

python3 "$HERE/mock_collector.py" "$MOCK_PORT" &
MOCK_PID=$!
NAME_MAIN=openspans-smoke-main-$$
NAME_FAIL=openspans-smoke-fail-$$
NAME_PII=openspans-smoke-pii-$$

cleanup() {
  docker rm -f "$NAME_MAIN" "$NAME_FAIL" "$NAME_PII" >/dev/null 2>&1 || true
  kill "$MOCK_PID" 2>/dev/null || true
  rm -f "$BODY_FILE"
}
trap cleanup EXIT

# Linux: share host network. macOS/Windows: reach host via host.docker.internal.
if [ "$(uname)" = Linux ]; then
  NET=(--network host)
  COLLECTOR_HOST="http://127.0.0.1:$MOCK_PORT"
else
  NET=(-p "$ROUTER_PORT:$ROUTER_PORT")
  COLLECTOR_HOST="http://host.docker.internal:$MOCK_PORT"
fi

wait_ready() {
  for _ in $(seq 1 40); do
    code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/" 2>/dev/null || true)
    [ "$code" = "404" ] && return 0
    sleep 0.25
  done
  echo "FAIL  router did not start listening on $BASE"
  return 1
}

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
AUTH=(-H "Authorization: Bearer $INGEST_KEY")

# --- Phase 1: Quick-start fan-out (two OTLP destinations + logs + LiteLLM JSON ingest) ---
docker run -d --name "$NAME_MAIN" "${NET[@]}" \
  -e PORT="$ROUTER_PORT" \
  -e OPENSPANS_KEY="$INGEST_KEY" \
  -e OPENSPANS_DESTINATIONS="primary=${COLLECTOR_HOST}/primary/v1/traces,archive=${COLLECTOR_HOST}/archive/v1/traces" \
  -e OPENSPANS_ACK_MODE="delivered" \
  -e OPENSPANS_ACK_TIMEOUT="5s" \
  "$IMAGE" >/dev/null

wait_ready

check "unknown route returns 404"           404 "$BASE/"
check "rejects missing bearer key"          401 "${JSON[@]}" -d '{"resourceSpans":[]}' "$BASE/v1/traces"
check "rejects invalid bearer key"          401 -H "Authorization: Bearer wrong-key-0123456789" "${JSON[@]}" -d '{"resourceSpans":[]}' "$BASE/v1/traces"
check "empty OTLP trace probe"              200 "${AUTH[@]}" "${JSON[@]}" -d '{"resourceSpans":[]}' "$BASE/v1/traces"

TRACE_PAYLOAD='{
  "resourceSpans": [{
    "resource": {"attributes": [{"key": "service.name", "value": {"stringValue": "demo-agent"}}]},
    "scopeSpans": [{
      "spans": [{
        "traceId": "0102030405060708090a0b0c0d0e0f10",
        "spanId": "0102030405060708",
        "name": "chat gpt-5",
        "kind": 3,
        "startTimeUnixNano": "1797527000000000000",
        "endTimeUnixNano": "1797527001000000000",
        "attributes": [
          {"key": "gen_ai.operation.name", "value": {"stringValue": "chat"}},
          {"key": "gen_ai.request.model", "value": {"stringValue": "gpt-5"}}
        ]
      }]
    }]
  }]
}'

check "OTLP trace fan-out to 2 destinations" 200 "${AUTH[@]}" "${JSON[@]}" -d "$TRACE_PAYLOAD" "$BASE/v1/traces"

LITELLM_PAYLOAD='{
  "id": "chatcmpl-smoke-1",
  "model": "claude-sonnet-5",
  "custom_llm_provider": "anthropic",
  "startTime": 1797527000.0,
  "endTime": 1797527001.2,
  "prompt_tokens": 42,
  "completion_tokens": 18,
  "messages": [{"role": "user", "content": "summarize this PR"}],
  "response": {"choices": [{"message": {"role": "assistant", "content": "Done."}}]}
}'

check "LiteLLM JSON log ingest -> GenAI span" 200 "${AUTH[@]}" "${JSON[@]}" -d "$LITELLM_PAYLOAD" "$BASE/ingest/litellm"

LOG_PAYLOAD='{
  "resourceLogs": [{
    "resource": {"attributes": [{"key": "service.name", "value": {"stringValue": "demo-agent"}}]},
    "scopeLogs": [{
      "logRecords": [{
        "timeUnixNano": "1797527002000000000",
        "body": {"stringValue": "agent tool invocation completed"}
      }]
    }]
  }]
}'

check "OTLP logs delivery" 200 "${AUTH[@]}" "${JSON[@]}" -d "$LOG_PAYLOAD" "$BASE/v1/logs"

# Give async log delivery a brief moment before checking collector stats.
sleep 0.5
STATS=$(curl -sf "$MOCK_BASE/stats")
python3 - "$STATS" << 'PY' || fail=1
import json, sys
stats = json.loads(sys.argv[1])
checks = [
    ("primary received traces (OTLP + LiteLLM)", stats.get("/primary/v1/traces", {}).get("count", 0) >= 2),
    ("archive received traces (OTLP + LiteLLM)", stats.get("/archive/v1/traces", {}).get("count", 0) >= 2),
    ("primary received OTLP logs", stats.get("/primary/v1/logs", {}).get("count", 0) >= 1),
    ("archive received OTLP logs", stats.get("/archive/v1/logs", {}).get("count", 0) >= 1),
]
bad = 0
for label, ok in checks:
    print(f"{'PASS' if ok else 'FAIL'}  {label}")
    if not ok:
        bad = 1
if bad:
    print("Stats:", json.dumps(stats, indent=2))
sys.exit(bad)
PY

docker rm -f "$NAME_MAIN" >/dev/null

# --- Phase 2: ack=delivered returns 503 when a required destination fails ---
curl -sf -X POST "$MOCK_BASE/reset" >/dev/null
docker run -d --name "$NAME_FAIL" "${NET[@]}" \
  -e PORT="$ROUTER_PORT" \
  -e OPENSPANS_KEY="$INGEST_KEY" \
  -e OPENSPANS_DESTINATIONS="failing=${COLLECTOR_HOST}/failing/v1/traces" \
  -e OPENSPANS_ACK_MODE="delivered" \
  -e OPENSPANS_ACK_TIMEOUT="2s" \
  "$IMAGE" >/dev/null

wait_ready
check "ack=delivered returns 503 on failing destination" 503 "${AUTH[@]}" "${JSON[@]}" -d "$TRACE_PAYLOAD" "$BASE/v1/traces"
docker rm -f "$NAME_FAIL" >/dev/null

# --- Phase 3: Custom YAML config with PII redaction ---
curl -sf -X POST "$MOCK_BASE/reset" >/dev/null
PII_YAML=$(cat <<EOF
server:
  otlp_http: "0.0.0.0:\${env:PORT}"
  otlp_grpc: "127.0.0.1:14317"
  admin: "127.0.0.1:18888"
  metrics: "127.0.0.1:19464"
shutdown:
  grace: "0s"
  drain: "15s"
ingest:
  ack:
    mode: delivered
    timeout: "5s"
destinations:
  redacted:
    preset: otel_collector
    url: "${COLLECTOR_HOST}/redacted/v1/traces"
    encoding: json
    required: true
    allow_private: true
transforms:
  strip_pii:
    redact:
      patterns: [email, api_key]
      with: mask
routing:
  routes:
    - name: redact-all
      when: {}
      transforms: [strip_pii]
      to: [redacted]
EOF
)

docker run -d --name "$NAME_PII" "${NET[@]}" \
  -e PORT="$ROUTER_PORT" \
  -e OPENSPANS_KEY="$INGEST_KEY" \
  -e OPENSPANS_CONFIG_YAML="$PII_YAML" \
  "$IMAGE" >/dev/null

wait_ready

PII_PAYLOAD='{
  "resourceSpans": [{
    "resource": {"attributes": [{"key": "service.name", "value": {"stringValue": "demo-agent"}}]},
    "scopeSpans": [{
      "spans": [{
        "traceId": "1112131415161718191a1b1c1d1e1f20",
        "spanId": "1112131415161718",
        "name": "chat pii-test",
        "kind": 3,
        "startTimeUnixNano": "1797527003000000000",
        "endTimeUnixNano": "1797527004000000000",
        "attributes": [
          {"key": "gen_ai.input.messages", "value": {"stringValue": "Contact alice@example.com with key sk-proj-abcdefghijklmnopqrstuvwxyz123456"}}
        ]
      }]
    }]
  }]
}'

check "PII redaction via OPENSPANS_CONFIG_YAML" 200 "${AUTH[@]}" "${JSON[@]}" -d "$PII_PAYLOAD" "$BASE/v1/traces"

STATS=$(curl -sf "$MOCK_BASE/stats")
python3 - "$STATS" << 'PY' || fail=1
import json, sys
stats = json.loads(sys.argv[1])
bodies = stats.get("/redacted/v1/traces", {}).get("bodies", [])
joined = "\n".join(bodies)
ok_received = len(bodies) >= 1
ok_email = "alice@example.com" not in joined
ok_key = "sk-proj-abcdefghijklmnopqrstuvwxyz123456" not in joined
for label, ok in [
    ("redacted collector received span", ok_received),
    ("email address redacted before delivery", ok_email),
    ("API key redacted before delivery", ok_key),
]:
    print(f"{'PASS' if ok else 'FAIL'}  {label}")
if not (ok_received and ok_email and ok_key):
    print("Captured body:", joined)
    sys.exit(1)
PY

[ "$fail" = 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
