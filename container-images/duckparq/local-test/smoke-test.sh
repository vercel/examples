#!/usr/bin/env bash
# Smoke-test the duckparq container image against a local stdlib-only mock S3 store.
# No real cloud credentials or external services are used.
# Usage (from this example's folder, after `docker build -t duckparq-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-duckparq-on-vercel}
APP_PORT=${APP_PORT:-8080}
MOCK_PORT=${MOCK_PORT:-9999}
ADMIN_PASSWORD="smoke-test-admin-password"
HERE=$(cd "$(dirname "$0")" && pwd)
BASE="http://127.0.0.1:${APP_PORT}"
TMP_DIR=$(mktemp -d)
COOKIE_JAR="${TMP_DIR}/cookies.txt"

python3 "$HERE/mock_s3.py" "$MOCK_PORT" &
MOCK_PID=$!
NAME="duckparq-smoke-$$"
PORT80_NAME="duckparq-port80-$$"

cleanup() {
  docker rm -f "$NAME" "$PORT80_NAME" >/dev/null 2>&1 || true
  kill "$MOCK_PID" 2>/dev/null || true
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

if [ "$(uname)" = Linux ]; then
  NET=(--network host)
  S3_ENDPOINT="http://127.0.0.1:${MOCK_PORT}"
else
  NET=(-p "${APP_PORT}:${APP_PORT}")
  S3_ENDPOINT="http://host.docker.internal:${MOCK_PORT}"
fi

docker run -d --name "$NAME" "${NET[@]}" \
  -e PORT="$APP_PORT" \
  -e DUCKPARQ_ADMIN_PASSWORD="$ADMIN_PASSWORD" \
  -e DUCKPARQ_FLUSH_INTERVAL="1s" \
  -e DUCKPARQ_S3_ENDPOINT="$S3_ENDPOINT" \
  -e DUCKPARQ_S3_BUCKET="test-telemetry" \
  -e DUCKPARQ_S3_REGION="us-east-1" \
  -e DUCKPARQ_S3_ACCESS_KEY_ID="mock-key" \
  -e DUCKPARQ_S3_SECRET_ACCESS_KEY="mock-secret" \
  -e DUCKPARQ_S3_PREFIX="telemetry" \
  -e DUCKPARQ_S3_FORCE_PATH_STYLE="true" \
  "$IMAGE" >/dev/null

for _ in $(seq 1 40); do
  curl -sf "${BASE}/api/v1/health" >/dev/null && break
  sleep 0.5
done

fail=0
check() { # name, expected HTTP status, curl args...
  local name=$1 want=$2; shift 2
  local got
  got=$(curl -s -o "${TMP_DIR}/body" -w '%{http_code}' "$@")
  if [ "$got" = "$want" ]; then
    echo "PASS  ${name} (${got})"
  else
    echo "FAIL  ${name} (got ${got}, want ${want})"
    cat "${TMP_DIR}/body"; echo
    fail=1
  fi
}

JSON=(-H 'Content-Type: application/json')

# 1. Health & auth enforcement
check "health" 200 "${BASE}/api/v1/health"
check "rejects unauthenticated OTLP ingest" 401 -X POST "${JSON[@]}" -d '{"resourceSpans":[]}' "${BASE}/v1/traces"
check "rejects unauthenticated query" 401 "${BASE}/api/v1/services"

# 2. Admin login and key minting
check "admin login" 200 -c "$COOKIE_JAR" -X POST "${JSON[@]}" \
  -d "{\"password\":\"${ADMIN_PASSWORD}\"}" "${BASE}/api/v1/auth/login"

check "create ingest key" 201 -b "$COOKIE_JAR" -X POST "${JSON[@]}" \
  -d '{"name":"smoke-ingest"}' "${BASE}/api/v1/auth/ingest-keys"
INGEST_KEY=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["token"])' "${TMP_DIR}/body")

check "create read-only MCP agent key" 201 -b "$COOKIE_JAR" -X POST "${JSON[@]}" \
  -d '{"name":"smoke-agent"}' "${BASE}/api/v1/auth/agent-keys"
AGENT_KEY=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["token"])' "${TMP_DIR}/body")

# 3. Datadog API key validation & log intake
check "Datadog API key validation" 200 -H "DD-API-KEY: ${INGEST_KEY}" "${BASE}/api/v1/validate"
check "Datadog log ingest" 202 -X POST -H "DD-API-KEY: ${INGEST_KEY}" "${JSON[@]}" \
  -d '[{"message":"checkout started","service":"smoke-svc","status":"info"}]' "${BASE}/api/v2/logs"

# 4. OTLP trace ingest
TRACE_ID="0102030405060708090a0b0c0d0e0f10"
NOW_NS=$(python3 -c 'import time; print(time.time_ns())')
END_NS=$((NOW_NS + 150000000))
TRACE_PAYLOAD=$(python3 - "$TRACE_ID" "$NOW_NS" "$END_NS" <<'PY'
import json, sys
tid, start, end = sys.argv[1:]
print(json.dumps({
  "resourceSpans": [{
    "resource": {"attributes": [{"key": "service.name", "value": {"stringValue": "smoke-svc"}}]},
    "scopeSpans": [{
      "scope": {"name": "smoke-test", "version": "1.0.0"},
      "spans": [{
        "traceId": tid,
        "spanId": "1112131415161718",
        "name": "GET /checkout",
        "kind": 2,
        "startTimeUnixNano": start,
        "endTimeUnixNano": end,
        "status": {"code": 1}
      }]
    }]
  }]
}))
PY
)
check "OTLP trace ingest" 200 -X POST -H "Authorization: Bearer ${INGEST_KEY}" "${JSON[@]}" \
  -d "$TRACE_PAYLOAD" "${BASE}/v1/traces"

# Wait for the 1s flush interval to commit Parquet to mock S3
sleep 2.5

# 5. Verify Parquet written to mock S3 and queryable via REST + MCP
S3_KEYS=$(curl -sf "http://127.0.0.1:${MOCK_PORT}/_mock/list")
if echo "$S3_KEYS" | grep -q '\.parquet$'; then
  echo "PASS  DuckLake wrote Parquet to S3"
else
  echo "FAIL  no Parquet files found in mock S3"
  echo "$S3_KEYS"
  fail=1
fi

check "query trace with read-only agent key" 200 -H "Authorization: Bearer ${AGENT_KEY}" \
  "${BASE}/api/v1/traces/${TRACE_ID}"
if grep -q 'smoke-svc' "${TMP_DIR}/body"; then
  echo "PASS  queried trace contains smoke-svc"
else
  echo "FAIL  queried trace missing smoke-svc"
  cat "${TMP_DIR}/body"; echo
  fail=1
fi

# 6. Streamable HTTP MCP endpoint
check "MCP initialize with agent key" 200 -X POST \
  -H "Authorization: Bearer ${AGENT_KEY}" \
  -H "Accept: application/json, text/event-stream" \
  "${JSON[@]}" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"smoke","version":"1.0"}}}' \
  "${BASE}/mcp"

# 7. Web UI
check "web UI" 200 "${BASE}/"

# 8. Clean SIGTERM shutdown (flushes buffer and exits cleanly)
if docker stop -t 10 "$NAME" >/dev/null 2>&1; then
  EXIT_CODE=$(docker inspect -f '{{.State.ExitCode}}' "$NAME")
  if [ "$EXIT_CODE" = "0" ]; then
    echo "PASS  clean SIGTERM shutdown (exit 0)"
  else
    echo "FAIL  SIGTERM shutdown exited with code ${EXIT_CODE}"
    fail=1
  fi
else
  echo "FAIL  docker stop failed"
  fail=1
fi

# 9. Default PORT=80 check (without overriding PORT)
docker run -d --name "$PORT80_NAME" -p 18080:80 "$IMAGE" >/dev/null
ok80=0
for _ in $(seq 1 30); do
  if curl -sf "http://127.0.0.1:18080/api/v1/health" >/dev/null; then
    ok80=1
    break
  fi
  sleep 0.5
done
if [ "$ok80" = "1" ]; then
  echo "PASS  default PORT=80 health (200)"
else
  echo "FAIL  default PORT=80 did not become healthy"
  fail=1
fi

[ "$fail" = 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
