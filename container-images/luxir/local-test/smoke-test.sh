#!/usr/bin/env bash
# Smoke-test the Luxir container image locally. No real secrets or external APIs are used.
# Usage (from this example's folder, after `docker build -t luxir-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-luxir-on-vercel}
APP_PORT=${APP_PORT:-8080}
DEFAULT_PORT_HOST=${DEFAULT_PORT_HOST:-18080}
KEY=test-luxir-api-key
HERE=$(cd "$(dirname "$0")" && pwd)
BASE=http://127.0.0.1:$APP_PORT
BODY_FILE=$(mktemp)

NAME="luxir-smoke-$$"
NAME_PORT80="luxir-smoke-p80-$$"
NAME_NOKEY="luxir-smoke-nokey-$$"

cleanup() {
  docker rm -f "$NAME" "$NAME_PORT80" "$NAME_NOKEY" >/dev/null 2>&1 || true
  rm -f "$BODY_FILE"
}
trap cleanup EXIT

fail=0
pass() { echo "PASS  $1"; }
fail_check() { echo "FAIL  $1"; fail=1; }

check_http() { # name, expected HTTP status, curl args...
  local name=$1 want=$2; shift 2
  local got
  got=$(curl -sS -o "$BODY_FILE" -w '%{http_code}' "$@")
  if [ "$got" = "$want" ]; then
    pass "$name ($got)"
  else
    fail_check "$name (got $got, want $want)"
    cat "$BODY_FILE"; echo
  fi
}

check_json() { # label, verifier-name
  local label=$1 vname=$2
  if python3 "$HERE/verify_responses.py" "$vname" "$BODY_FILE"; then
    pass "$label"
  else
    fail_check "$label"
    cat "$BODY_FILE"; echo
  fi
}

# 1. Refuses to start when LUXIR_API_KEY is unset.
if docker run --name "$NAME_NOKEY" -e PORT="$APP_PORT" "$IMAGE" >/dev/null 2>&1; then
  fail_check "refuses startup without LUXIR_API_KEY (unexpected exit 0)"
else
  pass "refuses startup without LUXIR_API_KEY"
fi
docker rm -f "$NAME_NOKEY" >/dev/null 2>&1 || true

# 2. Start main container on APP_PORT with LUXIR_API_KEY.
docker run -d --name "$NAME" \
  -p "127.0.0.1:$APP_PORT:$APP_PORT" \
  -e PORT="$APP_PORT" \
  -e LUXIR_API_KEY="$KEY" \
  -e LUXIR_BACKEND=ram \
  -e LUXIR_MAX_RAM_MB=256 \
  "$IMAGE" >/dev/null

for _ in $(seq 1 40); do
  curl -sf "$BASE/health" >/dev/null 2>&1 && break
  sleep 0.25
done

JSON=(-H 'content-type: application/json')
AUTH=(-H "Authorization: Bearer $KEY")

check_http "health" 200 "$BASE/health"
check_json "health payload ok" health

check_http "rejects missing API key" 401 "${JSON[@]}" \
  -d '{"query":"*:*"}' "$BASE/collections/books/_search"

check_http "rejects invalid API key" 401 -H "Authorization: Bearer wrong-key" "${JSON[@]}" \
  -d '{"query":"*:*"}' "$BASE/collections/books/_search"

check_http "define cosine vector schema" 200 "${AUTH[@]}" "${JSON[@]}" \
  -d '{"fields":{"embedding_v":{"type":"vector","dims":3,"metric":"cosine"}}}' \
  "$BASE/collections/books/_schema"

check_http "index documents and commit" 200 "${AUTH[@]}" "${JSON[@]}" \
  -d '{
    "docs": [
      {"id": "b1", "title_t": "Dune", "author_name": "Frank Herbert", "genre_s": "sci-fi", "year_i": 1965, "price_f": 14.0, "embedding_v": [0.95, 0.05, 0.0]},
      {"id": "b2", "title_t": "Dune Messiah", "author_name": "Frank Herbert", "genre_s": "sci-fi", "year_i": 1969, "price_f": 12.0, "embedding_v": [0.90, 0.10, 0.0]},
      {"id": "b3", "title_t": "The Way of Kings", "author_name": "Brandon Sanderson", "genre_s": "fantasy", "year_i": 2010, "price_f": 18.0, "embedding_v": [0.05, 0.95, 0.0]}
    ],
    "commit": {}
  }' "$BASE/collections/books/_update"

check_http "full-text + range search" 200 "${AUTH[@]}" "${JSON[@]}" \
  -d '{"query":"title_t:dune AND year_i:>=1965","fields":["id","title_t","year_i"]}' \
  "$BASE/collections/books/_search"
check_json "full-text matches b1 and b2" fulltext

check_http "kNN vector search" 200 "${AUTH[@]}" "${JSON[@]}" \
  -d '{"query":{"knn":{"field":"embedding_v","query":[0.94,0.06,0.0],"k":3}},"limit":2,"get_scores":true,"fields":["id","title_t"]}' \
  "$BASE/collections/books/_search"
check_json "kNN ranks b1 first with scores" knn

check_http "faceted search with avg metric" 200 "${AUTH[@]}" "${JSON[@]}" \
  -d '{"query":"*:*","limit":0,"ops":{"by_genre":{"field_facet":{"field":"genre_s","limit":10,"ops":{"avg_price":"avg(price_f)"}}}}}' \
  "$BASE/collections/books/_search"
check_json "facet buckets and avg_price match" facets

check_http "streaming NDJSON bulk update" 200 "${AUTH[@]}" \
  -H 'content-type: application/x-ndjson' \
  --data-binary $'{"id":"b4","title_t":"Foundation","author_name":"Isaac Asimov","genre_s":"sci-fi","year_i":1951,"price_f":10.0,"embedding_v":[0.85,0.15,0.0]}\n' \
  "$BASE/collections/books/_update?commit=true"

check_http "search streamed document" 200 "${AUTH[@]}" "${JSON[@]}" \
  -d '{"query":"title_t:foundation","fields":["id","title_t"]}' \
  "$BASE/collections/books/_search"
check_json "streamed doc b4 is searchable" ndjson_search

check_http "node stats via X-API-Key" 200 -H "X-API-Key: $KEY" "$BASE/_stats"
check_json "node stats reports 4 live docs" stats

# 3. Clean SIGTERM shutdown (exit 0).
docker stop -t 10 "$NAME" >/dev/null
EXIT_CODE=$(docker inspect -f '{{.State.ExitCode}}' "$NAME")
if [ "$EXIT_CODE" = "0" ]; then
  pass "clean SIGTERM shutdown (exit 0)"
else
  fail_check "clean SIGTERM shutdown (got exit $EXIT_CODE, want 0)"
fi

# 4. Default PORT=80 + fs backend (/tmp/luxir) check as distroless non-root user.
docker run -d --name "$NAME_PORT80" \
  -p "127.0.0.1:$DEFAULT_PORT_HOST:80" \
  -e LUXIR_API_KEY="$KEY" \
  -e LUXIR_BACKEND=fs \
  -e LUXIR_MAX_RAM_MB=128 \
  "$IMAGE" >/dev/null

for _ in $(seq 1 40); do
  curl -sf "http://127.0.0.1:$DEFAULT_PORT_HOST/health" >/dev/null 2>&1 && break
  sleep 0.25
done
check_http "default PORT=80 health (fs backend)" 200 "http://127.0.0.1:$DEFAULT_PORT_HOST/health"

if [ "$fail" = "0" ]; then
  echo "All checks passed."
else
  echo "Some checks failed."
  exit 1
fi
