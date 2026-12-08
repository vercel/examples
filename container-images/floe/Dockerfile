# syntax=docker/dockerfile:1
# Floe on Vercel: fetch the pinned upstream commit, compile floe-server, and wrap it
# with a minimal POSIX entrypoint that binds 0.0.0.0:$PORT, maps S3/R2 env vars, and
# translates SIGTERM into SIGINT for clean Axum shutdown.

ARG FLOE_COMMIT=ee425be8e58cbf4f076d43768475faa38c4e1286

FROM rust:1-bookworm AS builder
ARG FLOE_COMMIT
WORKDIR /src
RUN git init -q . \
 && git remote add origin https://github.com/richardyliu/FloeDB.git \
 && git fetch -q --depth 1 origin "$FLOE_COMMIT" \
 && git checkout -q FETCH_HEAD
RUN cargo build --release --locked -p floe-server

FROM debian:bookworm-slim
RUN apt-get update -qq \
 && apt-get install -qq -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/*

COPY --from=builder /src/target/release/floe-server /usr/local/bin/floe-server

RUN cat <<'EOF' > /usr/local/bin/vercel-entrypoint.sh
#!/bin/sh
set -eu

PORT="${PORT:-80}"
STORAGE="${FLOE_STORAGE:-s3}"
NVME_DIR="${FLOE_NVME_DIR:-/tmp/floe-nvme}"
RAM_CACHE_MB="${FLOE_RAM_CACHE_MB:-256}"
NVME_CACHE_MB="${FLOE_NVME_CACHE_MB:-512}"
INDEXER_INTERVAL_MS="${FLOE_INDEXER_INTERVAL_MS:-500}"

mkdir -p "$NVME_DIR"

set -- /usr/local/bin/floe-server \
  --mode http \
  --bind "0.0.0.0:${PORT}" \
  --storage "$STORAGE" \
  --nvme-dir "$NVME_DIR" \
  --ram-cache-mb "$RAM_CACHE_MB" \
  --nvme-cache-mb "$NVME_CACHE_MB" \
  --indexer-interval-ms "$INDEXER_INTERVAL_MS"

case "$STORAGE" in
  s3)
    BUCKET="${FLOE_S3_BUCKET:-${AWS_S3_BUCKET:-${BUCKET_NAME:-}}}"
    if [ -z "$BUCKET" ]; then
      echo "error: FLOE_S3_BUCKET (or AWS_S3_BUCKET / BUCKET_NAME) must be set when FLOE_STORAGE=s3" >&2
      exit 1
    fi
    ENDPOINT="${FLOE_S3_ENDPOINT:-${AWS_ENDPOINT_URL_S3:-${AWS_ENDPOINT_URL:-}}}"
    REGION="${FLOE_S3_REGION:-${AWS_REGION:-${AWS_DEFAULT_REGION:-us-east-1}}}"
    ACCESS_KEY="${FLOE_S3_ACCESS_KEY:-${AWS_ACCESS_KEY_ID:-}}"
    SECRET_KEY="${FLOE_S3_SECRET_KEY:-${AWS_SECRET_ACCESS_KEY:-}}"

    set -- "$@" --s3-bucket "$BUCKET" --s3-region "$REGION"
    [ -n "$ENDPOINT" ] && set -- "$@" --s3-endpoint "$ENDPOINT"
    [ -n "$ACCESS_KEY" ] && set -- "$@" --s3-access-key "$ACCESS_KEY"
    [ -n "$SECRET_KEY" ] && set -- "$@" --s3-secret-key "$SECRET_KEY"
    ;;
  localfs)
    DATA_DIR="${FLOE_DATA_DIR:-/tmp/floe-data}"
    mkdir -p "$DATA_DIR"
    set -- "$@" --data-dir "$DATA_DIR"
    ;;
  memory)
    ;;
  *)
    echo "error: unsupported FLOE_STORAGE '$STORAGE' (expected s3, localfs, or memory)" >&2
    exit 1
    ;;
esac

# floe-server listens for SIGINT (tokio::signal::ctrl_c) for graceful shutdown.
# Forward Vercel's SIGTERM as SIGINT so Axum and the background indexer exit cleanly.
"$@" &
CHILD=$!

forward_signal() {
  kill -INT "$CHILD" 2>/dev/null || true
}
trap forward_signal TERM INT

rc=0
while :; do
  if wait "$CHILD"; then
    rc=0
    break
  else
    rc=$?
    if ! kill -0 "$CHILD" 2>/dev/null; then
      break
    fi
  fi
done
exit "$rc"
EOF
RUN chmod 0755 /usr/local/bin/vercel-entrypoint.sh

ENV PORT=80
USER 65532:65532
EXPOSE 80
STOPSIGNAL SIGTERM
ENTRYPOINT ["/usr/local/bin/vercel-entrypoint.sh"]
