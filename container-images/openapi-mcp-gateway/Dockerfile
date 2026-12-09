# syntax=docker/dockerfile:1
# OpenAPI MCP Gateway on Vercel: fetches the pinned upstream release (v1.0.1),
# installs the wheel with [redis,oidc] extras into an isolated venv, and wraps
# startup in a minimal entrypoint that binds 0.0.0.0:$PORT, populates the public
# OAuth discovery URL from Vercel env vars, and wires Redis when REDIS_URL is set.

ARG GATEWAY_COMMIT=2873b894c9a1fd8de87a59cdb9aa1ebc7889a8f1

FROM python:3.13-slim AS builder
ARG GATEWAY_COMMIT

COPY --from=ghcr.io/astral-sh/uv:0.11.32 /uv /bin/uv

RUN apt-get update -qq \
 && apt-get install -qq -y --no-install-recommends git ca-certificates \
 && rm -rf /var/lib/apt/lists/*

WORKDIR /src
RUN git init -q . \
 && git remote add origin https://github.com/mroops0111/openapi-mcp-gateway.git \
 && git fetch -q --depth 1 origin "$GATEWAY_COMMIT" \
 && git checkout -q FETCH_HEAD

ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=0

RUN uv build --wheel --out-dir /dist \
 && wheel=$(ls /dist/openapi_mcp_gateway-*.whl) \
 && uv venv /opt/venv \
 && uv pip install --python /opt/venv/bin/python --no-cache "${wheel}[redis,oidc]"

FROM python:3.13-slim

COPY --from=builder /opt/venv /opt/venv
COPY config.yml /app/config/config.yml

RUN cat <<'EOF' > /usr/local/bin/vercel-entrypoint.sh
#!/bin/sh
set -eu

PORT="${PORT:-80}"
SOURCE_CONFIG="${GATEWAY_CONFIG:-/app/config/config.yml}"
RUNTIME_CONFIG="/tmp/gateway-config.yml"
LOG_LEVEL="${GATEWAY_LOG_LEVEL:-INFO}"

if [ ! -f "$SOURCE_CONFIG" ]; then
  echo "error: gateway config not found at $SOURCE_CONFIG" >&2
  exit 1
fi

/opt/venv/bin/python - "$SOURCE_CONFIG" "$RUNTIME_CONFIG" "$PORT" <<'PY'
import os
import sys
import yaml

src_path, dst_path, port_str = sys.argv[1], sys.argv[2], sys.argv[3]
with open(src_path, "r", encoding="utf-8") as fh:
    cfg = yaml.safe_load(fh) or {}

if not isinstance(cfg, dict):
    raise SystemExit(f"error: {src_path} must contain a YAML mapping")

cfg["host"] = "0.0.0.0"
cfg["port"] = int(port_str)

public_url = os.environ.get("GATEWAY_PUBLIC_URL", "").strip()
if not public_url and not cfg.get("url"):
    vercel_host = (
        os.environ.get("VERCEL_PROJECT_PRODUCTION_URL", "").strip()
        or os.environ.get("VERCEL_URL", "").strip()
    )
    if vercel_host:
        public_url = vercel_host if vercel_host.startswith(("http://", "https://")) else f"https://{vercel_host}"
if public_url:
    cfg["url"] = public_url.rstrip("/")

redis_url = (
    os.environ.get("REDIS_URL", "").strip()
    or os.environ.get("KV_URL", "").strip()
)
if redis_url and "store" not in cfg:
    cfg["store"] = {
        "type": "redis",
        "redis_url": redis_url,
        "key_prefix": os.environ.get("GATEWAY_REDIS_PREFIX", "mcp_gw"),
    }

base_url_override = os.environ.get("GATEWAY_UPSTREAM_BASE_URL", "").strip()
if base_url_override and isinstance(cfg.get("servers"), list):
    for server in cfg["servers"]:
        if isinstance(server, dict) and not server.get("base_url"):
            server["base_url"] = base_url_override

with open(dst_path, "w", encoding="utf-8") as fh:
    yaml.safe_dump(cfg, fh, sort_keys=False)
PY

# Resolve relative spec paths in config.yml against the source config's directory.
cd "$(dirname "$SOURCE_CONFIG")"

exec /opt/venv/bin/openapi-mcp-gateway serve \
  --config "$RUNTIME_CONFIG" \
  --host 0.0.0.0 \
  --port "$PORT" \
  --log-level "$LOG_LEVEL"
EOF
RUN chmod 0755 /usr/local/bin/vercel-entrypoint.sh

ENV PATH=/opt/venv/bin:$PATH \
    PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1 \
    PORT=80

RUN useradd --system --uid 10001 --no-create-home --shell /usr/sbin/nologin gateway
USER gateway

WORKDIR /app/config
EXPOSE 80
STOPSIGNAL SIGTERM
ENTRYPOINT ["/usr/local/bin/vercel-entrypoint.sh"]
