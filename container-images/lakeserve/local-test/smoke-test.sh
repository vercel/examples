#!/usr/bin/env bash
# Smoke-test the Contrast Lakeserve container image locally against a stdlib-only HTTP data mock.
# Usage (from this example's folder, after `docker build -t lakeserve-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-lakeserve-on-vercel}
APP_PORT=${APP_PORT:-15080}
DEFAULT_HOST_PORT=${DEFAULT_HOST_PORT:-18080}
MOCK_PORT=${MOCK_PORT:-19000}
PASSWORD=smoke-test-password-123
HERE=$(cd "$(dirname "$0")" && pwd)
BASE=http://127.0.0.1:$APP_PORT
BODY=/tmp/lakeserve-smoke-body-$$
HDRS=/tmp/lakeserve-smoke-hdrs-$$

rm -f "$BODY" "$HDRS"
python3 "$HERE/mock_data_server.py" "$MOCK_PORT" &
MOCK_PID=$!

NAME=lakeserve-smoke-$$
NAME_DEFAULT=lakeserve-default-port-$$
cleanup() {
  docker rm -f "$NAME" "$NAME_DEFAULT" >/dev/null 2>&1 || true
  kill "$MOCK_PID" 2>/dev/null || true
  rm -f "$BODY" "$HDRS"
}
trap cleanup EXIT

# Linux: share the host network. macOS/Windows: reach the host through host.docker.internal.
if [ "$(uname)" = Linux ]; then
  NET=(--network host)
  MOCK_BASE=http://127.0.0.1:$MOCK_PORT
else
  NET=(-p "$APP_PORT:$APP_PORT")
  MOCK_BASE=http://host.docker.internal:$MOCK_PORT
fi

fail=0
pass() { echo "PASS  $1"; }
err()  { echo "FAIL  $1"; fail=1; }

check() { # name, expected HTTP status, curl args...
  local name=$1 want=$2; shift 2
  local got
  got=$(curl -s -D "$HDRS" -o "$BODY" -w '%{http_code}' "$@")
  if [ "$got" = "$want" ]; then
    pass "$name ($got)"
  else
    err "$name (got $got, want $want)"
    head -c 400 "$BODY"; echo
  fi
}

# 1. Missing LAKESERVE_PASSWORD must fail closed before binding.
if docker run --rm "$IMAGE" >/dev/null 2>&1; then
  err "rejects missing LAKESERVE_PASSWORD at startup (exited 0)"
else
  pass "rejects missing LAKESERVE_PASSWORD at startup"
fi

# 2. Start container on custom PORT with password auth and HTTP URL reading enabled for mock data.
docker run -d --name "$NAME" "${NET[@]}" \
  -e PORT="$APP_PORT" \
  -e LAKESERVE_PASSWORD="$PASSWORD" \
  -e LAKESERVE_HTTP_ALLOWED_HOST="allowed.example.com" \
  -e LAKESERVE_RUNTIME__READ_HTTP_URLS=true \
  "$IMAGE" >/dev/null

# Wait until the HTTP listener responds (401 without auth means the server is up).
for _ in $(seq 1 40); do
  code=$(curl -s -o /dev/null -w '%{http_code}' "$BASE/" || true)
  [ "$code" = "401" ] && break
  sleep 0.5
done

check "rejects unauthenticated GET /" 401 "$BASE/"
grep -qi '^www-authenticate:.*Basic' "$HDRS" && pass "401 includes Basic WWW-Authenticate header" || err "missing WWW-Authenticate Basic header"
check "rejects unauthenticated POST /v1/query" 401 -X POST -d '{"sql":"SELECT 1"}' "$BASE/v1/query"
check "rejects disallowed Host header" 403 -H "Host: evil.example.com" -H "Authorization: Bearer $PASSWORD" "$BASE/"
check "accepts allowed Host header" 200 -H "Host: allowed.example.com" -H "Authorization: Bearer $PASSWORD" "$BASE/"

check "serves web UI with Basic auth" 200 -u "user:$PASSWORD" "$BASE/"
grep -qi '<html' "$BODY" && pass "web UI returns HTML" || err "web UI missing HTML tag"

check "executes SQL via POST /v1/query" 200 \
  -H "Authorization: Bearer $PASSWORD" \
  -d '{"sql":"SELECT 1 AS one, '\''vercel'\'' AS platform"}' \
  "$BASE/v1/query"
SESSION_ID=$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["rows"] == [["1", "vercel"]], d
assert d["session"]
print(d["session"])
' "$BODY" || true)
[ -n "$SESSION_ID" ] && pass "returns expected JSON columns, rows, and session UUID" || err "unexpected SELECT 1 response: $(cat "$BODY")"

# Session continuity: create a temporary view and query it in a second request.
check "creates temp view in session" 200 \
  -H "Authorization: Bearer $PASSWORD" \
  -d "{\"sql\":\"CREATE TEMP VIEW greeting AS SELECT 'hello' AS msg\",\"session\":\"$SESSION_ID\"}" \
  "$BASE/v1/query"
check "queries temp view in same session" 200 \
  -H "Authorization: Bearer $PASSWORD" \
  -d "{\"sql\":\"SELECT msg FROM greeting\",\"session\":\"$SESSION_ID\"}" \
  "$BASE/v1/query"
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["rows"]==[["hello"]], d' "$BODY" \
  && pass "preserves temporary view across requests in session" || err "session state not preserved: $(cat "$BODY")"

# Query external CSV and NDJSON from the local mock HTTP data server.
check "queries mock CSV over HTTP" 200 \
  -H "Authorization: Bearer $PASSWORD" \
  -d "{\"sql\":\"SELECT city, count(*) AS trips, round(sum(fare), 2) AS total_fare FROM read_csv('$MOCK_BASE/data/trips.csv') GROUP BY city ORDER BY city\"}" \
  "$BASE/v1/query"
python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["rows"] == [["Lima", "2", "16.5"], ["Oslo", "2", "30.75"], ["Tokyo", "1", "24.0"]], d
' "$BODY" && pass "aggregates mock CSV rows accurately" || err "unexpected CSV aggregation: $(cat "$BODY")"

check "queries mock NDJSON over HTTP" 200 \
  -H "Authorization: Bearer $PASSWORD" \
  -d "{\"sql\":\"SELECT event, count(*) AS n FROM read_json('$MOCK_BASE/data/events.jsonl') GROUP BY event ORDER BY event\"}" \
  "$BASE/v1/query"
python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["rows"] == [["export", "1"], ["page_view", "2"], ["query", "2"]], d
' "$BODY" && pass "aggregates mock NDJSON rows accurately" || err "unexpected NDJSON aggregation: $(cat "$BODY")"

check "rejects invalid SQL" 400 \
  -H "Authorization: Bearer $PASSWORD" \
  -d '{"sql":"SELECT FROM WHERE"}' \
  "$BASE/v1/query"
check "returns 404 on unknown route" 404 \
  -H "Authorization: Bearer $PASSWORD" \
  "$BASE/does-not-exist"

# 3. Clean SIGTERM shutdown within Vercel's 30s grace period.
STOP_START=$(date +%s)
docker stop -t 15 "$NAME" >/dev/null
STOP_END=$(date +%s)
EXIT_CODE=$(docker inspect -f '{{.State.ExitCode}}' "$NAME")
if [ "$EXIT_CODE" = "0" ]; then
  pass "clean SIGTERM shutdown (exit 0 in $((STOP_END - STOP_START))s)"
else
  err "SIGTERM shutdown exited $EXIT_CODE"
fi

# 4. Default PORT=80 as non-root on a read-only rootfs with VERCEL_PROJECT_PRODUCTION_URL host allowlist.
docker run -d --name "$NAME_DEFAULT" --read-only --tmpfs /tmp:rw,noexec,nosuid,size=128m \
  -p "$DEFAULT_HOST_PORT:80" \
  -e LAKESERVE_PASSWORD="$PASSWORD" \
  -e VERCEL_PROJECT_PRODUCTION_URL="demo.vercel.app" \
  "$IMAGE" >/dev/null

for _ in $(seq 1 40); do
  code=$(curl -s -o /dev/null -w '%{http_code}' -H "Host: demo.vercel.app" "http://127.0.0.1:$DEFAULT_HOST_PORT/" || true)
  [ "$code" = "401" ] && break
  sleep 0.5
done

check "default PORT=80 on read-only rootfs with VERCEL_PROJECT_PRODUCTION_URL" 200 \
  -H "Host: demo.vercel.app" \
  -H "Authorization: Bearer $PASSWORD" \
  -d '{"sql":"SELECT 42 AS answer"}' \
  "http://127.0.0.1:$DEFAULT_HOST_PORT/v1/query"

[ "$fail" = 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
