#!/usr/bin/env bash
# Smoke-test the musql-cloud container image against a local mock OpenAI server.
# No real API keys or external services are used.
# Usage (from this example's folder, after `docker build -t musql-cloud-on-vercel .`):
#   bash ./local-test/smoke-test.sh
set -euo pipefail

IMAGE=${IMAGE:-musql-cloud-on-vercel}
SERVER_PORT=${SERVER_PORT:-8080}
MOCK_PORT=${MOCK_PORT:-9999}
ADMIN_EMAIL=${ADMIN_EMAIL:-admin@example.com}
ADMIN_PASSWORD=${ADMIN_PASSWORD:-test-admin-secret}
HERE=$(cd "$(dirname "$0")" && pwd)
BASE="http://localhost:${SERVER_PORT}"
BODY_FILE="/tmp/musql-smoke-body-$$"
MOCK_LOG="/tmp/musql-smoke-mock-$$"

NAME="musql-smoke-$$"
RO_NAME="musql-smoke-ro-$$"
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

# 1. Startup fails closed when required admin env vars are missing.
if docker run --rm "$IMAGE" >/dev/null 2>&1; then
  fail_msg "rejects missing admin credentials at startup (expected non-zero exit)"
else
  pass "rejects missing admin credentials at startup"
fi

# 2. Start local mock OpenAI upstream and musql-cloud container.
python3 "$HERE/mock_openai.py" "$MOCK_PORT" >"$MOCK_LOG" 2>&1 &
MOCK_PID=$!

if [ "$(uname)" = Linux ]; then
  NET=(--network host)
  AI_BASE="http://127.0.0.1:${MOCK_PORT}/v1"
else
  NET=(-p "${SERVER_PORT}:${SERVER_PORT}")
  AI_BASE="http://host.docker.internal:${MOCK_PORT}/v1"
fi

docker run -d --name "$NAME" "${NET[@]}" \
  -e PORT="$SERVER_PORT" \
  -e MUSQL_ADMIN_EMAIL="$ADMIN_EMAIL" \
  -e MUSQL_ADMIN_PASSWORD="$ADMIN_PASSWORD" \
  -e MUSQL_PUBLIC_URL="$BASE" \
  -e MUSQL_AI_PROVIDER=openai \
  -e MUSQL_AI_MODEL=gpt-mock \
  -e MUSQL_AI_API_KEY=sk-mock-upstream \
  -e MUSQL_AI_BASE_URL="$AI_BASE" \
  "$IMAGE" >/dev/null

ready=0
for _ in $(seq 1 40); do
  if curl -sf "$BASE/.well-known/openid-configuration" >/dev/null 2>&1; then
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

# 3. OIDC discovery, JWKS, root redirect, and web console.
check "OIDC discovery" 200 "$BASE/.well-known/openid-configuration"
grep -q "\"issuer\":\"${BASE}\"" "$BODY_FILE" \
  && pass "OIDC discovery issuer matches MUSQL_PUBLIC_URL" \
  || fail_msg "OIDC discovery issuer mismatch"

check "OIDC JWKS" 200 "$BASE/oidc/jwks"
grep -q '"crv":"Ed25519"' "$BODY_FILE" \
  && pass "OIDC JWKS exposes Ed25519 signing key" \
  || fail_msg "OIDC JWKS missing Ed25519 key"

check "root redirects to console" 302 "$BASE/"
check "web console" 200 "$BASE/console/"
grep -qi '<html' "$BODY_FILE" \
  && pass "web console returns HTML" \
  || fail_msg "web console did not return HTML"

# 4. Unauthenticated ConnectRPC call is rejected.
check "rejects unauthenticated ConnectRPC call" 401 \
  -H 'content-type: application/json' \
  -d '{}' \
  "$BASE/cloud.v1.OrgService/List"

# 5. Sign in via OIDC Authorization Code + PKCE (S256) using Python stdlib.
ACCESS_TOKEN=$(python3 - "$BASE" "$ADMIN_EMAIL" "$ADMIN_PASSWORD" <<'PY'
import base64, hashlib, http.cookiejar, json, re, sys, urllib.parse, urllib.request

base, email, password = sys.argv[1], sys.argv[2], sys.argv[3]
jar = http.cookiejar.CookieJar()

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar), NoRedirect())

def req(method, url, data=None, headers=None):
    r = urllib.request.Request(url, data=data, headers=headers or {}, method=method)
    try:
        resp = opener.open(r, timeout=10)
        return resp.status, resp.headers, resp.read().decode("utf-8", errors="replace")
    except urllib.error.HTTPError as e:
        return e.code, e.headers, e.read().decode("utf-8", errors="replace")

verifier = "v" * 50
challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
redirect_uri = base + "/console/callback"
auth_params = urllib.parse.urlencode({
    "client_id": "console",
    "redirect_uri": redirect_uri,
    "response_type": "code",
    "scope": "openid email",
    "code_challenge": challenge,
    "code_challenge_method": "S256",
    "state": "smoke",
    "nonce": "n0",
})
auth_url = f"{base}/oidc/authorize?{auth_params}"
code, hdrs, _ = req("GET", auth_url)
assert code == 302, f"expected 302 from /oidc/authorize, got {code}"
login_loc = hdrs.get("Location", "")
next_path = urllib.parse.parse_qs(urllib.parse.urlparse(login_loc).query)["next"][0]

code, _, login_html = req("GET", base + login_loc)
assert code == 200, f"expected 200 from /login, got {code}"
m = re.search(r'name="csrf"\s+value="([^"]+)"', login_html)
assert m, "csrf token not found on /login page"
csrf = m.group(1)

form = urllib.parse.urlencode({
    "email": email,
    "password": password,
    "next": next_path,
    "csrf": csrf,
}).encode()
code, hdrs, _ = req("POST", base + "/login", data=form, headers={"Content-Type": "application/x-www-form-urlencoded"})
assert code == 303, f"expected 303 from POST /login, got {code}"

code, hdrs, _ = req("GET", base + hdrs.get("Location", ""))
assert code == 302, f"expected 302 after login authorize, got {code}"
cb_loc = hdrs.get("Location", "")
auth_code = urllib.parse.parse_qs(urllib.parse.urlparse(cb_loc).query)["code"][0]

tok_form = urllib.parse.urlencode({
    "grant_type": "authorization_code",
    "client_id": "console",
    "code": auth_code,
    "redirect_uri": redirect_uri,
    "code_verifier": verifier,
}).encode()
code, _, tok_body = req("POST", base + "/oidc/token", data=tok_form, headers={"Content-Type": "application/x-www-form-urlencoded"})
assert code == 200, f"expected 200 from /oidc/token, got {code}: {tok_body}"
print(json.loads(tok_body)["access_token"])
PY
)

if [ -n "$ACCESS_TOKEN" ]; then
  pass "OIDC PKCE login returns access token"
else
  fail_msg "OIDC PKCE login failed"
  exit 1
fi

AUTH=(-H "Authorization: Bearer ${ACCESS_TOKEN}")
JSON=(-H 'content-type: application/json')

# 6. Create org, create database, and mint a database Hrana token via ConnectRPC.
check "create org via ConnectRPC" 200 "${AUTH[@]}" "${JSON[@]}" \
  -d '{"slug":"demo","name":"Demo Org"}' \
  "$BASE/cloud.v1.OrgService/Create"

check "create database via ConnectRPC" 200 "${AUTH[@]}" "${JSON[@]}" \
  -d '{"org":"demo","name":"app"}' \
  "$BASE/cloud.v1.DatabaseService/Create"
python3 - "$BODY_FILE" "$BASE" <<'PY' && pass "database response includes Hrana URL" || fail_msg "database response missing Hrana URL"
import json, sys
data = json.load(open(sys.argv[1]))
want = sys.argv[2] + "/db/demo/app/"
got = data.get("database", {}).get("url")
assert got == want, f"got {got!r}, want {want!r}"
PY

check "create database token via ConnectRPC" 200 "${AUTH[@]}" "${JSON[@]}" \
  -d '{"org":"demo","name":"app"}' \
  "$BASE/cloud.v1.DatabaseService/CreateToken"

DB_TOKEN=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["token"])' "$BODY_FILE")

# 7. Hrana HTTP SQL execution (reject unauthenticated, then CREATE/INSERT/SELECT).
check "rejects unauthenticated Hrana request" 401 "${JSON[@]}" \
  -d '{"requests":[{"type":"execute","stmt":{"sql":"SELECT 1"}},{"type":"close"}]}' \
  "$BASE/db/demo/app/v2/pipeline"

check "Hrana CREATE TABLE and INSERT" 200 \
  -H "Authorization: Bearer ${DB_TOKEN}" "${JSON[@]}" \
  -d '{"requests":[{"type":"execute","stmt":{"sql":"CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, score INTEGER)"}},{"type":"execute","stmt":{"sql":"INSERT INTO items VALUES (1, '\''alpha'\'', 42), (2, '\''beta'\'', 99)"}},{"type":"close"}]}' \
  "$BASE/db/demo/app/v2/pipeline"

check "Hrana SELECT query" 200 \
  -H "Authorization: Bearer ${DB_TOKEN}" "${JSON[@]}" \
  -d '{"requests":[{"type":"execute","stmt":{"sql":"SELECT name, score FROM items WHERE score > 50"}},{"type":"close"}]}' \
  "$BASE/db/demo/app/v2/pipeline"

python3 - "$BODY_FILE" <<'PY' && pass "Hrana SELECT returns expected row (beta, 99)" || fail_msg "Hrana SELECT payload mismatch"
import json, sys
data = json.load(open(sys.argv[1]))
rows = data["results"][0]["response"]["result"]["rows"]
assert len(rows) == 1, f"unexpected row count: {rows}"
vals = [c.get("value") for c in rows[0]]
assert vals == ["beta", "99"], f"unexpected row values: {vals}"
PY

# 8. AI SQL generation against local mock OpenAI upstream (with EXPLAIN validation).
check "AI SQL GenerateSQL against mock OpenAI" 200 "${AUTH[@]}" "${JSON[@]}" \
  -d '{"org":"demo","database":"app","prompt":"List items with score above 50"}' \
  "$BASE/cloud.v1.AIService/GenerateSQL"

grep -q 'SELECT name, score FROM items WHERE score > 50' "$BODY_FILE" \
  && pass "AI SQL returns EXPLAIN-validated query" \
  || fail_msg "AI SQL response missing expected SQL"

cat "$MOCK_LOG"
grep -q 'auth=Bearer sk-mock-upstr' "$MOCK_LOG" \
  && pass "AI SQL upstream received configured provider key" \
  || fail_msg "AI SQL upstream did not receive expected provider key"

# 9. Clean SIGTERM shutdown.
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

# 10. Default PORT=80 on read-only rootfs with VERCEL_PROJECT_PRODUCTION_URL.
docker run -d --name "$RO_NAME" \
  --read-only \
  --tmpfs /tmp:rw,nosuid,size=256m \
  -p 18080:80 \
  -e MUSQL_ADMIN_EMAIL="$ADMIN_EMAIL" \
  -e MUSQL_ADMIN_PASSWORD="$ADMIN_PASSWORD" \
  -e VERCEL_PROJECT_PRODUCTION_URL=musql-demo.vercel.app \
  "$IMAGE" >/dev/null

ro_ready=0
for _ in $(seq 1 40); do
  if curl -sf "http://localhost:18080/.well-known/openid-configuration" -o "$BODY_FILE" 2>/dev/null; then
    ro_ready=1
    break
  fi
  sleep 0.25
done

if [ "$ro_ready" = 1 ] && grep -q '"issuer":"https://musql-demo.vercel.app"' "$BODY_FILE"; then
  pass "default PORT=80 on read-only rootfs with VERCEL_PROJECT_PRODUCTION_URL (200)"
else
  fail_msg "default PORT=80 on read-only rootfs failed"
  docker logs "$RO_NAME" || true
fi

[ "$fail" = 0 ] && echo "All checks passed." || { echo "Some checks failed."; exit 1; }
