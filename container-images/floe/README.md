---
name: Floe on Vercel
slug: floe-container
description: Run Floe, an open-source object-storage-native Rust hybrid vector, BM25, and filtered search engine, on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/floe
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/floe&project-name=floe&repository-name=floe&env=FLOE_S3_BUCKET,FLOE_S3_REGION,FLOE_S3_ACCESS_KEY,FLOE_S3_SECRET_KEY
publisher: Vercel
relatedTemplates:
  - container-images-demo
  - rust-axum
---

# Floe on Vercel

Run [Floe](https://github.com/richardyliu/FloeDB), an open-source, zero-consensus hybrid vector, BM25 full-text, and filtered search engine written in Rust, on [Vercel Functions](https://vercel.com/docs/functions) using the [Container Runtime](https://vercel.com/docs/functions/runtimes/container).

Floe keeps all durable state—manifests, immutable WAL segments, IVF/RaBitQ vector indexes, BM25 indexes, and Roaring Bitmap filters—in S3-compatible object storage (AWS S3, Tigris, Cloudflare R2, or MinIO) using ETag compare-and-swap on `manifest.json`. Local disk is used only as an ephemeral cache, which pairs naturally with Vercel Functions' ephemeral `/tmp` storage and Fluid compute Active CPU pricing.

One container exposes Floe's full HTTP API:

- **Health & Prometheus metrics** (`GET /health`, `GET /metrics`)
- **Document writes & deletes** (`POST /v1/namespaces/{ns}/upsert`, `POST /v1/namespaces/{ns}/delete`)
- **Vector, BM25, filtered & hybrid RRF search** (`POST /v1/namespaces/{ns}/query`)
- **Instant copy-on-write namespace branching** (`POST /v1/namespaces/{ns}/branch`, `DELETE /v1/namespaces/{ns}`)
- **On-demand indexing & namespace stats** (`POST /v1/namespaces/{ns}/index`, `GET /v1/namespaces/{ns}/stats`)

This example ships no upstream source code. The plain root [`Dockerfile`](./Dockerfile) fetches Floe at pinned commit `ee425be8e58cbf4f076d43768475faa38c4e1286`, compiles `floe-server` with `cargo build --release --locked`, and wraps the binary in a thin POSIX entrypoint that binds `0.0.0.0:$PORT`, maps S3/R2 environment variables, runs as non-root UID `65532`, and translates `SIGTERM` into `SIGINT` for graceful Axum shutdown. [`vercel.json`](./vercel.json) sets `"framework": "container"` so Vercel selects the Container preset even with `package.json` present.

> Floe currently has no tagged releases. Change `FLOE_COMMIT` in `Dockerfile` to upgrade.

## How to deploy

Provision an S3-compatible bucket (for example [AWS S3](https://vercel.com/marketplace) or [Tigris](https://vercel.com/marketplace) from the Vercel Marketplace, or Cloudflare R2), then deploy with the button above or from this folder using the Vercel CLI:

```bash
vercel env add FLOE_S3_BUCKET
vercel env add FLOE_S3_REGION
vercel env add FLOE_S3_ACCESS_KEY
vercel env add FLOE_S3_SECRET_KEY
# Optional for Cloudflare R2, Tigris, or MinIO:
vercel env add FLOE_S3_ENDPOINT
vercel deploy --prod
```

Because `floe-server` has no built-in HTTP authentication, enable [Vercel Deployment Protection](https://vercel.com/docs/deployment-protection/automated-agent-access) and authenticate API clients with the `x-vercel-protection-bypass` header (or front it behind a private service binding).

Once deployed, upsert documents and run a hybrid search:

```bash
curl https://<your-deployment>.vercel.app/health

curl -X POST https://<your-deployment>.vercel.app/v1/namespaces/docs/upsert \
  -H "content-type: application/json" \
  -d '{
    "schema": {
      "vector_dim": 4,
      "metric": "cosine",
      "attributes": {
        "title": { "type": "string", "filterable": true, "fts": true },
        "category": { "type": "string", "filterable": true, "fts": false }
      }
    },
    "docs": [
      {
        "id": "doc-1",
        "vector": [0.98, 0.10, 0.05, 0.01],
        "attributes": { "title": "Serverless Vector Search", "category": "search" }
      }
    ]
  }'

curl -X POST https://<your-deployment>.vercel.app/v1/namespaces/docs/query \
  -H "content-type: application/json" \
  -d '{
    "vector": [0.99, 0.08, 0.04, 0.01],
    "text_query": { "field": "title", "query": "vector" },
    "filter": { "Eq": ["category", "search"] },
    "top_k": 5,
    "include_attributes": true
  }'
```

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Meaning |
| --- | --- | --- |
| `FLOE_STORAGE` | No | Storage backend: `s3` (default), `localfs`, or `memory`. Use `s3` on Vercel for durable state. |
| `FLOE_S3_BUCKET` | Yes (for `s3`) | Object storage bucket name (also falls back to `AWS_S3_BUCKET` or `BUCKET_NAME`). Startup exits non-zero if unset. |
| `FLOE_S3_REGION` | No | S3 region (also falls back to `AWS_REGION` or `AWS_DEFAULT_REGION`; defaults to `us-east-1`). |
| `FLOE_S3_ENDPOINT` | No | Custom S3-compatible endpoint URL for Cloudflare R2, Tigris, or MinIO (also falls back to `AWS_ENDPOINT_URL_S3` or `AWS_ENDPOINT_URL`). |
| `FLOE_S3_ACCESS_KEY` | Yes (for `s3`) | S3 access key ID (also falls back to `AWS_ACCESS_KEY_ID`). |
| `FLOE_S3_SECRET_KEY` | Yes (for `s3`) | S3 secret access key (also falls back to `AWS_SECRET_ACCESS_KEY`). |
| `PORT` | No | HTTP listen port. Defaults to `80`, matching Vercel Container Runtime routing. |
| `FLOE_NVME_DIR` | No | Ephemeral disk cache directory (defaults to `/tmp/floe-nvme`). |
| `FLOE_RAM_CACHE_MB` | No | In-memory parsed cache budget in MiB (defaults to `256`). |
| `FLOE_NVME_CACHE_MB` | No | Ephemeral disk cache budget in MiB (defaults to `512`). |
| `FLOE_INDEXER_INTERVAL_MS` | No | Background WAL compaction/index poll interval in ms (defaults to `500`). |
| `RUST_LOG` | No | Tracing log level filter (defaults to `info`). |

## Test locally

Requires Docker and Python 3. The smoke test runs the built image against a stdlib-only mock S3 server in [`local-test/`](./local-test/), so no real cloud accounts or API keys are needed.

```bash
docker build -t floe-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output:

```text
PASS  rejects missing S3 bucket at startup
PASS  health endpoint (200)
PASS  health returns ok
PASS  missing namespace stats returns 404 (404)
PASS  upsert documents to S3 namespace (200)
PASS  trigger index build (200)
PASS  namespace stats (200)
PASS  stats confirm S3 WAL and index seq
PASS  vector query (200)
PASS  vector query ranks doc-rust first
PASS  hybrid filtered query (200)
PASS  hybrid filtered query returns search category hits only
PASS  create zero-copy branch (201)
PASS  query branched namespace (200)
PASS  branch query returns doc-cache
PASS  delete branched namespace (200)
PASS  deleted branch stats returns 404 (404)
PASS  delete document from namespace (200)
PASS  query confirms deleted document is absent (200)
PASS  deleted doc-cache excluded from strong-consistency query
PASS  Prometheus metrics endpoint (200)
PASS  metrics expose floe_query_requests_total
PASS  mock S3 received authenticated CAS manifest writes
PASS  clean SIGTERM shutdown (exit 0 in 1s)
PASS  default PORT=80 on read-only rootfs (200)
All checks passed.
```

The first build compiles the Rust workspace (`floe-server`) and takes about a minute depending on CPU cores.

## Caveats

- **No built-in HTTP authentication.** `floe-server` does not enforce API keys on its REST endpoints. Protect production deployments with [Vercel Deployment Protection](https://vercel.com/docs/deployment-protection/automated-agent-access) (using `x-vercel-protection-bypass` for programmatic callers) or place it behind an authenticating gateway or private service binding.
- **Cold caches after scale-to-zero.** Durable data persists in S3/R2 across deployments and scale-to-zero events, but RAM and `/tmp/floe-nvme` caches warm per instance and reset when idle instances scale down (5 minutes in production, 30 seconds in preview).
- **Background indexing on scale-to-zero.** Floe runs an in-process background indexer loop while an instance is alive, and also exposes `POST /v1/namespaces/{ns}/index` to trigger indexing explicitly. For continuous compaction across idle periods or large datasets, call `/index` from a Vercel Cron Job or run a dedicated indexer worker.
- **Function body and memory limits.** Large upsert batches are subject to [Vercel Functions request body (4.5 MB) and memory limits](https://vercel.com/docs/functions/limitations). Size `FLOE_RAM_CACHE_MB` below your function's memory limit.
- **Unverified in local testing.** A live Vercel deployment, real AWS S3 / Cloudflare R2 / Tigris buckets, multi-instance concurrent write contention, and cold-start latency have not been verified in the local smoke test.

## Learn more

- [Container Runtime on Vercel Functions](https://vercel.com/docs/functions/runtimes/container)
- [Deploy a container from a plain Dockerfile](https://vercel.com/changelog/deploy-a-container-from-a-plain-dockerfile)
- [Floe repository](https://github.com/richardyliu/FloeDB)
