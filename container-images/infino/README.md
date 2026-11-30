---
name: Infino on Vercel
slug: infino-container
description: Run Infino, an open-source BM25, vector, hybrid, and SQL search engine over Parquet files on object storage, on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/infino
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/infino&project-name=infino&repository-name=infino&env=INFINO_API_KEY,INFINO_URI,AWS_ACCESS_KEY_ID,AWS_SECRET_ACCESS_KEY,AWS_REGION
publisher: Vercel
relatedTemplates:
  - container-images-demo
---

# Infino on Vercel

Run [Infino](https://github.com/infino-ai/infino), an open-source Rust search engine with full-text (BM25), vector, hybrid, and Apache DataFusion SQL indexes stored directly inside Parquet files, on [Vercel Functions](https://vercel.com/docs/functions) as a [container image](https://vercel.com/docs/functions/runtimes/container).

Because Infino runs in-process and stores durable tables as standard Parquet files on object storage (Amazon S3, Cloudflare R2, Azure Blob, or Google Cloud Storage), there is no separate search cluster or daemon to operate. Warm Function instances on [Fluid compute](https://vercel.com/docs/functions/usage-and-pricing) cache hot byte ranges under `/tmp/infino-cache` and scale to zero when idle.

This example contains no upstream Infino source code. `Dockerfile.vercel` installs the pinned `@infino-ai/infino@0.13.1` package (which ships prebuilt Linux glibc native binaries) and serves a minimal Node.js HTTP API (`server.mjs`) on `0.0.0.0:$PORT` with Bearer authentication and graceful `SIGTERM` shutdown.

## How to use

Deploy with the button, or from this folder:

```bash
vercel env add INFINO_API_KEY
vercel env add INFINO_URI
vercel env add AWS_ACCESS_KEY_ID
vercel env add AWS_SECRET_ACCESS_KEY
vercel env add AWS_REGION
vercel deploy --prod
```

Check liveness, create a table with BM25 and vector indexes, ingest documents, and run search or SQL queries:

```bash
BASE="https://<your-deployment>.vercel.app"
KEY="<your-infino-api-key>"

curl "$BASE/health"

curl -X POST "$BASE/v1/tables" \
  -H "Authorization: Bearer $KEY" \
  -H "content-type: application/json" \
  -d '{
    "name": "docs",
    "schema": {"source": "large_utf8", "body": "large_utf8", "embedding": {"vector": 16}},
    "fts": ["body"],
    "vectors": [{"column": "embedding", "dim": 16, "metric": "cosine"}]
  }'

curl -X POST "$BASE/v1/tables/docs/documents" \
  -H "Authorization: Bearer $KEY" \
  -H "content-type: application/json" \
  -d '{
    "documents": [
      {"source": "ops", "body": "disk full on the build server", "embedding": [1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0]},
      {"source": "auth", "body": "login page times out after redirect", "embedding": [0,0,1,0,0,0,0,0,0,0,0,0,0,0,0,0]}
    ]
  }'

curl -X POST "$BASE/v1/tables/docs/search" \
  -H "Authorization: Bearer $KEY" \
  -H "content-type: application/json" \
  -d '{
    "mode": "hybrid",
    "textColumn": "body",
    "query": "disk full",
    "vectorColumn": "embedding",
    "vector": [1,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0],
    "k": 5,
    "projection": ["body", "score"]
  }'

curl -X POST "$BASE/v1/sql" \
  -H "Authorization: Bearer $KEY" \
  -H "content-type: application/json" \
  -d '{"sql": "SELECT source, COUNT(*) AS n FROM docs GROUP BY source ORDER BY source"}'
```

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Meaning |
| --- | --- | --- |
| `INFINO_API_KEY` | Yes | Comma-separated API keys clients send as `Authorization: Bearer <key>` or `x-api-key`. The server refuses to start without it. |
| `INFINO_URI` | No | Catalog URI: `s3://bucket/prefix`, `az://container/prefix`, `gs://bucket/prefix`, or `memory://` (default `memory://`, ephemeral). |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_REGION` | For `s3://` | Credentials and region passed to Infino's `object_store` S3 backend (`AWS_SESSION_TOKEN` is also forwarded when set). |
| `AWS_ENDPOINT_URL`, `AWS_ALLOW_HTTP`, `AWS_VIRTUAL_HOSTED_STYLE_REQUEST` | No | Custom S3-compatible endpoint settings (for example Cloudflare R2, MinIO, or Tigris). |
| `AZURE_STORAGE_ACCOUNT_NAME`, `AZURE_STORAGE_ACCOUNT_KEY`, `AZURE_STORAGE_SAS_KEY` | For `az://` | Azure Blob Storage credentials. |
| `GOOGLE_SERVICE_ACCOUNT_KEY` | For `gs://` | Google Cloud Storage service account JSON. |
| `INFINO_CACHE_DIR` | No | Local disk-cache directory for remote tables. Defaults to `/tmp/infino-cache`; set to `none` to disable. |
| `INFINO_CACHE_BUDGET_BYTES` | No | Per-table local disk-cache budget in bytes (default `268435456`, 256 MiB). |
| `INFINO_MEMORY_BUDGET_BYTES` | No | Optional per-connection heap budget in bytes to cap ingest and query memory inside Function limits. |
| `PORT` | No | Defaults to `80` in the image, matching Vercel Container Runtime. |

## Test locally

Requires Docker and Python 3. The smoke test runs the container against a stdlib-only in-memory mock S3 server (`local-test/mock_s3.py`), writes real Parquet files and manifests to it, verifies BM25, vector, hybrid, and SQL queries, then stops the container and starts a fresh one against the same S3 catalog to verify stateless persistence. No real cloud credentials are used.

```bash
docker build -f Dockerfile.vercel -t infino-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output (interleaved with `S3 PUT` / `S3 GET` / `S3 LIST` lines from the local mock S3 server):

```text
PASS  health (200)
PASS  rejects missing API key (401)
PASS  create table (201)
PASS  list tables (200)
PASS  table listed
PASS  append documents (200)
PASS  BM25 search (200)
PASS  BM25 hit matches
PASS  vector search (200)
PASS  vector hit matches
PASS  hybrid search (200)
PASS  hybrid hit matches
PASS  SQL query (200)
PASS  SQL aggregate matches
PASS  restart reads S3 Parquet (200)
PASS  persisted across restart
All checks passed.
```

## Caveats

- **Object storage required for durability.** Vercel Functions have an ephemeral filesystem and scale across multiple instances. Use `s3://`, `az://`, or `gs://` in production; `memory://` only persists for the lifetime of one warm instance.
- **Ephemeral disk cache.** `/tmp/infino-cache` warms repeated reads on the same instance and is discarded on scale-to-zero. Set `INFINO_CACHE_BUDGET_BYTES` and `INFINO_MEMORY_BUDGET_BYTES` to stay within your plan's [Vercel Functions limits](https://vercel.com/docs/functions/limitations) (2 GB default memory, up to 4 GB on Pro and Enterprise).
- **Synchronous native calls.** The `@infino-ai/infino` v0.13 Node.js API is synchronous. Under heavy concurrent traffic on one Fluid compute instance, offload `infino` calls to Node.js `worker_threads` so queries do not block the event loop.
- **Vector dimensions.** Infino enforces vector dimensions between 16 and 4096.

## Learn more

- [Container Runtime on Vercel Functions](https://vercel.com/docs/functions/runtimes/container)
- [Running Docker on Vercel](https://vercel.com/kb/guide/docker)
- [Infino storage and credentials guide](https://infino.ai/docs/guides/storage)
