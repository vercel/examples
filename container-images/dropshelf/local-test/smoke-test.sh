#!/usr/bin/env bash
# Smoke-test the Dropshelf container image against an ephemeral Postgres container
# and a stdlib-only mock S3 + OIDC server. No external services or real keys are used.
# Usage (from this example's folder, after `docker build -t dropshelf-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-dropshelf-on-vercel}
APP_PORT=${APP_PORT:-8080}
PORT80_HOST_PORT=${PORT80_HOST_PORT:-18080}
PG_PORT=${PG_PORT:-15432}
MOCK_PORT=${MOCK_PORT:-9999}
HERE=$(cd "$(dirname "$0")" && pwd)

PG_NAME=dropshelf-pg-$$
OIDC_NAME=dropshelf-oidc-$$
PORT80_NAME=dropshelf-port80-$$
MOCK_LOG=/tmp/dropshelf-mock-$$.log
BODY_FILE=/tmp/dropshelf-smoke-body-$$
ZIP_FILE=/tmp/dropshelf-sample-$$.zip
MOCK_PID=""

cleanup() {
  docker rm -f "$OIDC_NAME" "$PORT80_NAME" "$PG_NAME" >/dev/null 2>&1 || true
  [ -n "$MOCK_PID" ] && kill "$MOCK_PID" 2>/dev/null || true
  rm -f "$MOCK_LOG" "$BODY_FILE" "$ZIP_FILE"
}
trap cleanup EXIT

if [ "$(uname)" = Linux ]; then
  HOST_ADDR=127.0.0.1
  NET_APP=(--network host)
  PG_NET=(--network host)
  PG_ARGS=(-c "port=$PG_PORT")
  PORT80_NET=(-p "$PORT80_HOST_PORT:80" --add-host=host.docker.internal:host-gateway)
  PORT80_HOST_ADDR=host.docker.internal
else
  HOST_ADDR=host.docker.internal
  NET_APP=(-p "$APP_PORT:$APP_PORT")
  PG_NET=(-p "$PG_PORT:5432")
  PG_ARGS=()
  PORT80_NET=(-p "$PORT80_HOST_PORT:80")
  PORT80_HOST_ADDR=host.docker.internal
fi

# Start the stdlib-only mock S3 + OIDC discovery server.
python3 "$HERE/mock_services.py" "$MOCK_PORT" "http://${HOST_ADDR}:${MOCK_PORT}" >"$MOCK_LOG" 2>&1 &
MOCK_PID=$!

# Start an ephemeral Postgres 17 container.
docker run -d --name "$PG_NAME" "${PG_NET[@]}" \
  -e POSTGRES_USER=dropshelf \
  -e POSTGRES_PASSWORD=dropshelf-local-test \
  -e POSTGRES_DB=dropshelf \
  postgres:17-alpine "${PG_ARGS[@]}" >/dev/null

for _ in $(seq 1 40); do
  docker exec "$PG_NAME" pg_isready -U dropshelf -d dropshelf -p "$( [ "$(uname)" = Linux ] && echo "$PG_PORT" || echo 5432 )" >/dev/null 2>&1 && break
  sleep 0.5
done

DB_URL_APP="postgres://dropshelf:dropshelf-local-test@${HOST_ADDR}:${PG_PORT}/dropshelf?sslmode=disable"
DB_URL_PORT80="postgres://dropshelf:dropshelf-local-test@${PORT80_HOST_ADDR}:${PG_PORT}/dropshelf?sslmode=disable"
S3_ENDPOINT_APP="http://${HOST_ADDR}:${MOCK_PORT}"
S3_ENDPOINT_PORT80="http://${PORT80_HOST_ADDR}:${MOCK_PORT}"
BASE="http://127.0.0.1:${APP_PORT}"
BASE80="http://127.0.0.1:${PORT80_HOST_PORT}"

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

# ---------------------------------------------------------------------------
# 1. Production auth shape: OIDC discovery + S3 + Postgres auto-migration
# ---------------------------------------------------------------------------
docker run -d --name "$OIDC_NAME" "${NET_APP[@]}" \
  -e PORT="$APP_PORT" \
  -e DROPSHELF_SERVER_BASE_DOMAIN=drop.localhost \
  -e DROPSHELF_SERVER_PUBLIC_BASE_URL="http://drop.localhost:${APP_PORT}" \
  -e DROPSHELF_DATABASE_URL="$DB_URL_APP" \
  -e DROPSHELF_STORAGE_DRIVER=s3 \
  -e DROPSHELF_STORAGE_S3_BUCKET=dropshelf \
  -e DROPSHELF_STORAGE_S3_REGION=us-east-1 \
  -e DROPSHELF_STORAGE_S3_ENDPOINT="$S3_ENDPOINT_APP" \
  -e DROPSHELF_STORAGE_S3_FORCE_PATH_STYLE=true \
  -e AWS_ACCESS_KEY_ID=mock-access-key \
  -e AWS_SECRET_ACCESS_KEY=mock-secret-key \
  -e DROPSHELF_AUTH_PROVIDER=oidc \
  -e DROPSHELF_AUTH_OIDC_ISSUER="http://${HOST_ADDR}:${MOCK_PORT}" \
  -e DROPSHELF_AUTH_OIDC_CLIENT_ID=dropshelf-local \
  -e DROPSHELF_AUTH_OIDC_CLIENT_SECRET=mock-oidc-secret \
  -e DROPSHELF_AUTH_SESSION_SECRETS=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef \
  -e DROPSHELF_AUTH_ADMINS_EMAILS=admin@example.com \
  "$IMAGE" >/dev/null

for _ in $(seq 1 40); do
  curl -sf "$BASE/readyz" >/dev/null && break
  sleep 0.5
done

check "healthz (OIDC mode)"                  200 "$BASE/healthz"
check "readyz (Postgres + S3 + OIDC)"        200 "$BASE/readyz"
check "rejects unauthenticated API"          401 -H "Host: drop.localhost:${APP_PORT}" "$BASE/api/v1/drops"
check "rejects unauthenticated MCP"          401 -H "Host: drop.localhost:${APP_PORT}" "$BASE/mcp"
check "OIDC login redirects to IdP"          303 -H "Host: drop.localhost:${APP_PORT}" "$BASE/auth/login"
check "embedded web dashboard"               200 -H "Host: drop.localhost:${APP_PORT}" "$BASE/"
check "rejects unknown Host header"          404 -H "Host: evil.example.com" "$BASE/"

docker rm -f "$OIDC_NAME" >/dev/null 2>&1 || true

# ---------------------------------------------------------------------------
# 2. Default PORT=80 as non-root + end-to-end drop deploy, S3 upload,
#    subdomain hosting, version preview, and clean SIGTERM shutdown
# ---------------------------------------------------------------------------
docker run -d --name "$PORT80_NAME" "${PORT80_NET[@]}" \
  -e DROPSHELF_SERVER_BASE_DOMAIN=drop.localhost \
  -e DROPSHELF_SERVER_PUBLIC_BASE_URL="http://drop.localhost:${PORT80_HOST_PORT}" \
  -e DROPSHELF_DATABASE_URL="$DB_URL_PORT80" \
  -e DROPSHELF_STORAGE_DRIVER=s3 \
  -e DROPSHELF_STORAGE_S3_BUCKET=dropshelf \
  -e DROPSHELF_STORAGE_S3_REGION=us-east-1 \
  -e DROPSHELF_STORAGE_S3_ENDPOINT="$S3_ENDPOINT_PORT80" \
  -e DROPSHELF_STORAGE_S3_FORCE_PATH_STYLE=true \
  -e AWS_ACCESS_KEY_ID=mock-access-key \
  -e AWS_SECRET_ACCESS_KEY=mock-secret-key \
  -e DROPSHELF_AUTH_PROVIDER=none \
  -e DROPSHELF_PLATFORM_DB_ENABLED=true \
  "$IMAGE" >/dev/null

for _ in $(seq 1 40); do
  curl -sf "$BASE80/readyz" >/dev/null && break
  sleep 0.5
done

check "default PORT=80 as non-root"          200 "$BASE80/readyz"
check "instance metadata API"                200 -H "Host: drop.localhost:${PORT80_HOST_PORT}" "$BASE80/api/v1/instance"
grep -q '"baseDomain":"drop.localhost"' "$BODY_FILE" && echo "PASS  instance reports baseDomain" || { echo "FAIL  instance missing baseDomain"; fail=1; }

# Build a tiny valid HTML artifact zip using Python stdlib.
python3 - "$ZIP_FILE" <<'PY'
import sys, zipfile
with zipfile.ZipFile(sys.argv[1], "w", zipfile.ZIP_DEFLATED) as zf:
    zf.writestr("index.html", "<!doctype html><html><head><title>Hello Vercel</title></head><body><h1>Hello from Dropshelf on Vercel</h1></body></html>\n")
PY

check "deploy drop archive (ZIP -> S3)"      202 \
  -X POST \
  -H "Host: drop.localhost:${PORT80_HOST_PORT}" \
  -H "Origin: http://drop.localhost:${PORT80_HOST_PORT}" \
  -H "Content-Type: application/zip" \
  --data-binary "@$ZIP_FILE" \
  "$BASE80/api/v1/drops?slug=hello-vercel&name=Hello+Vercel&type=site"

DEPLOY_ID=$(python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); print(d["deploy"]["id"])' "$BODY_FILE" 2>/dev/null || echo "")
if [ -n "$DEPLOY_ID" ]; then
  check "wait for deploy to go live"         200 \
    -H "Host: drop.localhost:${PORT80_HOST_PORT}" \
    "$BASE80/api/v1/deploys/${DEPLOY_ID}?wait=15s"
  grep -q '"status":"live"' "$BODY_FILE" && echo "PASS  deploy status is live" || { echo "FAIL  deploy did not reach live status"; cat "$BODY_FILE"; echo; fail=1; }
else
  echo "FAIL  could not parse deploy id"
  fail=1
fi

check "serve live drop via subdomain Host"   200 \
  -H "Host: hello-vercel.drop.localhost:${PORT80_HOST_PORT}" \
  "$BASE80/"
grep -q 'Hello from Dropshelf on Vercel' "$BODY_FILE" && echo "PASS  live drop HTML body" || { echo "FAIL  live drop HTML mismatch"; fail=1; }

check "serve version preview subdomain"      200 \
  -H "Host: v1--hello-vercel.drop.localhost:${PORT80_HOST_PORT}" \
  "$BASE80/"
grep -q 'Hello from Dropshelf on Vercel' "$BODY_FILE" && echo "PASS  preview drop HTML body" || { echo "FAIL  preview drop HTML mismatch"; fail=1; }

if grep -q "MOCK S3 PUT /dropshelf/" "$MOCK_LOG"; then
  echo "PASS  objects uploaded to S3 mock"
else
  echo "FAIL  no S3 PUT recorded"
  fail=1
fi

# Verify startup guard refuses to start without DROPSHELF_DATABASE_URL.
if docker run --rm -e DROPSHELF_SERVER_BASE_DOMAIN=drop.localhost "$IMAGE" >/dev/null 2>&1; then
  echo "FAIL  refuses start without DROPSHELF_DATABASE_URL"
  fail=1
else
  echo "PASS  refuses start without DROPSHELF_DATABASE_URL"
fi

# Verify clean SIGTERM shutdown inside Vercel's 30s grace period.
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
echo "--- Mock S3 & OIDC log (first 20 lines) ---"
head -n 20 "$MOCK_LOG"
echo "-------------------------------------------"

[ "$fail" = 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
