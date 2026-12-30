# Dropshelf on Vercel: fetch the pinned upstream release, build the embedded web dashboard,
# compile a static Go binary, and ship it in a minimal non-root Alpine image.

ARG DROPSHELF_REF=v0.2.0
ARG DROPSHELF_COMMIT=34797161a649fdf8beaef1545932d31af08a8d73

# 1. Fetch upstream source at the pinned release commit.
FROM golang:1.26.12 AS source
ARG DROPSHELF_COMMIT
WORKDIR /src
RUN git init -q . \
 && git remote add origin https://github.com/dropshelf/dropshelf.git \
 && git fetch -q --depth 1 origin "$DROPSHELF_COMMIT" \
 && git checkout -q FETCH_HEAD

# 2. Build the React/Vite dashboard embedded into the Go binary via //go:embed.
FROM node:26-alpine AS web
WORKDIR /src/web
COPY --from=source /src/web/package.json /src/web/package-lock.json /src/web/.npmrc ./
RUN npm ci --no-audit --no-fund
COPY --from=source /src/web/ ./
COPY --from=source /src/internal/serve/platform_runtime/ /src/internal/serve/platform_runtime/
RUN mkdir -p /src/internal/web/dist && npm run build

# 3. Compile the static dropshelf-server binary with the built dashboard embedded.
FROM source AS build
ARG DROPSHELF_REF
ARG DROPSHELF_COMMIT
COPY --from=web /src/internal/web/dist ./internal/web/dist
RUN CGO_ENABLED=0 go build -trimpath \
    -ldflags "-s -w -X github.com/dropshelf/dropshelf/internal/version.Version=${DROPSHELF_REF} -X github.com/dropshelf/dropshelf/internal/version.Commit=${DROPSHELF_COMMIT}" \
    -o /out/dropshelf-server ./cmd/dropshelf-server

# 4. Minimal non-root runtime with CA certificates and a thin /bin/sh entrypoint for $PORT mapping.
FROM alpine:3.21
RUN apk add --no-cache ca-certificates \
 && addgroup -g 10001 -S app \
 && adduser -u 10001 -S -G app -H -h /tmp app
COPY --from=build /out/dropshelf-server /usr/local/bin/dropshelf-server
COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh

USER 10001:10001
ENV HOME=/tmp PORT=80
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
