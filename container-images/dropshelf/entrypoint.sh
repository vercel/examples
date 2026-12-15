#!/bin/sh
# Configure Dropshelf defaults for Vercel's Container Runtime, then exec dropshelf-server
# so it receives SIGTERM directly as PID 1.
set -eu

PORT="${PORT:-80}"

if [ -z "${DROPSHELF_SERVER_BASE_DOMAIN:-}" ]; then
  echo "error: DROPSHELF_SERVER_BASE_DOMAIN must be set (e.g. drop.example.com)" >&2
  exit 1
fi

if [ -z "${DROPSHELF_DATABASE_URL:-}" ]; then
  echo "error: DROPSHELF_DATABASE_URL must be set (Postgres 14+ connection URL)" >&2
  exit 1
fi

export DROPSHELF_SERVER_LISTEN="${DROPSHELF_SERVER_LISTEN:-0.0.0.0:${PORT}}"
export DROPSHELF_SERVER_PUBLIC_BASE_URL="${DROPSHELF_SERVER_PUBLIC_BASE_URL:-https://${DROPSHELF_SERVER_BASE_DOMAIN}}"
export DROPSHELF_SERVER_METRICS_LISTEN="${DROPSHELF_SERVER_METRICS_LISTEN:-127.0.0.1:9090}"

# Keep ephemeral disk writes inside /tmp and non-overlapping for the non-root container user.
export DROPSHELF_SERVER_SPOOL_DIR="${DROPSHELF_SERVER_SPOOL_DIR:-/tmp/dropshelf-spool}"
export DROPSHELF_CACHE_DIR="${DROPSHELF_CACHE_DIR:-/tmp/dropshelf-cache}"
export DROPSHELF_CACHE_MAX_BYTES="${DROPSHELF_CACHE_MAX_BYTES:-128MB}"

# Drain within Vercel Container Runtime's 30-second SIGTERM grace period (shutdown >= default).
export DROPSHELF_SERVER_TIMEOUTS_DEFAULT="${DROPSHELF_SERVER_TIMEOUTS_DEFAULT:-20s}"
export DROPSHELF_SERVER_TIMEOUTS_SHUTDOWN="${DROPSHELF_SERVER_TIMEOUTS_SHUTDOWN:-25s}"

# Match Vercel Functions' 4.5 MB request body limit by default.
export DROPSHELF_DEPLOY_MAX_ZIP_BYTES="${DROPSHELF_DEPLOY_MAX_ZIP_BYTES:-4MB}"

export DROPSHELF_LOG_FORMAT="${DROPSHELF_LOG_FORMAT:-json}"

mkdir -p "$DROPSHELF_SERVER_SPOOL_DIR" "$DROPSHELF_CACHE_DIR"

exec /usr/local/bin/dropshelf-server serve
