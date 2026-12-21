# Luxir on Vercel: fetch the pinned release binary, build a minimal bearer-auth proxy, ship on distroless.

ARG LUXIR_VERSION=0.1.0
ARG LUXIR_SHA256=26d010e83489d4d735ad4a44c110bb86f560c9534e01bf2ba32f53b5e0fd6327

# 1. Download and verify the pinned Luxir Linux x86_64 release binary.
FROM debian:bookworm-slim AS luxir
ARG LUXIR_VERSION
ARG LUXIR_SHA256
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /tmp/luxir
RUN curl -fLsS "https://github.com/luxir-search/luxir/releases/download/v${LUXIR_VERSION}/luxir-${LUXIR_VERSION}-linux-x86_64-v2.tar.gz" -o luxir.tar.gz \
 && echo "${LUXIR_SHA256}  luxir.tar.gz" | sha256sum -c - \
 && tar -xzf luxir.tar.gz \
 && install -D -m 0755 "luxir-${LUXIR_VERSION}-linux-x86_64-v2/luxir" /out/luxir

# 2. Build the stdlib-only Go entrypoint and bearer-token auth reverse proxy.
FROM golang:1.24-bookworm AS proxy
WORKDIR /src/proxy
COPY proxy/ ./
RUN CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o /out/luxir-proxy .

# 3. Minimal distroless runtime: glibc, libm, tzdata, CA certs, Luxir, and the proxy.
FROM gcr.io/distroless/base-debian12:nonroot
COPY --from=luxir /out/luxir /usr/local/bin/luxir
COPY --from=proxy /out/luxir-proxy /usr/local/bin/luxir-proxy

ENV PORT=80 \
    LUXIR_BACKEND=ram \
    LUXIR_DATA_DIR=/tmp/luxir \
    LUXIR_MAX_RAM_MB=512 \
    LUXIR_LOG_LEVEL=info

EXPOSE 80
ENTRYPOINT ["/usr/local/bin/luxir-proxy"]
