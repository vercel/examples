#!/usr/bin/env bash
# Smoke-test the Floe container image against a local stdlib-only mock S3 server.
# No real cloud accounts or API keys are used.
# Usage (from this example's folder, after `docker build -t floe-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-floe-on-vercel}
SERVER_PORT=${SERVER_PORT:-8080}
MOCK_PORT=${MOCK_PORT:-9000}
BUCKET=${BUCKET:-floe-test-bucket}
HERE=$(cd "$(dirname "$0")" && pwd)
BASE="http://localhost:${SERVER_PORT}"
BODY_FILE="/tmp/floe-smoke-body-$$"
MOCK_LOG="/tmp/floe-smoke-s3-$$"

NAME="floe-smoke-$$"
RO_NAME="floe-smoke-ro-$$"
MOCK_PID=""

cleanup() {
  docker rm -f "$NAME" "$RO_NAME" >/dev/null 2>&1 || true
  [ -n "$MOCK_PID" ] && kill "$MOCK_PID" 2>/dev/null || true
  rm -f "$BODY_FILE" "$MOCK_LOG"
}
trap cleanup EXIT

fail=0
pass() { echo "PASS  $1"; }
fail_msg() { echo "FAIL  $1"; fail=1; }

check() { # name, expected HTTP status, curl args...
  local name=$1 want=$2; shift 2
  local got
  got=$(curl -s -o "$BODY_FILE" -w '%{http_code}' "$@")
  if [ "$got" = "$want" ]; then
    pass "$name ($got)"
  else
    fail_msg "$name (got $got, want $want)"
    cat "$BODY_FILE"
    echo
  fi
}

# 1. Fail closed when FLOE_STORAGE=s3 (default) and no bucket is configured.
if docker run --rm "$IMAGE" >/dev/null 2>&1; then
  fail_msg "rejects missing S3 bucket at startup (expected non-zero exit)"
else
  pass "rejects missing S3 bucket at startup"
fi

# 2. Start stdlib-only mock S3 server and Floe container.
python3 "$HERE/mock_s3.py" "$MOCK_PORT" >"$MOCK_LOG" 2>&1 &
MOCK_PID=$!

for _ in $(seq 1 30); do
  if curl -sf "http://127.0.0.1:${MOCK_PORT}/${BUCKET}?list-type=2" >/dev/null 2>&1; then
    break
  fi
  sleep 0.1
done

if [ "$(uname)" = Linux ]; then
  NET=(--network host)
  S3_ENDPOINT="http://127.0.0.1:${MOCK_PORT}"
else
  NET=(-p "${SERVER_PORT}:${SERVER_PORT}")
  S3_ENDPOINT="http://host.docker.internal:${MOCK_PORT}"
fi

docker run -d --name "$NAME" "${NET[@]}" \
  -e PORT="$SERVER_PORT" \
  -e FLOE_STORAGE=s3 \
  -e FLOE_S3_BUCKET="$BUCKET" \
  -e FLOE_S3_ENDPOINT="$S3_ENDPOINT" \
  -e FLOE_S3_REGION=us-east-1 \
  -e FLOE_S3_ACCESS_KEY=mock-access-key \
  -e FLOE_S3_SECRET_KEY=mock-secret-key \
  "$IMAGE" >/dev/null

ready=0
for _ in $(seq 1 40); do
  if curl -sf "$BASE/health" >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 0.25
done
if [ "$ready" != 1 ]; then
  echo "Container failed to become ready. Logs:"
  docker logs "$NAME" || true
  exit 1
fi

JSON=(-H 'content-type: application/json')

# 3. Health and invalid-namespace validation.
check "health endpoint" 200 "$BASE/health"
grep -q '"status":"ok"' "$BODY_FILE" \
  && pass "health returns ok" \
  || fail_msg "health body unexpected: $(cat "$BODY_FILE")"

check "missing namespace stats returns 404" 404 "$BASE/v1/namespaces/nonexistent/stats"

# 4. Upsert documents with schema (vector + BM25 FTS + filterable metadata) to mock S3.
check "upsert documents to S3 namespace" 200 "${JSON[@]}" \
  -d '{
    "schema": {
      "vector_dim": 4,
      "metric": "cosine",
      "attributes": {
        "title": { "type": "string", "filterable": true, "fts": true },
        "body": { "type": "string", "filterable": false, "fts": true },
        "category": { "type": "string", "filterable": true, "fts": false }
      }
    },
    "docs": [
      {
        "id": "doc-rust",
        "vector": [0.98, 0.10, 0.05, 0.01],
        "attributes": {
          "title": "Rust Serverless Search",
          "body": "Zero-consensus hybrid vector and BM25 search on S3 object storage",
          "category": "search"
        }
      },
      {
        "id": "doc-cache",
        "vector": [0.10, 0.98, 0.05, 0.01],
        "attributes": {
          "title": "Tiered NVMe Cache",
          "body": "Ephemeral RAM and NVMe caching with singleflight coalescing",
          "category": "storage"
        }
      },
      {
        "id": "doc-branch",
        "vector": [0.85, 0.15, 0.50, 0.02],
        "attributes": {
          "title": "Copy-on-Write Branching",
          "body": "Instant zero-copy namespace branches over immutable object segments",
          "category": "search"
        }
      }
    ]
  }' \
  "$BASE/v1/namespaces/docs/upsert"

# 5. Trigger index build and check namespace stats.
check "trigger index build" 200 -X POST "$BASE/v1/namespaces/docs/index"
check "namespace stats" 200 "$BASE/v1/namespaces/docs/stats"
python3 - "$BODY_FILE" <<'PY' && pass "stats confirm S3 WAL and index seq" || fail_msg "stats payload mismatch"
import json, sys
d = json.load(open(sys.argv[1]))
assert d["namespace"] == "docs", d
assert d["latest_wal_seq"] >= 1, d
assert d["indexed_wal_seq"] >= 1, d
PY

# 6. Vector search.
check "vector query" 200 "${JSON[@]}" \
  -d '{"vector":[0.99,0.08,0.04,0.01],"top_k":2,"include_attributes":true}' \
  "$BASE/v1/namespaces/docs/query"
python3 - "$BODY_FILE" <<'PY' && pass "vector query ranks doc-rust first" || fail_msg "vector query ranking mismatch"
import json, sys
hits = json.load(open(sys.argv[1]))["hits"]
assert len(hits) >= 1 and hits[0]["id"] == "doc-rust", hits
PY

# 7. Hybrid (vector + BM25 + metadata filter) search.
check "hybrid filtered query" 200 "${JSON[@]}" \
  -d '{
    "vector": [0.85, 0.15, 0.45, 0.02],
    "text_query": { "field": "body", "query": "branch" },
    "filter": { "Eq": ["category", "search"] },
    "top_k": 2,
    "include_attributes": true
  }' \
  "$BASE/v1/namespaces/docs/query"
python3 - "$BODY_FILE" <<'PY' && pass "hybrid filtered query returns search category hits only" || fail_msg "hybrid query mismatch"
import json, sys
hits = json.load(open(sys.argv[1]))["hits"]
assert len(hits) >= 1, hits
assert all(h["attributes"]["category"] == "search" for h in hits), hits
assert any(h["id"] == "doc-branch" for h in hits), hits
PY

# 8. Zero-copy CoW namespace branching and deletion.
check "create zero-copy branch" 201 "${JSON[@]}" \
  -d '{"dst_namespace":"docs-preview"}' \
  "$BASE/v1/namespaces/docs/branch"
check "query branched namespace" 200 "${JSON[@]}" \
  -d '{"vector":[0.10,0.98,0.05,0.01],"top_k":1,"include_attributes":true}' \
  "$BASE/v1/namespaces/docs-preview/query"
python3 - "$BODY_FILE" <<'PY' && pass "branch query returns doc-cache" || fail_msg "branch query mismatch"
import json, sys
hits = json.load(open(sys.argv[1]))["hits"]
assert len(hits) == 1 and hits[0]["id"] == "doc-cache", hits
PY
check "delete branched namespace" 200 -X DELETE "$BASE/v1/namespaces/docs-preview"
check "deleted branch stats returns 404" 404 "$BASE/v1/namespaces/docs-preview/stats"

# 9. Document tombstone deletion.
check "delete document from namespace" 200 "${JSON[@]}" \
  -d '{"ids":["doc-cache"]}' \
  "$BASE/v1/namespaces/docs/delete"
check "query confirms deleted document is absent" 200 "${JSON[@]}" \
  -d '{"vector":[0.10,0.98,0.05,0.01],"top_k":5,"consistency":"strong"}' \
  "$BASE/v1/namespaces/docs/query"
python3 - "$BODY_FILE" <<'PY' && pass "deleted doc-cache excluded from strong-consistency query" || fail_msg "deleted doc still returned"
import json, sys
ids = [h["id"] for h in json.load(open(sys.argv[1]))["hits"]]
assert "doc-cache" not in ids, ids
PY

# 10. Prometheus metrics and mock S3 verification.
check "Prometheus metrics endpoint" 200 "$BASE/metrics"
grep -q '^floe_query_requests_total ' "$BODY_FILE" \
  && pass "metrics expose floe_query_requests_total" \
  || fail_msg "metrics missing floe_query_requests_total"

grep -q 'MOCK_S3 PUT /floe-test-bucket/namespaces/docs/manifest.json -> 200 access_key=mock-access-key' "$MOCK_LOG" \
  && pass "mock S3 received authenticated CAS manifest writes" \
  || { fail_msg "mock S3 log missing expected manifest PUT"; tail -n 20 "$MOCK_LOG"; }

# 11. Clean SIGTERM shutdown (entrypoint translates SIGTERM -> SIGINT).
START_S=$(date +%s)
docker stop -t 10 "$NAME" >/dev/null
EXIT_CODE=$(docker inspect -f '{{.State.ExitCode}}' "$NAME")
END_S=$(date +%s)
ELAPSED=$((END_S - START_S))
if [ "$EXIT_CODE" = "0" ]; then
  pass "clean SIGTERM shutdown (exit 0 in ${ELAPSED}s)"
else
  fail_msg "SIGTERM shutdown exited with code ${EXIT_CODE}"
fi

# 12. Default PORT=80 on read-only rootfs with ephemeral /tmp cache.
docker run -d --name "$RO_NAME" \
  --read-only \
  --tmpfs /tmp:rw,nosuid,size=256m \
  -p 18080:80 \
  -e FLOE_STORAGE=s3 \
  -e FLOE_S3_BUCKET="$BUCKET" \
  -e FLOE_S3_ENDPOINT="http://127.0.0.1:${MOCK_PORT}" \
  -e FLOE_S3_REGION=us-east-1 \
  -e FLOE_S3_ACCESS_KEY=mock-access-key \
  -e FLOE_S3_SECRET_KEY=mock-secret-key \
  "$IMAGE" >/dev/null

ro_ready=0
for _ in $(seq 1 40); do
  if curl -sf "http://localhost:18080/health" -o "$BODY_FILE" 2>/dev/null; then
    ro_ready=1
    break
  fi
  sleep 0.25
done
if [ "$ro_ready" = 1 ] && grep -q '"status":"ok"' "$BODY_FILE"; then
  pass "default PORT=80 on read-only rootfs (200)"
else
  fail_msg "default PORT=80 on read-only rootfs failed"
  docker logs "$RO_NAME" || true
fi

[ "$fail" = 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
