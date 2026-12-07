# syntax=docker/dockerfile:1
# musql cloud on Vercel: download the pinned Linux release archive, verify its SHA-256
# checksum against SHA256SUMS, and wrap it with a minimal POSIX entrypoint that renders
# /tmp/musql-cloud/config.yaml from environment variables.

ARG MUSQL_VERSION=v0.9.0

FROM debian:bookworm-slim AS fetch
ARG MUSQL_VERSION
ARG TARGETARCH
RUN apt-get update -qq \
 && apt-get install -qq -y --no-install-recommends ca-certificates curl tar \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /tmp/fetch
RUN set -eu; \
  case "$TARGETARCH" in \
    amd64|arm64) ARCH="$TARGETARCH" ;; \
    *) echo "Unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
  esac; \
  ARCHIVE="musql-cloud-linux-${ARCH}.tar.gz"; \
  BASE="https://github.com/samyfodil/musql/releases/download/${MUSQL_VERSION}"; \
  curl -fsSL -o "$ARCHIVE" "${BASE}/${ARCHIVE}"; \
  curl -fsSL -o SHA256SUMS "${BASE}/SHA256SUMS"; \
  grep "  ${ARCHIVE}\$" SHA256SUMS | sha256sum -c -; \
  tar -xzf "$ARCHIVE"; \
  install -d -m 0755 /out/usr/local/bin /out/opt/musql-cloud/console /out/usr/share/licenses/musql; \
  install -m 0755 "musql-cloud-linux-${ARCH}/musql-cloud" /out/usr/local/bin/musql-cloud; \
  install -m 0755 "musql-cloud-linux-${ARCH}/musql" /out/usr/local/bin/musql; \
  cp -R "musql-cloud-linux-${ARCH}/console/." /out/opt/musql-cloud/console/; \
  install -m 0644 "musql-cloud-linux-${ARCH}/LICENSE" /out/usr/share/licenses/musql/LICENSE

FROM debian:bookworm-slim
RUN apt-get update -qq \
 && apt-get install -qq -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/*

COPY --from=fetch /out/ /

RUN cat <<'EOF' > /usr/local/bin/vercel-entrypoint.sh
#!/bin/sh
set -eu

if [ -z "${MUSQL_ADMIN_EMAIL:-}" ] || [ -z "${MUSQL_ADMIN_PASSWORD:-}" ]; then
  echo "error: MUSQL_ADMIN_EMAIL and MUSQL_ADMIN_PASSWORD must be set" >&2
  exit 1
fi

PORT="${PORT:-80}"
DATA_DIR="${MUSQL_DATA_DIR:-/tmp/musql-cloud/data}"
CFG_DIR="/tmp/musql-cloud"
CFG_FILE="${CFG_DIR}/config.yaml"
NODE_NAME="${MUSQL_NODE_NAME:-node-1}"
NODE_LOCATION="${MUSQL_NODE_LOCATION:-local}"

if [ -n "${MUSQL_PUBLIC_URL:-}" ]; then
  PUBLIC_URL="$MUSQL_PUBLIC_URL"
elif [ -n "${VERCEL_PROJECT_PRODUCTION_URL:-}" ]; then
  PUBLIC_URL="https://${VERCEL_PROJECT_PRODUCTION_URL}"
elif [ -n "${VERCEL_URL:-}" ]; then
  PUBLIC_URL="https://${VERCEL_URL}"
else
  PUBLIC_URL="http://localhost:${PORT}"
fi

yaml_quote() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/''/g")"
}

mkdir -p "$CFG_DIR" "$DATA_DIR"

{
  printf 'listen: %s\n' "$(yaml_quote ":${PORT}")"
  printf 'public_url: %s\n' "$(yaml_quote "$PUBLIC_URL")"
  printf 'data_dir: %s\n' "$(yaml_quote "$DATA_DIR")"
  printf 'node:\n'
  printf '  name: %s\n' "$(yaml_quote "$NODE_NAME")"
  printf '  location: %s\n' "$(yaml_quote "$NODE_LOCATION")"
  printf 'console:\n'
  printf '  dir: "/opt/musql-cloud/console"\n'

  AI_PROVIDER="${MUSQL_AI_PROVIDER:-}"
  AI_API_KEY="${MUSQL_AI_API_KEY:-}"
  if [ -z "$AI_API_KEY" ]; then
    case "$AI_PROVIDER" in
      openai) AI_API_KEY="${OPENAI_API_KEY:-}" ;;
      anthropic) AI_API_KEY="${ANTHROPIC_API_KEY:-}" ;;
      openrouter) AI_API_KEY="${OPENROUTER_API_KEY:-}" ;;
    esac
  fi

  if [ -n "$AI_PROVIDER" ]; then
    printf 'ai:\n'
    printf '  provider: %s\n' "$(yaml_quote "$AI_PROVIDER")"
    if [ -n "${MUSQL_AI_MODEL:-}" ]; then
      printf '  model: %s\n' "$(yaml_quote "$MUSQL_AI_MODEL")"
    fi
    if [ -n "$AI_API_KEY" ]; then
      printf '  api_key: %s\n' "$(yaml_quote "$AI_API_KEY")"
    fi
    if [ -n "${MUSQL_AI_BASE_URL:-}" ]; then
      printf '  base_url: %s\n' "$(yaml_quote "$MUSQL_AI_BASE_URL")"
    fi
  fi
} > "$CFG_FILE"

if [ ! -f "${DATA_DIR}/state.musq" ]; then
  printf '%s\n' "$MUSQL_ADMIN_PASSWORD" | /usr/local/bin/musql-cloud init \
    -config "$CFG_FILE" \
    --admin-email "$MUSQL_ADMIN_EMAIL"
fi

exec /usr/local/bin/musql-cloud -config "$CFG_FILE"
EOF
RUN chmod 0755 /usr/local/bin/vercel-entrypoint.sh

ENV PORT=80
USER 65532:65532
EXPOSE 80
STOPSIGNAL SIGTERM
ENTRYPOINT ["/usr/local/bin/vercel-entrypoint.sh"]
