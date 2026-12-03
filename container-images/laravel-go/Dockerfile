# Laravel Go on Vercel: fetch the pinned upstream release, build Vite/React/Inertia assets,
# compile the Go binary, and ship a minimal Alpine image running as non-root.

ARG LARAVEL_GO_VERSION=v0.1.1

# 1. Upstream Laravel Go starter at the pinned release tag.
FROM golang:1.27-bookworm AS source
ARG LARAVEL_GO_VERSION
WORKDIR /src
RUN git clone --depth 1 --branch "${LARAVEL_GO_VERSION}" https://github.com/laravel/go.git .

# 2. Frontend assets (Inertia + React + Tailwind v4 built via Vite+).
FROM node:22-bookworm-slim AS assets
WORKDIR /src
COPY --from=source /src/package.json /src/package-lock.json /src/vite.config.ts /src/tsconfig.json ./
COPY --from=source /src/resources ./resources
COPY --from=source /src/public ./public
RUN npm ci && npm run build

# 3. Static Go binary with embedded HTML views.
FROM source AS build
ENV CGO_ENABLED=0
RUN go build -trimpath -ldflags="-s -w" -o /out/laravel-go .

# 4. Minimal runtime image: CA certificates, timezone data, static binary, and built public assets.
FROM alpine:3.22
RUN apk add --no-cache ca-certificates tzdata \
 && adduser -D -u 65532 nonroot
WORKDIR /app
COPY --from=build --chown=65532:65532 /out/laravel-go /app/laravel-go
COPY --from=assets --chown=65532:65532 /src/public /app/public
USER nonroot

# Vercel routes container traffic to port 80 by default (or $PORT when configured).
# Stateless defaults ensure requests work cleanly across multiple Function instances.
ENV PORT=80 \
    APP_ENV=production \
    LOG_CHANNEL=stderr \
    SESSION_DRIVER=cookie \
    CACHE_STORE=memory \
    QUEUE_CONNECTION=sync

EXPOSE 80

# Derive APP_URL from Vercel system env vars when APP_URL is unset so Laravel's TrustHosts
# middleware accepts the deployment host. exec replaces the shell so SIGTERM reaches the server directly.
ENTRYPOINT ["/bin/sh", "-c", "if [ -z \"${APP_URL:-}\" ]; then if [ \"${VERCEL_ENV:-}\" = \"production\" ] && [ -n \"${VERCEL_PROJECT_PRODUCTION_URL:-}\" ]; then export APP_URL=\"https://${VERCEL_PROJECT_PRODUCTION_URL}\"; elif [ -n \"${VERCEL_URL:-}\" ]; then export APP_URL=\"https://${VERCEL_URL}\"; fi; fi; exec /app/laravel-go serve --host 0.0.0.0 --port \"${PORT:-80}\""]
