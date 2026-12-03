#!/usr/bin/env bash
# Smoke-test the Laravel Go container image locally against a stdlib-only mock OTLP collector.
# Usage (from this example's folder, after `docker build -t laravel-go-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-laravel-go-on-vercel}
APP_PORT=${APP_PORT:-8080}
DEFAULT_HOST_PORT=${DEFAULT_HOST_PORT:-18080}
MOCK_PORT=${MOCK_PORT:-14318}
HERE=$(cd "$(dirname "$0")" && pwd)
BASE=http://localhost:$APP_PORT
OTLP_LOG=/tmp/laravel-go-otlp-$$.log
BODY=/tmp/laravel-go-smoke-body-$$
HDRS=/tmp/laravel-go-smoke-hdrs-$$

rm -f "$OTLP_LOG" "$BODY" "$HDRS"
MOCK_OTLP_LOG="$OTLP_LOG" python3 "$HERE/mock_otlp.py" "$MOCK_PORT" &
MOCK_PID=$!

NAME=laravel-go-smoke-$$
NAME_DEFAULT=laravel-go-default-port-$$
cleanup() {
  docker rm -f "$NAME" "$NAME_DEFAULT" >/dev/null 2>&1 || true
  kill "$MOCK_PID" 2>/dev/null || true
  rm -f "$OTLP_LOG" "$BODY" "$HDRS"
}
trap cleanup EXIT

# Linux: share the host network. macOS/Windows: reach the host through host.docker.internal.
if [ "$(uname)" = Linux ]; then
  NET=(--network host)
  OTLP_ENDPOINT=http://127.0.0.1:$MOCK_PORT/v1/traces
else
  NET=(-p "$APP_PORT:$APP_PORT")
  OTLP_ENDPOINT=http://host.docker.internal:$MOCK_PORT/v1/traces
fi

# Generate a valid 32-byte AES-256-CBC APP_KEY using the image's own key:generate command.
APP_KEY=$(docker run --rm --entrypoint /app/laravel-go "$IMAGE" key:generate --show)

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

# 1. Invalid APP_KEY must fail fast before binding.
if docker run --rm -e APP_KEY=not-a-valid-key "$IMAGE" >/dev/null 2>&1; then
  err "rejects invalid APP_KEY at startup (exited 0)"
else
  pass "rejects invalid APP_KEY at startup"
fi

# 2. Start container on custom PORT with explicit APP_URL and mock OTLP collector.
docker run -d --name "$NAME" "${NET[@]}" \
  -e PORT="$APP_PORT" \
  -e APP_KEY="$APP_KEY" \
  -e APP_URL="http://localhost:$APP_PORT" \
  -e OTEL_EXPORTER_OTLP_TRACES_ENDPOINT="$OTLP_ENDPOINT" \
  -e OTEL_EXPORTER_OTLP_TRACES_HEADERS="x-otlp-token=mock-secret-token" \
  -e OTEL_TRACES_SAMPLER=always_on \
  "$IMAGE" >/dev/null

for _ in $(seq 1 30); do curl -sf "$BASE/up" >/dev/null && break; sleep 0.5; done

check "health endpoint /up"               200 "$BASE/up"
check "JSON API /api/version"             200 "$BASE/api/version"
grep -q '"laravel"' "$BODY" && pass "API returns laravel version JSON" || err "API missing laravel field"

check "Inertia welcome page /"            200 "$BASE/"
ASSET_PATH=$(grep -oE '/build/assets/[^"]+\.js' "$BODY" | head -n 1 || true)
INERTIA_VERSION=$(python3 -c '
import json, re, sys
doc = open(sys.argv[1], encoding="utf-8", errors="replace").read()
m = re.search(r"<script[^>]*data-page[^>]*>(.*?)</script>", doc, re.S)
print(json.loads(m.group(1)).get("version", "") if m else "")
' "$BODY")
if [ -n "$ASSET_PATH" ]; then
  check "compiled Vite JS asset"          200 "$BASE$ASSET_PATH"
else
  err "welcome HTML missing compiled /build/assets/*.js reference"
fi

check "Inertia XHR JSON response"         200 -H "X-Inertia: true" -H "X-Inertia-Version: $INERTIA_VERSION" "$BASE/"
grep -q '"component":"Welcome"' "$BODY" && pass "Inertia payload renders Welcome component" || err "Inertia payload missing Welcome component"
grep -qi '^set-cookie:.*laravel_session=' "$HDRS" && pass "sets encrypted session cookie" || err "missing laravel_session Set-Cookie header"

check "static asset /favicon.ico"         200 "$BASE/favicon.ico"
check "rejects untrusted Host header"     400 -H "Host: untrusted.example.com" "$BASE/api/version"
check "web 404 fallback"                  404 "$BASE/does-not-exist"
check "API JSON 404 fallback"             404 "$BASE/api/does-not-exist"
grep -qi '^content-type:.*application/json' "$HDRS" && pass "API 404 returns JSON content-type" || err "API 404 is not JSON"

# 3. Clean SIGTERM shutdown (also flushes OTLP traces to the mock collector).
STOP_START=$(date +%s)
docker stop -t 10 "$NAME" >/dev/null
STOP_END=$(date +%s)
EXIT_CODE=$(docker inspect -f '{{.State.ExitCode}}' "$NAME")
if [ "$EXIT_CODE" = "0" ]; then
  pass "clean SIGTERM shutdown (exit 0 in $((STOP_END - STOP_START))s)"
else
  err "SIGTERM shutdown exited $EXIT_CODE"
fi

# Verify the mock OTLP collector received exported spans with our configured header.
if [ -f "$OTLP_LOG" ] && grep -q 'token=mock-secret-token' "$OTLP_LOG"; then
  pass "exports OTLP traces to mock collector with configured header"
else
  err "mock OTLP collector did not receive traces"
fi

# 4. Verify default PORT=80 as nonroot and Vercel-derived APP_URL (VERCEL_ENV + VERCEL_PROJECT_PRODUCTION_URL).
docker run -d --name "$NAME_DEFAULT" -p "$DEFAULT_HOST_PORT:80" \
  -e APP_KEY="$APP_KEY" \
  -e VERCEL_ENV=production \
  -e VERCEL_PROJECT_PRODUCTION_URL=demo.vercel.app \
  "$IMAGE" >/dev/null

for _ in $(seq 1 30); do curl -sf "http://127.0.0.1:$DEFAULT_HOST_PORT/up" >/dev/null && break; sleep 0.5; done
check "default PORT=80 with VERCEL_PROJECT_PRODUCTION_URL" 200 \
  -H "Host: demo.vercel.app" "http://127.0.0.1:$DEFAULT_HOST_PORT/api/version"

[ "$fail" = 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
