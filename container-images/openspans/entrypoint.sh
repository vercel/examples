#!/bin/sh
# Bootstrap OpenSpans configuration from environment variables for Vercel Container Runtime,
# then exec openspans as PID 1 so SIGTERM triggers immediate graceful drain.
set -eu

PORT="${PORT:-80}"
case "$PORT" in
  ''|*[!0-9]*)
    echo "error: invalid PORT: $PORT" >&2
    exit 1
    ;;
esac
if [ "$PORT" -lt 1 ] || [ "$PORT" -gt 65535 ]; then
  echo "error: PORT out of range (1-65535): $PORT" >&2
  exit 1
fi
export PORT

CONFIG_FILE="/tmp/openspans.yaml"

# Mode 1: Full YAML config supplied via OPENSPANS_CONFIG_YAML.
if [ -n "${OPENSPANS_CONFIG_YAML:-}" ]; then
  printf '%s\n' "$OPENSPANS_CONFIG_YAML" > "$CONFIG_FILE"
  exec /usr/local/bin/openspans run --config "$CONFIG_FILE"
fi

# Mode 2: Explicit config file path via OPENSPANS_CONFIG.
if [ -n "${OPENSPANS_CONFIG:-}" ]; then
  exec /usr/local/bin/openspans run --config "$OPENSPANS_CONFIG"
fi

# Mode 3: Quick-start via OPENSPANS_DESTINATIONS + OPENSPANS_KEY.
if [ -z "${OPENSPANS_DESTINATIONS:-}" ]; then
  echo "error: set OPENSPANS_DESTINATIONS (name=url,name=url) or OPENSPANS_CONFIG_YAML" >&2
  exit 1
fi

if [ -z "${OPENSPANS_KEY:-}" ]; then
  echo "error: OPENSPANS_KEY is required (at least 16 characters, e.g. openssl rand -hex 32)" >&2
  exit 1
fi

ACK_MODE="${OPENSPANS_ACK_MODE:-delivered}"
case "$ACK_MODE" in
  delivered|received) ;;
  *)
    echo "error: OPENSPANS_ACK_MODE must be 'delivered' or 'received' (got: $ACK_MODE)" >&2
    exit 1
    ;;
esac
ACK_TIMEOUT="${OPENSPANS_ACK_TIMEOUT:-10s}"
ALLOW_PRIVATE_GLOBAL="${OPENSPANS_ALLOW_PRIVATE:-false}"

# Pick loopback ports for internal listeners so they never collide with $PORT.
GRPC_PORT=14317
ADMIN_PORT=18888
METRICS_PORT=19464
[ "$PORT" -eq "$GRPC_PORT" ] && GRPC_PORT=24317
[ "$PORT" -eq "$ADMIN_PORT" ] && ADMIN_PORT=28888
[ "$PORT" -eq "$METRICS_PORT" ] && METRICS_PORT=29464

{
  printf 'server:\n'
  printf '  otlp_http: "0.0.0.0:%s"\n' "$PORT"
  printf '  otlp_grpc: "127.0.0.1:%s"\n' "$GRPC_PORT"
  printf '  admin: "127.0.0.1:%s"\n' "$ADMIN_PORT"
  printf '  metrics: "127.0.0.1:%s"\n' "$METRICS_PORT"
  printf 'shutdown:\n'
  printf '  grace: "0s"\n'
  printf '  drain: "15s"\n'
  printf 'ingest:\n'
  printf '  ack:\n'
  printf '    mode: %s\n' "$ACK_MODE"
  printf '    timeout: "%s"\n' "$ACK_TIMEOUT"
  printf 'destinations:\n'
} > "$CONFIG_FILE"

DEST_NAMES=""
OLD_IFS="$IFS"
IFS=","
set -f
for raw_item in $OPENSPANS_DESTINATIONS; do
  item=$(printf '%s' "$raw_item" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
  [ -z "$item" ] && continue

  case "$item" in
    *=*)
      name=$(printf '%s' "${item%%=*}" | tr '[:upper:]' '[:lower:]' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
      url=$(printf '%s' "${item#*=}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')
      ;;
    *)
      echo "error: OPENSPANS_DESTINATIONS entry must be name=url" >&2
      exit 1
      ;;
  esac

  case "$name" in
    ''|*[!a-z0-9_-]*)
      echo "error: invalid destination name '$name' (use a-z, 0-9, _, -)" >&2
      exit 1
      ;;
  esac
  if [ -z "$url" ]; then
    echo "error: destination '$name' is missing a URL" >&2
    exit 1
  fi

  allow_private="false"
  case "$ALLOW_PRIVATE_GLOBAL" in
    true|1|yes|TRUE) allow_private="true" ;;
  esac
  case "$url" in
    http://*) allow_private="true" ;;
  esac

  escaped_url=$(printf '%s' "$url" | sed 's/\\/\\\\/g; s/"/\\"/g')
  {
    printf '  %s:\n' "$name"
    printf '    preset: otel_collector\n'
    printf '    url: "%s"\n' "$escaped_url"
    printf '    logs: true\n'
    if [ "$ACK_MODE" = "delivered" ]; then
      printf '    required: true\n'
    fi
    if [ "$allow_private" = "true" ]; then
      printf '    allow_private: true\n'
    fi
  } >> "$CONFIG_FILE"

  if [ -z "$DEST_NAMES" ]; then
    DEST_NAMES="$name"
  else
    DEST_NAMES="$DEST_NAMES, $name"
  fi
done
set +f
IFS="$OLD_IFS"

if [ -z "$DEST_NAMES" ]; then
  echo "error: OPENSPANS_DESTINATIONS contained no valid name=url entries" >&2
  exit 1
fi

{
  printf 'routing:\n'
  printf '  default:\n'
  printf '    to: [%s]\n' "$DEST_NAMES"
} >> "$CONFIG_FILE"

exec /usr/local/bin/openspans run --config "$CONFIG_FILE"
