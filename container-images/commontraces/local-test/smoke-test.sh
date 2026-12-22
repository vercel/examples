#!/usr/bin/env bash
# Smoke-test the commontraces container image against a local mock S3 server (no real cloud keys).
# Usage (from this example's folder, after `docker build -t commontraces-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-commontraces-on-vercel}
APP_PORT=${APP_PORT:-8080}
MOCK_PORT=${MOCK_PORT:-9999}
HERE=$(cd "$(dirname "$0")" && pwd)
BASE="http://localhost:$APP_PORT"
TMP=$(mktemp -d)

python3 "$HERE/mock_s3.py" "$MOCK_PORT" &
MOCK_PID=$!
NAME="commontraces-smoke-$$"
cleanup() {
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  kill "$MOCK_PID" 2>/dev/null || true
  rm -rf "$TMP"
}
trap cleanup EXIT

# Linux: share the host network. macOS/Windows: reach the host through host.docker.internal.
if [ "$(uname)" = Linux ]; then
  NET=(--network host)
  S3_ENDPOINT="http://127.0.0.1:$MOCK_PORT"
else
  NET=(-p "$APP_PORT:$APP_PORT")
  S3_ENDPOINT="http://host.docker.internal:$MOCK_PORT"
fi

docker run -d --name "$NAME" "${NET[@]}" \
  -e PORT="$APP_PORT" \
  -e CP_SECRET="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef" \
  -e CP_SECURE="0" \
  -e CP_BUCKET="commontraces-local" \
  -e CP_S3_ENDPOINT="$S3_ENDPOINT" \
  -e CP_S3_REGION="us-east-1" \
  -e AWS_ACCESS_KEY_ID="mock-access-key" \
  -e AWS_SECRET_ACCESS_KEY="mock-secret-key" \
  -e CP_SITE_URL="$BASE" \
  "$IMAGE" >/dev/null

for _ in $(seq 1 40); do
  curl -sf "$BASE/rules.json" >/dev/null && break
  sleep 0.5
done

fail=0
check() { # name, expected HTTP status, curl args...
  local name=$1 want=$2; shift 2
  local got
  got=$(curl -s -o "$TMP/body" -w '%{http_code}' "$@")
  if [ "$got" = "$want" ]; then
    echo "PASS  $name ($got)"
  else
    echo "FAIL  $name (got $got, want $want)"
    head -c 500 "$TMP/body"; echo
    fail=1
  fi
}

check "home page"                     200 "$BASE/"
check "redaction rules JSON"          200 "$BASE/rules.json"
check "CLI metadata endpoint"         200 "$BASE/api/cli"
check "rejects unauthenticated draft" 401 -X POST -H 'content-type: application/json' -d '{}' "$BASE/api/draft"

# Sign up a local test user and mint a Bearer API token.
check "user signup" 303 -c "$TMP/cookies" -X POST \
  -d 'name=smokeuser&pw=password1234&terms=yes' "$BASE/signup"
CSRF=$(curl -s -b "$TMP/cookies" "$BASE/contribute" | sed -n 's/.*data-csrf="\([0-9a-f]*\)".*/\1/p' | head -n1)
TOKEN=$(curl -s -b "$TMP/cookies" -X POST -d "csrf=$CSRF" "$BASE/user/token" | sed -n 's/.*<code class="code">\(ct_[^<]*\)<\/code>.*/\1/p' | head -n1)
if [ -n "$TOKEN" ]; then
  echo "PASS  minted API token"
else
  echo "FAIL  minted API token"
  fail=1
fi

AUTH=(-H "Authorization: Bearer $TOKEN")
JSON=(-H 'content-type: application/json')

# Verify secret scanner rejects a trace containing a synthetic API key.
SECRET_TRACE='{"type":"user","sessionId":"s1","uuid":"1","cwd":"/Users/test/app","message":{"role":"user","content":"key sk-ant-api03-AbCdEf1234567890XyZabc"}}\n{"type":"assistant","sessionId":"s1","uuid":"2","message":{"id":"m1","model":"test-model","role":"assistant","content":[{"type":"text","text":"done"}]}}'
SECRET_PAYLOAD=$(python3 -c 'import json, sys; print(json.dumps({"title": "secret test", "content": sys.argv[1].replace("\\n", "\n")}))' "$SECRET_TRACE")
check "rejects secret in trace" 422 "${AUTH[@]}" "${JSON[@]}" -d "$SECRET_PAYLOAD" "$BASE/api/draft"

# Verify direct-to-S3 presigned upload + draft creation.
CLEAN_TRACE=$'{"type":"user","sessionId":"s2","uuid":"1","cwd":"/Users/test/app","message":{"role":"user","content":"deploy container on vercel"}}\n{"type":"assistant","sessionId":"s2","uuid":"2","message":{"id":"m2","model":"test-model","role":"assistant","content":[{"type":"text","text":"configured plain Dockerfile"}]}}'
printf '%s' "$CLEAN_TRACE" > "$TMP/trace.jsonl"
TRACE_BYTES=$(wc -c < "$TMP/trace.jsonl" | tr -d ' ')
check "presigned upload URL" 200 "${AUTH[@]}" "${JSON[@]}" \
  -d "{\"bytes\": $TRACE_BYTES}" "$BASE/api/upload"
UPLOAD_KEY=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["key"])' "$TMP/body")
UPLOAD_URL=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["url"])' "$TMP/body")
# Rewrite container-side host.docker.internal to localhost when running on macOS/Windows.
UPLOAD_URL_HOST=${UPLOAD_URL/host.docker.internal/127.0.0.1}
check "direct PUT to mock S3" 200 -X PUT -H 'Content-Type: application/x-ndjson' \
  --data-binary @"$TMP/trace.jsonl" "$UPLOAD_URL_HOST"
check "create draft from S3 key" 200 "${AUTH[@]}" "${JSON[@]}" \
  -d "{\"title\": \"Deploy container on Vercel\", \"key\": \"$UPLOAD_KEY\"}" "$BASE/api/draft"
ITEM_ID=$(python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["id"])' "$TMP/body")

# Drafts must stay private until published.
check "draft hidden before publish" 404 "$BASE/item/$ITEM_ID"

# Publish via API (triggers server-side S3 copy_object).
check "publish trace via API" 200 "${AUTH[@]}" "${JSON[@]}" \
  -d '{"confirm": "public"}' "$BASE/api/item/$ITEM_ID/publish"

# Verify public browse, search, and CC0 JSONL index.
check "public browse page" 200 "$BASE/browse"
grep -q "Deploy container on Vercel" "$TMP/body" \
  && echo "PASS  published trace appears on /browse" \
  || { echo "FAIL  published trace missing from /browse"; fail=1; }
check "search published trace" 200 "$BASE/search?q=vercel"
grep -q "Deploy container on Vercel" "$TMP/body" \
  && echo "PASS  search matches published trace" \
  || { echo "FAIL  search did not match published trace"; fail=1; }
check "CC0 data index" 200 "$BASE/data/index.jsonl"
grep -q '"license": "CC0-1.0"' "$TMP/body" \
  && echo "PASS  index includes CC0-1.0 trace" \
  || { echo "FAIL  index missing CC0-1.0 trace"; fail=1; }

[ "$fail" = 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
