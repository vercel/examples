#!/usr/bin/env bash
# Smoke-test the Infino container image against a local in-memory mock S3 server.
# No real AWS credentials are used.
# Usage (from this example's folder, after `docker build -f Dockerfile.vercel -t infino-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-infino-on-vercel}
APP_PORT=${APP_PORT:-8080}
MOCK_PORT=${MOCK_PORT:-9999}
KEY=test-infino-key
HERE=$(cd "$(dirname "$0")" && pwd)
BASE=http://localhost:$APP_PORT

python3 "$HERE/mock_s3.py" "$MOCK_PORT" &
MOCK_PID=$!
NAME1=infino-smoke-1-$$
NAME2=infino-smoke-2-$$
cleanup() {
  docker rm -f "$NAME1" "$NAME2" >/dev/null 2>&1 || true
  kill "$MOCK_PID" 2>/dev/null || true
}
trap cleanup EXIT

# Linux: share the host network. macOS/Windows: reach the host through host.docker.internal.
if [ "$(uname)" = Linux ]; then
  NET=(--network host); S3_ENDPOINT=http://127.0.0.1:$MOCK_PORT
else
  NET=(-p "$APP_PORT:$APP_PORT"); S3_ENDPOINT=http://host.docker.internal:$MOCK_PORT
fi

start_container() {
  local cname=$1
  docker run -d --name "$cname" "${NET[@]}" \
    -e PORT="$APP_PORT" \
    -e INFINO_API_KEY="$KEY" \
    -e INFINO_URI=s3://infino-test/catalog \
    -e AWS_ACCESS_KEY_ID=mock-access-key \
    -e AWS_SECRET_ACCESS_KEY=mock-secret-key \
    -e AWS_REGION=us-east-1 \
    -e AWS_ENDPOINT_URL="$S3_ENDPOINT" \
    -e AWS_ALLOW_HTTP=true \
    -e AWS_VIRTUAL_HOSTED_STYLE_REQUEST=false \
    "$IMAGE" >/dev/null
  for _ in $(seq 1 30); do
    curl -sf "$BASE/health" >/dev/null && return 0
    sleep 0.5
  done
  echo "FAIL  container $cname did not become healthy"
  docker logs "$cname" || true
  exit 1
}

start_container "$NAME1"

fail=0
check() { # name, expected HTTP status, curl args...
  local name=$1 want=$2; shift 2
  local got; got=$(curl -s -o /tmp/infino-smoke-body -w '%{http_code}' "$@")
  if [ "$got" = "$want" ]; then
    echo "PASS  $name ($got)"
  else
    echo "FAIL  $name (got $got, want $want)"
    cat /tmp/infino-smoke-body; echo
    fail=1
  fi
}

AUTH=(-H "Authorization: Bearer $KEY")
JSON=(-H 'content-type: application/json')

check "health"                    200 "$BASE/health"
check "rejects missing API key"   401 "$BASE/v1/tables"

V_OPS='[1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]'
V_OPS2='[0.9,0.1,0,0,0,0,0,0,0,0,0,0,0,0,0,0]'
V_AUTH='[0,0,1,0,0,0,0,0,0,0,0,0,0,0,0,0]'

check "create table"              201 "${AUTH[@]}" "${JSON[@]}" \
  -d '{"name":"docs","schema":{"source":"large_utf8","body":"large_utf8","embedding":{"vector":16}},"fts":["body"],"vectors":[{"column":"embedding","dim":16,"metric":"cosine"}]}' \
  "$BASE/v1/tables"

check "list tables"               200 "${AUTH[@]}" "$BASE/v1/tables"
grep -q '"docs"' /tmp/infino-smoke-body && echo "PASS  table listed" || { echo "FAIL  table not listed"; fail=1; }

check "append documents"          200 "${AUTH[@]}" "${JSON[@]}" \
  -d "{\"documents\":[{\"source\":\"ops\",\"body\":\"disk full on the build server\",\"embedding\":$V_OPS},{\"source\":\"ops\",\"body\":\"rotate logs to free disk space\",\"embedding\":$V_OPS2},{\"source\":\"auth\",\"body\":\"login page times out after redirect\",\"embedding\":$V_AUTH}]}" \
  "$BASE/v1/tables/docs/documents"

check "BM25 search"               200 "${AUTH[@]}" "${JSON[@]}" \
  -d '{"mode":"bm25","column":"body","query":"disk full","k":2,"projection":["body","score"]}' \
  "$BASE/v1/tables/docs/search"
grep -q 'disk full on the build server' /tmp/infino-smoke-body && echo "PASS  BM25 hit matches" || { echo "FAIL  BM25 hit mismatch"; cat /tmp/infino-smoke-body; echo; fail=1; }

check "vector search"             200 "${AUTH[@]}" "${JSON[@]}" \
  -d "{\"mode\":\"vector\",\"column\":\"embedding\",\"vector\":$V_AUTH,\"k\":1,\"projection\":[\"body\",\"score\"]}" \
  "$BASE/v1/tables/docs/search"
grep -q 'login page times out' /tmp/infino-smoke-body && echo "PASS  vector hit matches" || { echo "FAIL  vector hit mismatch"; cat /tmp/infino-smoke-body; echo; fail=1; }

check "hybrid search"             200 "${AUTH[@]}" "${JSON[@]}" \
  -d "{\"mode\":\"hybrid\",\"textColumn\":\"body\",\"query\":\"disk space\",\"vectorColumn\":\"embedding\",\"vector\":$V_OPS,\"k\":2,\"projection\":[\"body\",\"score\"]}" \
  "$BASE/v1/tables/docs/search"
grep -q 'disk' /tmp/infino-smoke-body && echo "PASS  hybrid hit matches" || { echo "FAIL  hybrid hit mismatch"; cat /tmp/infino-smoke-body; echo; fail=1; }

check "SQL query"                 200 "${AUTH[@]}" "${JSON[@]}" \
  -d '{"sql":"SELECT source, COUNT(*) AS n FROM docs GROUP BY source ORDER BY source"}' \
  "$BASE/v1/sql"
grep -q '"ops"' /tmp/infino-smoke-body && echo "PASS  SQL aggregate matches" || { echo "FAIL  SQL aggregate mismatch"; cat /tmp/infino-smoke-body; echo; fail=1; }

# Verify stateless scale-to-zero: stop container 1, boot fresh container 2 against the same S3 catalog.
docker stop "$NAME1" >/dev/null
start_container "$NAME2"

check "restart reads S3 Parquet"  200 "${AUTH[@]}" "${JSON[@]}" \
  -d "{\"mode\":\"hybrid\",\"textColumn\":\"body\",\"query\":\"disk full\",\"vectorColumn\":\"embedding\",\"vector\":$V_OPS,\"k\":1,\"projection\":[\"body\",\"score\"]}" \
  "$BASE/v1/tables/docs/search"
grep -q 'disk full on the build server' /tmp/infino-smoke-body && echo "PASS  persisted across restart" || { echo "FAIL  did not persist across restart"; cat /tmp/infino-smoke-body; echo; fail=1; }

[ "$fail" = 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
