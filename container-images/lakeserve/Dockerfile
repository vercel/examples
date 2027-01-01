# Contrast Lakeserve on Vercel: fetch the pinned upstream Linux release binary, verify its SHA-256,
# and run a single-node HTTP SQL + Web UI coordinator as non-root on Debian Bookworm (glibc 2.36).

ARG LAKESERVE_VERSION=v0.2.0

# 1. Fetch and verify the pinned Lakeserve release binary for TARGETARCH.
FROM --platform=$BUILDPLATFORM debian:bookworm-slim AS fetch
ARG LAKESERVE_VERSION
ARG TARGETARCH
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /tmp/fetch
RUN set -eu; \
    case "$TARGETARCH" in \
      amd64) target="linux-x86_64" ;; \
      arm64) target="linux-aarch64" ;; \
      *) echo "Unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    base="https://github.com/contrastdata/lakeserve/releases/download/${LAKESERVE_VERSION}"; \
    archive="lakeserve-${target}.tar.gz"; \
    curl -fsSL "${base}/${archive}" -o "${archive}"; \
    curl -fsSL "${base}/${archive}.sha256" -o "${archive}.sha256"; \
    expected="$(cut -d ' ' -f 1 < "${archive}.sha256")"; \
    actual="$(sha256sum "${archive}" | cut -d ' ' -f 1)"; \
    if [ "$expected" != "$actual" ]; then \
      echo "SHA-256 mismatch for ${archive}: expected ${expected}, got ${actual}" >&2; \
      exit 1; \
    fi; \
    mkdir -p /out/doc; \
    tar -xzf "${archive}" -C /tmp/fetch; \
    mv /tmp/fetch/lakeserve /out/lakeserve; \
    chmod 755 /out/lakeserve; \
    for f in LICENSE NOTICE THIRD-PARTY-LICENSES.txt; do \
      if [ -f "/tmp/fetch/${f}" ]; then mv "/tmp/fetch/${f}" "/out/doc/${f}"; fi; \
    done

# 2. Minimal runtime image: glibc 2.36 (>= 2.34 required), CA certs, binary, and POSIX entrypoint.
FROM debian:bookworm-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/*
COPY --from=fetch /out/lakeserve /usr/local/bin/lakeserve
COPY --from=fetch /out/doc/ /usr/share/doc/lakeserve/

# Entrypoint: require LAKESERVE_PASSWORD, hash it to /tmp/lakeserve.passwd, derive allowed hosts
# from LAKESERVE_HTTP_ALLOWED_HOST or Vercel system env vars, and exec lakeserve as PID 1 so
# SIGTERM drains cleanly.
RUN printf '%s\n' \
  '#!/bin/sh' \
  'set -eu' \
  'if [ -z "${LAKESERVE_PASSWORD:-}" ]; then' \
  '  echo "Error: LAKESERVE_PASSWORD must be set before starting Lakeserve on a public interface." >&2' \
  '  exit 1' \
  'fi' \
  'mkdir -p /tmp/lakeserve-spill' \
  'rm -f /tmp/lakeserve.passwd' \
  '/usr/local/bin/lakeserve password --file /tmp/lakeserve.passwd' \
  'set -- coordinator \' \
  '  --address 127.0.0.1:15002 \' \
  '  --http-address "0.0.0.0:${PORT:-80}" \' \
  '  --password-file /tmp/lakeserve.passwd' \
  'if [ -n "${LAKESERVE_HTTP_ALLOWED_HOST:-}" ]; then' \
  '  OLD_IFS="$IFS"; IFS=,; for h in $LAKESERVE_HTTP_ALLOWED_HOST; do' \
  '    h="$(printf "%s" "$h" | tr -d " ")"' \
  '    [ -n "$h" ] && set -- "$@" --http-allowed-host "$h"' \
  '  done; IFS="$OLD_IFS"' \
  'else' \
  '  for v in "${VERCEL_PROJECT_PRODUCTION_URL:-}" "${VERCEL_URL:-}" "${VERCEL_BRANCH_URL:-}"; do' \
  '    [ -n "$v" ] && set -- "$@" --http-allowed-host "$v"' \
  '  done' \
  'fi' \
  'exec /usr/local/bin/lakeserve "$@"' \
  > /usr/local/bin/vercel-entrypoint.sh \
 && chmod 755 /usr/local/bin/vercel-entrypoint.sh

# Disable the local NVMe block cache (Vercel Functions disks are ephemeral) and put spill files
# under writable /tmp. Vercel routes HTTP traffic to port 80 by default (or $PORT when set).
ENV PORT=80 \
    TMPDIR=/tmp \
    LAKESERVE_BLOCK_CACHE__DISK__PATH='""' \
    LAKESERVE_RUNTIME__TEMPORARY_FILES__PATHS='["/tmp/lakeserve-spill"]' \
    RUST_LOG=info

USER 65534:65534
EXPOSE 80
ENTRYPOINT ["/usr/local/bin/vercel-entrypoint.sh"]
