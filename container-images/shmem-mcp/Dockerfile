# syntax=docker/dockerfile:1

ARG SHMEM_VERSION=0.3.48
ARG SHMEM_COMMIT=3d2e1d2baa3db210b02d2cafbc9a855f87891173

FROM golang:1.26-bookworm AS builder

ARG SHMEM_VERSION
ARG SHMEM_COMMIT

WORKDIR /src

# Fetch upstream shmem source at a pinned release commit.
RUN curl -fsSL "https://github.com/second-moment-ai/shmem/archive/${SHMEM_COMMIT}.tar.gz" \
    | tar -xz --strip-components=1

# Generate embedded docs required by go:embed, then compile shmem-mcp with SQLite FTS5.
RUN go run docs/generate.go \
    && CGO_ENABLED=1 go build -tags sqlite_fts5 -trimpath \
      -ldflags "-s -w -X main.version=${SHMEM_VERSION} -X main.commit=${SHMEM_COMMIT}" \
      -o /out/shmem-mcp ./cmd/shmem-mcp

# Compile the minimal fail-closed entrypoint that writes keys.json and execs shmem-mcp as PID 1.
COPY entrypoint.go /entrypoint/entrypoint.go
RUN CGO_ENABLED=0 go build -trimpath -ldflags "-s -w" \
      -o /out/shmem-entrypoint /entrypoint/entrypoint.go

FROM gcr.io/distroless/cc-debian12:nonroot

COPY --from=builder /out/shmem-mcp /usr/local/bin/shmem-mcp
COPY --from=builder /out/shmem-entrypoint /usr/local/bin/shmem-entrypoint

ENV HOME=/tmp \
    SHMEM_ROOT=/tmp/shmem

EXPOSE 80
STOPSIGNAL SIGTERM

ENTRYPOINT ["/usr/local/bin/shmem-entrypoint"]
