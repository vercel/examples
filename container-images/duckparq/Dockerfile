# duckparq on Vercel: fetch the pinned source, build the React UI, compile the Go + DuckDB binary, and pre-install DuckDB extensions.

# Pin a commit on main (the latest tagged release v0.1.0 predates recent query and MCP improvements).
ARG DUCKPARQ_COMMIT=4b5fbba03395c2d9a208ff129730127e97fb8869

# 1. Fetch duckparq source at the pinned commit.
FROM golang:1.26-bookworm AS source
ARG DUCKPARQ_COMMIT
WORKDIR /src
RUN git init -q . \
 && git remote add origin https://github.com/championswimmer/duckparq.git \
 && git fetch -q --depth 1 origin "$DUCKPARQ_COMMIT" \
 && git checkout -q FETCH_HEAD

# 2. Build the React + uPlot web dashboard.
FROM oven/bun:1 AS ui
WORKDIR /src/web
COPY --from=source /src/web/package.json /src/web/bun.lock ./
RUN bun install --frozen-lockfile
COPY --from=source /src/web/ ./
RUN bun run build

# 3. Compile the Go binary with CGO for embedded DuckDB and pre-install httpfs + ducklake extensions.
FROM source AS build
RUN apt-get update && apt-get install -y --no-install-recommends build-essential \
 && rm -rf /var/lib/apt/lists/*
RUN go mod download
RUN CGO_ENABLED=1 go build -o /out/duckparq ./cmd/duckparq
RUN DUCKPARQ_DUCKDB_EXTENSION_DIR=/out/extensions /out/duckparq -install-extensions

# 4. Minimal Debian runtime (matches the glibc used during compilation).
FROM debian:bookworm-slim
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates libstdc++6 \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /app
COPY --from=build /out/duckparq /app/duckparq
COPY --from=build /out/extensions /app/extensions
COPY --from=ui /src/web/dist /app/web/dist

# Leave DUCKPARQ_HTTP_ADDR unset so duckparq binds :$PORT (default 80 for Vercel Functions Container Runtime).
ENV PORT=80 \
    DUCKPARQ_STATIC_DIR=/app/web/dist \
    DUCKPARQ_DB_PATH=/tmp/duckparq/duckparq.duckdb \
    DUCKPARQ_DUCKDB_EXTENSION_DIR=/app/extensions

EXPOSE 80
ENTRYPOINT ["/app/duckparq"]
