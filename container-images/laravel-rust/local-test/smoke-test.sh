#!/usr/bin/env bash
# Smoke-test the Laravel Rust container image locally using Vercel-style env vars.
# No real secrets or external database are required.
# Usage (from this example's folder, after `docker build -f Dockerfile.vercel -t laravel-rust-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-laravel-rust-on-vercel}
HOST_PORT=${HOST_PORT:-18080}
CUSTOM_PORT=${CUSTOM_PORT:-18081}
APP_HOST=${APP_HOST:-my-laravel-rust.vercel.app}
BASE="http://127.0.0.1:$HOST_PORT"

NAME_DEFAULT="laravel-rust-smoke-default-$$"
NAME_CUSTOM="laravel-rust-smoke-custom-$$"
TMP_DIR=$(mktemp -d)
cleanup() {
  docker rm -f "$NAME_DEFAULT" "$NAME_CUSTOM" >/dev/null 2>&1 || true
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

fail=0
pass() { echo "PASS  $1"; }
fail_msg() { echo "FAIL  $1"; fail=1; }

check() { # name, expected HTTP status, curl args...
  local name=$1 want=$2; shift 2
  local got
  got=$(curl -s -D "$TMP_DIR/headers" -o "$TMP_DIR/body" -w '%{http_code}' "$@")
  if [ "$got" = "$want" ]; then
    pass "$name ($got)"
  else
    fail_msg "$name (got $got, want $want)"
    head -c 300 "$TMP_DIR/body"; echo
  fi
}

# 1. Generate a throwaway APP_KEY via the image's CLI entrypoint.
APP_KEY=$(docker run --rm "$IMAGE" key:generate --show | tr -d '\r\n')
if [[ "$APP_KEY" == base64:* ]]; then
  pass "key:generate --show produces base64 key"
else
  fail_msg "key:generate --show failed (got: $APP_KEY)"
  exit 1
fi

# 2. Run on default PORT=80 as non-root user, deriving APP_URL from VERCEL_* vars.
docker run -d --name "$NAME_DEFAULT" \
  -p "$HOST_PORT:80" \
  -e APP_KEY="$APP_KEY" \
  -e VERCEL_ENV=production \
  -e VERCEL_PROJECT_PRODUCTION_URL="$APP_HOST" \
  "$IMAGE" >/dev/null

for _ in $(seq 1 30); do
  curl -sf "$BASE/up" >/dev/null && break
  sleep 0.25
done

check "health on default PORT=80 (/up)"             200 "$BASE/up"
check "rejects untrusted Host header"               400 -H "Host: untrusted.example.com" "$BASE/api/version"
check "JSON API (/api/version)"                     200 -H "Host: $APP_HOST" "$BASE/api/version"
if grep -q '"laravel":' "$TMP_DIR/body"; then
  pass "API response includes laravel version"
else
  fail_msg "API response missing laravel version"
fi

check "Inertia welcome page (/)"                    200 -H "Host: $APP_HOST" "$BASE/"
if grep -qi '^set-cookie:.*laravel_session=.*Secure' "$TMP_DIR/headers"; then
  pass "encrypted Secure session cookie set"
else
  fail_msg "expected Secure laravel_session cookie"
fi

# Fetch Vite manifest and built JS bundle.
check "Vite manifest (/build/manifest.json)"        200 -H "Host: $APP_HOST" "$BASE/build/manifest.json"
APP_JS=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["resources/js/app.tsx"]["file"])' "$TMP_DIR/body")
check "built Vite JS asset (/build/$APP_JS)"        200 -H "Host: $APP_HOST" "$BASE/build/$APP_JS"

# Verify Inertia XHR version handshake and JSON component response.
check "Inertia XHR version mismatch"          409 -H "Host: $APP_HOST" -H "X-Inertia: true" "$BASE/"
INERTIA_VER=$(grep -i '^x-inertia-version:' "$TMP_DIR/headers" | awk '{print $2}' | tr -d '\r')
check "Inertia XHR JSON page (/)"                   200 -H "Host: $APP_HOST" -H "X-Inertia: true" -H "X-Inertia-Version: $INERTIA_VER" "$BASE/"
if grep -q '"component":"Welcome"' "$TMP_DIR/body"; then
  pass "Inertia JSON returns Welcome component"
else
  fail_msg "Inertia JSON missing Welcome component"
fi

check "CSRF rejects unauthenticated POST"           419 -X POST -H "Host: $APP_HOST" "$BASE/broadcasting/auth"
check "404 fallback (/does-not-exist)"              404 -H "Host: $APP_HOST" "$BASE/does-not-exist"

# 3. Verify clean SIGTERM shutdown.
docker stop -t 10 "$NAME_DEFAULT" >/dev/null
EXIT_CODE=$(docker inspect -f '{{.State.ExitCode}}' "$NAME_DEFAULT")
if [ "$EXIT_CODE" = "0" ]; then
  pass "clean SIGTERM shutdown (exit 0)"
else
  fail_msg "SIGTERM shutdown exited with $EXIT_CODE"
fi

# 4. Verify custom PORT override and explicit APP_URL.
docker run -d --name "$NAME_CUSTOM" \
  -p "$CUSTOM_PORT:$CUSTOM_PORT" \
  -e PORT="$CUSTOM_PORT" \
  -e APP_KEY="$APP_KEY" \
  -e APP_URL="http://localhost:$CUSTOM_PORT" \
  "$IMAGE" >/dev/null

for _ in $(seq 1 30); do
  curl -sf "http://127.0.0.1:$CUSTOM_PORT/up" >/dev/null && break
  sleep 0.25
done

check "custom PORT override (/api/version)"         200 "http://localhost:$CUSTOM_PORT/api/version"

[ "$fail" = 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
