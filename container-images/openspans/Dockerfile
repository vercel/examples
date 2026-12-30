# OpenSpans on Vercel: build the pinned v1.0.0 Rust binary from upstream source, wrap with a POSIX env bootstrap, ship a minimal Alpine image.

ARG OPENSPANS_TAG=v1.0.0
ARG OPENSPANS_COMMIT=192214e0b05a0b7e72b32acd966887a7692784da

# 1. Fetch upstream source at the pinned release tag and compile a static musl release binary.
FROM rust:1.97-bookworm AS builder
ARG TARGETARCH
ARG OPENSPANS_COMMIT
RUN apt-get update \
 && apt-get install -y --no-install-recommends git musl-tools \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
RUN git init -q . \
 && git remote add origin https://github.com/openspans/openspans.git \
 && git fetch -q --depth 1 origin "$OPENSPANS_COMMIT" \
 && git checkout -q FETCH_HEAD
RUN set -eu; \
    case "${TARGETARCH:-$(dpkg --print-architecture)}" in \
      amd64) T=x86_64-unknown-linux-musl ;; \
      arm64) T=aarch64-unknown-linux-musl ;; \
      *) echo "unsupported TARGETARCH=${TARGETARCH:-unknown}" >&2; exit 1 ;; \
    esac; \
    rustup target add "$T"; \
    cargo build --release --locked -p openspans --target "$T"; \
    install -D "target/$T/release/openspans" /out/openspans

# 2. Runtime: minimal Alpine image with CA certificates, non-root user, static binary, and env-var bootstrap.
FROM alpine:3.21
RUN apk add --no-cache ca-certificates \
 && addgroup -S app \
 && adduser -S -D -H -u 10001 -G app app
WORKDIR /app
COPY --from=builder /out/openspans /usr/local/bin/openspans
COPY --chmod=0755 entrypoint.sh /app/entrypoint.sh
USER 10001:10001
# Vercel Functions running containers expect an HTTP listener on $PORT (default 80).
ENV PORT=80
ENTRYPOINT ["/app/entrypoint.sh"]
