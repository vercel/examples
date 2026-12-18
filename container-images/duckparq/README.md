---
name: duckparq on Vercel
slug: duckparq-container
description: Run duckparq, an open-source Go + DuckDB/DuckLake observability platform for OTLP and Datadog telemetry, on Vercel Functions with the Container Runtime.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/duckparq
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/duckparq&project-name=duckparq&repository-name=duckparq&env=DUCKPARQ_S3_ENDPOINT,DUCKPARQ_S3_BUCKET,DUCKPARQ_S3_ACCESS_KEY_ID,DUCKPARQ_S3_SECRET_ACCESS_KEY
publisher: Vercel
relatedTemplates:
  - container-images-demo
---

# duckparq on Vercel

Run [duckparq](https://github.com/championswimmer/duckparq), an open-source single-binary Go + embedded DuckDB/DuckLake observability platform, on [Vercel Functions](https://vercel.com/docs/functions) using the [Container Runtime](https://vercel.com/docs/functions/runtimes/container) (beta). It accepts OpenTelemetry (OTLP HTTP) and Datadog HTTP intake (traces, metrics, logs), commits day-partitioned Parquet files to S3-compatible object storage, serves a React + uPlot web dashboard, and exposes a read-only Streamable HTTP `/mcp` server for AI coding agents.

This example contains no upstream application code. The root [`Dockerfile`](./Dockerfile) fetches `duckparq` at a pinned commit (`4b5fbba`), builds the React + uPlot frontend with Bun, compiles the Go binary with CGO for embedded DuckDB, pre-installs the DuckDB `httpfs` and `ducklake` extensions into `/app/extensions`, and ships a minimal Debian slim runtime image (about 415 MB). Leaving `DUCKPARQ_HTTP_ADDR` unset lets `duckparq` bind `:$PORT` automatically (`PORT=80` by default, matching Vercel's Container Runtime).

> This example pins commit `4b5fbba03395c2d9a208ff129730127e97fb8869` from upstream `main`. Update `ARG DUCKPARQ_COMMIT` in [`Dockerfile`](./Dockerfile) to upgrade.

## How to deploy

Deploy with the button, or from this folder with the Vercel CLI:

```bash
vercel env add DUCKPARQ_S3_ENDPOINT
vercel env add DUCKPARQ_S3_BUCKET
vercel env add DUCKPARQ_S3_ACCESS_KEY_ID
vercel env add DUCKPARQ_S3_SECRET_ACCESS_KEY
vercel deploy --prod
```

Vercel uses [`vercel.json`](./vercel.json) (`"framework": "container"`) to build the root `Dockerfile` and route traffic to port 80 on Vercel Functions with Fluid compute and Active CPU pricing.

Once deployed:

1. Open the deployment URL in a browser to complete Trust-on-First-Use admin password onboarding (or pre-seed `DUCKPARQ_ADMIN_PASSWORD`).
2. Create an ingest API key (`dpq_...`) in **Config → Connect** (or `POST /api/v1/auth/ingest-keys`) to send OTLP HTTP telemetry to `/v1/{traces,metrics,logs}` or Datadog HTTP intake to `/v0.4/traces`, `/api/v2/logs`, and `/api/v2/series`.
3. Optionally create a read-only agent key (`dpqa_...`) to connect an MCP client to `https://<your-deployment>.vercel.app/mcp`.

```bash
curl https://<your-deployment>.vercel.app/api/v1/health
```

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Meaning |
| --- | --- | --- |
| `DUCKPARQ_ADMIN_PASSWORD` | No | Bootstraps the initial admin password. Leave unset to use Trust on First Use in the web UI. |
| `DUCKPARQ_S3_ENDPOINT` | Recommended | S3-compatible endpoint URL (AWS S3, Cloudflare R2, Tigris, Backblaze B2, or MinIO). |
| `DUCKPARQ_S3_BUCKET` | Recommended | Bucket name for DuckLake Parquet partitions and daily catalog backups. |
| `DUCKPARQ_S3_REGION` | No | S3 region (`auto` by default). |
| `DUCKPARQ_S3_ACCESS_KEY_ID` | Recommended | S3 access key ID. |
| `DUCKPARQ_S3_SECRET_ACCESS_KEY` | Recommended | S3 secret access key. |
| `DUCKPARQ_S3_PREFIX` | No | Key prefix inside the bucket (`telemetry` by default). |
| `DUCKPARQ_S3_FORCE_PATH_STYLE` | No | Set to `true` for path-style S3 endpoints such as MinIO (`false` by default). |
| `PORT` | No | HTTP listen port (`80` by default in the image, matching Vercel Functions Container Runtime). |
| `DUCKPARQ_DB_PATH` | No | Local data anchor (`/tmp/duckparq/duckparq.duckdb` in the image). |

## Test locally

Requires Docker and Python 3. The smoke test runs the container against a stdlib-only in-memory mock S3 server (`local-test/mock_s3.py`), so no cloud credentials or external services are required.

```bash
docker build -t duckparq-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output (the mock S3 server also prints `MOCK-S3 PUT ...` lines as DuckLake commits Parquet files):

```text
PASS  health (200)
PASS  rejects unauthenticated OTLP ingest (401)
PASS  rejects unauthenticated query (401)
PASS  admin login (200)
PASS  create ingest key (201)
PASS  create read-only MCP agent key (201)
PASS  Datadog API key validation (200)
PASS  Datadog log ingest (202)
PASS  OTLP trace ingest (200)
MOCK-S3 PUT /test-telemetry/telemetry/main/spans/year=2026/month=12/day=18/ducklake-01a28a22-1c93-7888-9558-07606ad057f9.parquet (2685 bytes)
MOCK-S3 PUT /test-telemetry/telemetry/main/logs/year=2026/month=12/day=18/ducklake-01a28a22-1c9f-7e7d-a8c7-706671aa7bc1.parquet (1934 bytes)
PASS  DuckLake wrote Parquet to S3
PASS  query trace with read-only agent key (200)
PASS  queried trace contains smoke-svc
PASS  MCP initialize with agent key (200)
PASS  web UI (200)
PASS  clean SIGTERM shutdown (exit 0)
PASS  default PORT=80 health (200)
All checks passed.
```

## Caveats

- **Ephemeral local metadata and single-instance scope.** While DuckLake writes Parquet telemetry partitions to external S3-compatible storage, `duckparq` stores its SQLite auth/settings database (`duckparq_auth.db`) and DuckLake catalog (`catalog.ducklake`) on local container disk (`/tmp/duckparq`). On Vercel Functions Container Runtime, idle instances scale down after 5 minutes in production (30 seconds in preview) and receive `SIGTERM` with a 30-second grace period (`duckparq` flushes its in-memory buffer on `SIGTERM`, then exits). Local files reset on cold start and are not shared across concurrent instances. Use this container setup for single-instance demos, testing, or ephemeral ingestion; for durable multi-instance production, externalize the auth database and DuckLake catalog (for example, to a managed Postgres database) or add startup restore and flush-time sync to S3.
- **HTTP intake only.** Vercel Functions serve HTTP traffic and enforce a 4.5 MB default request body limit. Send telemetry directly over OTLP HTTP (`/v1/{traces,metrics,logs}`) or Datadog HTTP intake rather than running the optional OTel Collector sidecar's gRPC (`:4317`) or UDP DogStatsD (`:8125`) listeners in the same container.
- **Not yet verified on a live Vercel deployment.** Local verification tested the Docker image against an in-memory S3 mock; real S3/R2/Tigris credentials, cold-start latency on Vercel, and live deployment behavior have not been verified in this example.

## Learn more

- [Container Runtime on Vercel Functions](https://vercel.com/docs/functions/runtimes/container)
- [Deploy a container from a plain Dockerfile](https://vercel.com/changelog/deploy-a-container-from-a-plain-dockerfile)
- [Vercel Functions limits](https://vercel.com/docs/functions/limitations)
- [duckparq documentation](https://github.com/championswimmer/duckparq)
