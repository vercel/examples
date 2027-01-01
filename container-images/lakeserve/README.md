---
name: Contrast Lakeserve on Vercel
slug: lakeserve-container
description: Run Contrast Lakeserve, an open-source Rust SQL engine for Apache Iceberg and Parquet, on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/lakeserve
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/lakeserve&project-name=lakeserve&repository-name=lakeserve&env=LAKESERVE_PASSWORD
publisher: Vercel
relatedTemplates:
  - container-images-demo
---

# Contrast Lakeserve on Vercel

Run [Contrast Lakeserve](https://github.com/contrastdata/lakeserve), an open-source Rust SQL analytics engine over Apache Iceberg, Parquet, CSV, JSON, and Arrow files, on [Vercel Functions](https://vercel.com/docs/functions) using the [Container runtime](https://vercel.com/docs/functions/runtimes/container).

This example ships no upstream source code. The root [`Dockerfile`](./Dockerfile) downloads the pinned `v0.2.0` Linux release binary (`amd64` or `arm64`), verifies its SHA-256 checksum, and runs a single-node `lakeserve coordinator` on `debian:bookworm-slim` (about 430 MB, running as non-root UID `65534`). [`vercel.json`](./vercel.json) sets `"framework": "container"` so Vercel selects the Container preset even with `package.json` present.

The container entrypoint:

- Fails closed if `LAKESERVE_PASSWORD` is unset and hashes it at startup with `lakeserve password --file /tmp/lakeserve.passwd`.
- Binds the Web UI (`GET /`) and JSON SQL endpoint (`POST /v1/query`) on `0.0.0.0:$PORT` (defaulting to port `80`, matching Vercel's Container runtime), while keeping the Spark Connect gRPC listener loopback-only (`127.0.0.1:15002`).
- Derives `--http-allowed-host` from `LAKESERVE_HTTP_ALLOWED_HOST` or Vercel's `VERCEL_PROJECT_PRODUCTION_URL`, `VERCEL_URL`, and `VERCEL_BRANCH_URL` variables for DNS-rebinding protection.
- Disables the local NVMe disk block cache (`LAKESERVE_BLOCK_CACHE__DISK__PATH='""'`) and points spill files to writable `/tmp/lakeserve-spill`, compatible with read-only Function root filesystems.
- Uses `exec` so PID 1 is `lakeserve` and `SIGTERM` triggers Lakeserve's built-in graceful shutdown.

> This example pins `LAKESERVE_VERSION=v0.2.0` in [`Dockerfile`](./Dockerfile). Update that build arg to upgrade.

## How to use

Deploy with the button above, or from this folder with the Vercel CLI:

```bash
vercel env add LAKESERVE_PASSWORD
vercel deploy --prod
```

To query Iceberg tables in S3 or an Iceberg REST catalog, also configure `LAKESERVE_CATALOG__DEFAULT_CATALOG`, `LAKESERVE_CATALOG__LIST`, and AWS credentials (`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_REGION`).

Once deployed, open `https://<your-deployment>.vercel.app/` in a browser (sign in with any username and your `LAKESERVE_PASSWORD` via HTTP Basic auth) or run SQL over HTTP with Bearer auth:

```bash
curl -s -H "Authorization: Bearer $LAKESERVE_PASSWORD" \
  -d '{"sql": "SELECT 1 AS one"}' \
  https://<your-deployment>.vercel.app/v1/query
```

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Meaning |
| --- | --- | --- |
| `LAKESERVE_PASSWORD` | Yes | Password protecting `GET /` (Basic auth) and `POST /v1/query` (Bearer or Basic auth). Must be non-empty printable ASCII with no leading or trailing spaces. Startup fails if unset. |
| `LAKESERVE_HTTP_ALLOWED_HOST` | No | Comma-separated `Host` header allowlist (or `*` to allow any host). When unset, the entrypoint automatically allows `VERCEL_PROJECT_PRODUCTION_URL`, `VERCEL_URL`, and `VERCEL_BRANCH_URL` (plus loopback/IP). Set explicitly for additional custom domains. |
| `PORT` | No | Defaults to `80` in the image, matching Vercel's default Container runtime port. |
| `LAKESERVE_CATALOG__DEFAULT_CATALOG` | No | Name of the default catalog for unqualified table names. Defaults to Lakeserve's in-memory `spark_catalog` when unset. |
| `LAKESERVE_CATALOG__LIST` | No | Inline TOML list of Iceberg REST, AWS Glue, S3 warehouse (`iceberg_local`), or `memory` catalog definitions. See [Lakeserve catalogs](https://github.com/contrastdata/lakeserve/blob/main/docs/catalogs.md). |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_REGION` | No | Standard AWS credentials for S3 / S3-compatible object storage, S3 Tables, or AWS Glue catalogs (optionally paired with `AWS_ENDPOINT_URL` for S3-compatible stores such as Cloudflare R2). |
| `LAKESERVE_RUNTIME__READ_HTTP_URLS` | No | Defaults to `false`. Set to `true` to allow `read_parquet` / `read_csv` / `read_json` against HTTP/HTTPS URLs (enable only for trusted callers to avoid SSRF). |
| `LAKESERVE_MEMORY__LIMIT` | No | Optional memory cap in bytes (defaults to 80% of the container cgroup limit). |
| `LAKESERVE_TELEMETRY__EXPORT_TRACES` | No | Set to `true` with `LAKESERVE_TELEMETRY__EXPORTER__OTLP__ENDPOINT` and `LAKESERVE_TELEMETRY__EXPORTER__OTLP__PROTOCOL=http-json` to export OpenTelemetry traces. |

## Test locally

Requires Docker and Python 3. The smoke test runs the built image against a local stdlib-only HTTP server serving sample CSV and NDJSON files — no external cloud accounts or real secrets are needed.

```bash
docker build -t lakeserve-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output:

```text
PASS  rejects missing LAKESERVE_PASSWORD at startup
PASS  rejects unauthenticated GET / (401)
PASS  401 includes Basic WWW-Authenticate header
PASS  rejects unauthenticated POST /v1/query (401)
PASS  rejects disallowed Host header (403)
PASS  accepts allowed Host header (200)
PASS  serves web UI with Basic auth (200)
PASS  web UI returns HTML
PASS  executes SQL via POST /v1/query (200)
PASS  returns expected JSON columns, rows, and session UUID
PASS  creates temp view in session (200)
PASS  queries temp view in same session (200)
PASS  preserves temporary view across requests in session
MOCK HEAD /data/trips.csv bytes=98
MOCK HEAD /data/trips.csv bytes=98
MOCK GET /data/trips.csv bytes=98
MOCK HEAD /data/trips.csv bytes=98
MOCK GET /data/trips.csv bytes=98
PASS  queries mock CSV over HTTP (200)
PASS  aggregates mock CSV rows accurately
MOCK HEAD /data/events.jsonl bytes=141
MOCK HEAD /data/events.jsonl bytes=141
MOCK GET /data/events.jsonl bytes=141
MOCK HEAD /data/events.jsonl bytes=141
MOCK GET /data/events.jsonl bytes=141
PASS  queries mock NDJSON over HTTP (200)
PASS  aggregates mock NDJSON rows accurately
PASS  rejects invalid SQL (400)
PASS  returns 404 on unknown route (404)
PASS  clean SIGTERM shutdown (exit 0 in 1s)
PASS  default PORT=80 on read-only rootfs with VERCEL_PROJECT_PRODUCTION_URL (200)
All checks passed.
```

## Caveats

- **HTTP SQL and Web UI only (no Spark Connect gRPC or worker mesh).** Vercel Functions route HTTP traffic to `$PORT`, so this example exposes `GET /` and `POST /v1/query` from a single-node coordinator. Spark Connect gRPC (`15002`) and multi-node coordinator/worker clusters (`15010`/`15011`) require dedicated VMs or Kubernetes on a private network.
- **Ephemeral disk and per-instance sessions.** Vercel Functions have a read-only root filesystem with ephemeral `/tmp` scratch space and scale horizontally across instances. The disk block cache is disabled (`LAKESERVE_BLOCK_CACHE__DISK__PATH='""'`), so repeated queries fetch from object storage unless warm in memory, and in-memory temporary views or `memory` catalog tables are scoped to a single Function instance and lost on scale-in (5 minutes idle in production, 30 seconds in preview). Store durable tables in an external Iceberg REST catalog, AWS Glue, or S3/R2 bucket.
- **Function memory and duration limits.** Queries run within [Vercel Functions limits](https://vercel.com/docs/functions/limitations) (up to 2 GB / 1 vCPU on Hobby, up to 4 GB / 2 vCPU and 800s max duration on Pro and Enterprise). Very large analytical scans or joins that require multi-node NVMe clusters should run on dedicated hosts.
- **HTTP URL reads (`LAKESERVE_RUNTIME__READ_HTTP_URLS`).** Left disabled by default; enabling it allows authenticated callers to instruct the server to fetch arbitrary HTTP/HTTPS URLs.

## Learn more

- [Container Runtime on Vercel Functions](https://vercel.com/docs/functions/runtimes/container)
- [Deploy Rust on Vercel with Docker](https://vercel.com/kb/guide/deploy-rust-on-vercel-with-docker)
- [Lakeserve HTTP API documentation](https://github.com/contrastdata/lakeserve/blob/main/docs/http-api.md)
- [Lakeserve configuration reference](https://github.com/contrastdata/lakeserve/blob/main/docs/configuration.md)
