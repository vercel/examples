#!/usr/bin/env bash
# Smoke-test the Mirabase container image against a temporary PostgreSQL 17 container
# and a stdlib-only mock OpenAI-compatible server. No real API keys are used.
# Usage (from this example's folder, after `docker build -t mirabase-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-mirabase-on-vercel}
ENGINE_PORT=${ENGINE_PORT:-8080}
MOCK_PORT=${MOCK_PORT:-9999}
PG_PORT=${PG_PORT:-55432}
HERE=$(cd "$(dirname "$0")" && pwd)
BASE="http://127.0.0.1:${ENGINE_PORT}"

PG_NAME="mirabase-smoke-pg-$$"
ENGINE_NAME="mirabase-smoke-app-$$"
NET_NAME="mirabase-smoke-net-$$"
BODY_FILE=$(mktemp)

# Strong synthetic test secrets (32+ chars with high entropy, never real secrets).
OP_KEY="smoke-operator-key-0123456789abcdefABCDEF9876543210"
OBJ_SECRET="smoke-object-secret-0123456789abcdefABCDEF9876543210"
MEM_SECRET="smoke-memory-secret-0123456789abcdefABCDEF9876543210"
OWNER_PW="smoke-owner-pw-12345"
RUNTIME_PW="smoke-runtime-pw-12345"

python3 "$HERE/mock_openai.py" "$MOCK_PORT" &
MOCK_PID=$!

cleanup() {
  docker rm -f "$ENGINE_NAME" "$PG_NAME" >/dev/null 2>&1 || true
  docker network rm "$NET_NAME" >/dev/null 2>&1 || true
  kill "$MOCK_PID" >/dev/null 2>&1 || true
  rm -f "$BODY_FILE"
}
trap cleanup EXIT

if [ "$(uname)" = Linux ]; then
  NET=(--network host)
  PG_NET=(--network host)
  PG_HOST=127.0.0.1
  UPSTREAM="http://127.0.0.1:${MOCK_PORT}/v1"
  PG_CMD=(postgres -p "$PG_PORT" -c listen_addresses=127.0.0.1)
else
  docker network create "$NET_NAME" >/dev/null
  NET=(--network "$NET_NAME" -p "${ENGINE_PORT}:${ENGINE_PORT}")
  PG_NET=(--network "$NET_NAME")
  PG_HOST="$PG_NAME"
  PG_PORT=5432
  UPSTREAM="http://host.docker.internal:${MOCK_PORT}/v1"
  PG_CMD=(postgres)
fi

docker run -d --name "$PG_NAME" "${PG_NET[@]}" \
  -e POSTGRES_USER=postgres \
  -e POSTGRES_PASSWORD=smoke-admin-pw \
  -e POSTGRES_DB=mirabase \
  postgres:17-alpine "${PG_CMD[@]}" >/dev/null

for _ in $(seq 1 60); do
  docker exec "$PG_NAME" pg_isready -h 127.0.0.1 -p "$PG_PORT" -U postgres -d mirabase >/dev/null 2>&1 && break
  sleep 0.5
done

# Create non-superuser, NOBYPASSRLS owner and runtime roles + pg_trgm (matches upstream initdb).
docker exec -i "$PG_NAME" psql -v ON_ERROR_STOP=1 -h 127.0.0.1 -p "$PG_PORT" -U postgres -d mirabase >/dev/null <<SQL
CREATE ROLE mirabase_owner LOGIN PASSWORD '${OWNER_PW}' NOSUPERUSER NOBYPASSRLS NOCREATEDB NOCREATEROLE;
CREATE ROLE mirabase_runtime LOGIN PASSWORD '${RUNTIME_PW}' NOSUPERUSER NOBYPASSRLS;
CREATE SCHEMA IF NOT EXISTS extensions;
CREATE EXTENSION IF NOT EXISTS pg_trgm SCHEMA extensions;
GRANT USAGE ON SCHEMA extensions TO mirabase_owner, mirabase_runtime;
ALTER ROLE mirabase_owner SET search_path = public, extensions;
ALTER ROLE mirabase_runtime SET search_path = public, extensions;
GRANT CONNECT ON DATABASE mirabase TO mirabase_owner, mirabase_runtime;
ALTER SCHEMA public OWNER TO mirabase_owner;
SQL

OWNER_URL="postgres://mirabase_owner:${OWNER_PW}@${PG_HOST}:${PG_PORT}/mirabase?sslmode=disable"
RUNTIME_URL="postgres://mirabase_runtime:${RUNTIME_PW}@${PG_HOST}:${PG_PORT}/mirabase?sslmode=disable"

# 1. Run database migrations using the built image.
docker run --rm "${NET[@]}" \
  -e MIRABASE_DATABASE_URL="$RUNTIME_URL" \
  -e MIRABASE_MIGRATION_DATABASE_URL="$OWNER_URL" \
  "$IMAGE" node dist/migrate.js >/dev/null

# 2. Bootstrap a tenant and capture its one-time root API key.
BOOTSTRAP_JSON=$(docker run --rm "${NET[@]}" \
  -e MIRABASE_DEVELOPER_API=on \
  -e MIRABASE_DEVELOPER_BOOTSTRAP_DATABASE_URL="$OWNER_URL" \
  "$IMAGE" node dist/ops/developer-bootstrap-cli.js --tenant smoke --key-name root)

TENANT_KEY=$(python3 -c 'import json, sys; print(json.loads(sys.argv[1])["key"]["token"])' "$BOOTSTRAP_JSON")

# 3. Start the Mirabase engine container on $PORT.
docker run -d --name "$ENGINE_NAME" "${NET[@]}" \
  -e PORT="$ENGINE_PORT" \
  -e MIRABASE_DEVELOPER_API=on \
  -e MIRABASE_DATABASE_URL="$RUNTIME_URL" \
  -e MIRABASE_JOB_NOTIFY_DATABASE_URL="$RUNTIME_URL" \
  -e MIRABASE_API_KEY="$OP_KEY" \
  -e MIRABASE_OBJECT_STORE_DRIVER=local \
  -e MIRABASE_OBJECT_STORE_LOCAL_DIR=/tmp/mirabase/objects \
  -e MIRABASE_OBJECT_STORE_KEY_SECRET="$OBJ_SECRET" \
  -e MIRABASE_ACCOUNT_MEMORY_KEY_SECRET="$MEM_SECRET" \
  -e MIRABASE_PUBLIC_BASE_URL="$BASE" \
  -e MIRABASE_SEARCH_PROJECTION_STORE=pg \
  -e MIRABASE_PG_DENSE_SEARCH=on \
  -e MIRABASE_ROLE=all \
  -e MIRABASE_ORPHAN_UPLOAD_CLEANUP_INTERVAL_SECONDS=3600 \
  -e MIRABASE_ORPHAN_UPLOAD_CLEANUP_BATCH_SIZE=100 \
  -e MIRABASE_IDEMPOTENCY_SWEEP_BATCH_SIZE=100 \
  -e MIRABASE_EMBEDDING=local \
  -e MIRABASE_EMBED_URL="$UPSTREAM" \
  -e MIRABASE_EMBED_MODEL=mock-embed \
  -e MIRABASE_EMBED_DIM=1024 \
  -e MIRABASE_EMBED_API_KEY=sk-mock-embed \
  -e LLM_BASE_URL="$UPSTREAM" \
  -e LLM_MODEL=mock-chat \
  -e LLM_API_KEY=sk-mock-llm \
  "$IMAGE" >/dev/null

READY=0
for _ in $(seq 1 60); do
  if curl -sf "$BASE/ready" >/dev/null 2>&1; then
    READY=1
    break
  fi
  sleep 0.5
done
if [ "$READY" != "1" ]; then
  echo "FAIL  engine did not become ready on $BASE/ready"
  docker logs "$ENGINE_NAME" 2>&1 || true
  exit 1
fi

fail=0
check() {
  local name=$1 want=$2; shift 2
  local got
  got=$(curl -s -o "$BODY_FILE" -w '%{http_code}' "$@")
  if [ "$got" = "$want" ]; then
    echo "PASS  $name ($got)"
  else
    echo "FAIL  $name (got $got, want $want)"
    cat "$BODY_FILE"; echo
    fail=1
  fi
}

JSON=(-H 'content-type: application/json')
AUTH=(-H "Authorization: Bearer $TENANT_KEY")

check "health"                             200 "$BASE/health"
check "ready"                              200 "$BASE/ready"
check "rejects /metrics without op key"    401 "$BASE/metrics"
check "serves /metrics with op key"        200 -H "Authorization: Bearer $OP_KEY" "$BASE/metrics"
check "rejects /v2 without tenant key"     401 "$BASE/v2/whoami"
check "whoami with tenant key"             200 "${AUTH[@]}" "$BASE/v2/whoami"
check "serves OpenAPI spec"                200 "$BASE/v2/openapi.yaml"

# Create a Space, write a file, edit with If-Match, and verify unified diff.
check "create Space" 201 "${AUTH[@]}" "${JSON[@]}" \
  -d '{"name":"Smoke Space","external_id":"smoke-space"}' "$BASE/v2/spaces"
SPACE_ID=$(python3 -c 'import json; print(json.load(open("'"$BODY_FILE"'"))["id"])')

check "write Markdown file" 201 "${AUTH[@]}" -H 'content-type: text/markdown' -X PUT \
  --data-binary $'# Launch Plan\n\nThe Quokka release ships on Friday.\n' \
  "$BASE/v2/spaces/${SPACE_ID}/files?path=%2Fnotes%2Flaunch.md"
V1=$(python3 -c 'import json; print(json.load(open("'"$BODY_FILE"'"))["version_id"])')

check "edit file with If-Match" 200 "${AUTH[@]}" "${JSON[@]}" -H "If-Match: \"${V1}\"" -X PATCH \
  -d '{"edits":[{"old_text":"on Friday","new_text":"on Monday"}]}' \
  "$BASE/v2/spaces/${SPACE_ID}/files?path=%2Fnotes%2Flaunch.md"
V2=$(python3 -c 'import json; print(json.load(open("'"$BODY_FILE"'"))["version_id"])')

check "version diff" 200 "${AUTH[@]}" \
  "$BASE/v2/spaces/${SPACE_ID}/files/diff?path=%2Fnotes%2Flaunch.md&from=${V1}"
if grep -q "on Monday" "$BODY_FILE"; then
  echo "PASS  diff contains edited line"
else
  echo "FAIL  diff missing edited line"; cat "$BODY_FILE"; echo; fail=1
fi

# Wait for background indexing (embeddings call to mock_openai.py) then search.
SEARCH_OK=0
for _ in $(seq 1 30); do
  CODE=$(curl -s -o "$BODY_FILE" -w '%{http_code}' "${AUTH[@]}" "${JSON[@]}" \
    -d "{\"query\":\"When does the Quokka release ship?\",\"space_ids\":[\"${SPACE_ID}\"],\"limit\":5}" \
    "$BASE/v2/retrieval/search")
  if [ "$CODE" = "200" ] && grep -q "$V2" "$BODY_FILE"; then
    SEARCH_OK=1
    break
  fi
  sleep 1
done
if [ "$SEARCH_OK" = "1" ]; then
  echo "PASS  semantic search indexed edited version (200)"
else
  echo "FAIL  semantic search did not index edited version"
  cat "$BODY_FILE"; echo; fail=1
fi

# Ask a question answered through the mock OpenAI LLM endpoint.
check "cited answer via LLM" 200 "${AUTH[@]}" "${JSON[@]}" \
  -d "{\"question\":\"When does the Quokka release ship?\",\"space_ids\":[\"${SPACE_ID}\"]}" \
  "$BASE/v2/retrieval/answer"
if grep -q "Quokka" "$BODY_FILE"; then
  echo "PASS  answer grounded in indexed file"
else
  echo "FAIL  answer missing expected text"; cat "$BODY_FILE"; echo; fail=1
fi

# Verify Streamable HTTP MCP endpoint (/mcp).
check "MCP initialize" 200 "${AUTH[@]}" "${JSON[@]}" -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"smoke","version":"1.0"}}}' \
  "$BASE/mcp"
check "MCP tools/list" 200 "${AUTH[@]}" "${JSON[@]}" -H 'Accept: application/json, text/event-stream' \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}' \
  "$BASE/mcp"
if grep -q '"tools"' "$BODY_FILE"; then
  echo "PASS  MCP returned tool definitions"
else
  echo "FAIL  MCP tools/list missing tools"; cat "$BODY_FILE"; echo; fail=1
fi

# Verify clean SIGTERM shutdown.
START_STOP=$(python3 -c 'import time; print(int(time.time()*1000))')
docker stop -t 10 "$ENGINE_NAME" >/dev/null
END_STOP=$(python3 -c 'import time; print(int(time.time()*1000))')
EXIT_CODE=$(docker inspect -f '{{.State.ExitCode}}' "$ENGINE_NAME")
STOP_MS=$((END_STOP - START_STOP))
if [ "$EXIT_CODE" = "0" ]; then
  echo "PASS  clean SIGTERM shutdown (exit 0 in ${STOP_MS}ms)"
else
  echo "FAIL  SIGTERM shutdown exited with code $EXIT_CODE (${STOP_MS}ms)"
  fail=1
fi

if [ "$fail" = "0" ]; then
  echo "All checks passed."
else
  echo "Some checks failed."
  exit 1
fi
