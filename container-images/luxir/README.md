---
name: Luxir on Vercel
slug: luxir-container
description: Run Luxir, an open-source native C++ hybrid search engine (full-text, vector, faceting, and analytics), on Vercel Functions with the Container Runtime.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/luxir
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/luxir&project-name=luxir&repository-name=luxir&env=LUXIR_API_KEY
publisher: Vercel
relatedTemplates:
  - container-images-demo
---

# Luxir on Vercel

Run [Luxir](https://github.com/luxir-search/luxir), an open-source native C++ hybrid search engine combining full-text relevance, kNN vector similarity, faceting, and analytics, on [Vercel Functions](https://vercel.com/docs/functions) using the [Container Runtime](https://vercel.com/docs/functions/runtimes/container).

This example ships no upstream search engine code. The plain root [`Dockerfile`](./Dockerfile) downloads the pinned Luxir `v0.1.0` Linux `x86_64` release archive, verifies its SHA-256 checksum, compiles a small stdlib-only Go entrypoint and bearer-token auth reverse proxy ([`proxy/main.go`](./proxy/main.go)), and packages both binaries into `gcr.io/distroless/base-debian12:nonroot` (about 153 MB unpacked, ~41 MB compressed). Because `package.json` is present alongside the root `Dockerfile`, [`vercel.json`](./vercel.json) sets `"framework": "container"` to select the Container preset explicitly.

> Luxir `v0.1.0` has no built-in authentication and takes its listen port via `-p` rather than `$PORT`. The bundled `luxir-proxy` binary binds `0.0.0.0:$PORT` (default `80`), refuses to start without `LUXIR_API_KEY`, enforces `Authorization: Bearer <key>` or `X-API-Key: <key>` on every route except `GET /health`, and forwards `SIGTERM` cleanly to Luxir during Function scale-down.

## How to use

Deploy with the button, or from this folder:

```bash
vercel env add LUXIR_API_KEY
vercel deploy --prod
```

Then check liveness, define a vector field, index documents, and run full-text, vector, and faceted queries:

```bash
# Unauthenticated liveness check
curl https://<your-deployment>.vercel.app/health

# Define a 3D cosine vector field on the "books" collection
curl -X POST https://<your-deployment>.vercel.app/collections/books/_schema \
  -H "Authorization: Bearer <your-api-key>" \
  -H "content-type: application/json" \
  -d '{"fields":{"embedding_v":{"type":"vector","dims":3,"metric":"cosine"}}}'

# Index documents and commit
curl -X POST https://<your-deployment>.vercel.app/collections/books/_update \
  -H "Authorization: Bearer <your-api-key>" \
  -H "content-type: application/json" \
  -d '{
    "docs": [
      {"id": "b1", "title_t": "Dune", "genre_s": "sci-fi", "year_i": 1965, "price_f": 14.0, "embedding_v": [0.95, 0.05, 0.0]},
      {"id": "b2", "title_t": "Dune Messiah", "genre_s": "sci-fi", "year_i": 1969, "price_f": 12.0, "embedding_v": [0.90, 0.10, 0.0]},
      {"id": "b3", "title_t": "The Way of Kings", "genre_s": "fantasy", "year_i": 2010, "price_f": 18.0, "embedding_v": [0.05, 0.95, 0.0]}
    ],
    "commit": {}
  }'

# Full-text + range search
curl -X POST https://<your-deployment>.vercel.app/collections/books/_search \
  -H "Authorization: Bearer <your-api-key>" \
  -H "content-type: application/json" \
  -d '{"query":"title_t:dune AND year_i:>=1965","fields":["id","title_t","year_i"]}'

# Cosine kNN vector search
curl -X POST https://<your-deployment>.vercel.app/collections/books/_search \
  -H "Authorization: Bearer <your-api-key>" \
  -H "content-type: application/json" \
  -d '{"query":{"knn":{"field":"embedding_v","query":[0.94,0.06,0.0],"k":3}},"limit":2,"get_scores":true,"fields":["id","title_t"]}'

# Faceted search with nested average price metric
curl -X POST https://<your-deployment>.vercel.app/collections/books/_search \
  -H "Authorization: Bearer <your-api-key>" \
  -H "content-type: application/json" \
  -d '{"query":"*:*","limit":0,"ops":{"by_genre":{"field_facet":{"field":"genre_s","limit":10,"ops":{"avg_price":"avg(price_f)"}}}}}'
```

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Default | Meaning |
| --- | --- | --- | --- |
| `LUXIR_API_KEY` | Yes | — | Comma-separated API keys accepted via `Authorization: Bearer <key>` or `X-API-Key: <key>`. The container refuses to start if unset. |
| `PORT` | No | `80` | Port `luxir-proxy` binds on `0.0.0.0`. `80` is Vercel's Container Runtime default. |
| `LUXIR_BACKEND` | No | `ram` | Luxir storage backend (`ram` or `fs`). |
| `LUXIR_DATA_DIR` | No | `/tmp/luxir` | Local directory used when `LUXIR_BACKEND=fs`. |
| `LUXIR_MAX_RAM_MB` | No | `512` | Node-wide Luxir memory budget in MiB (`--max-ram-mb`), paired with `--malloc-mmap-threshold -1` for memory-constrained instances. |
| `LUXIR_LOG_LEVEL` | No | `info` | Luxir log level (`trace`, `debug`, `info`, `warn`, `error`, `critical`). |

## Test locally

Requires Docker and Python 3 (stdlib only). No real API keys or external services are needed.

```bash
docker build -t luxir-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output:

```text
PASS  refuses startup without LUXIR_API_KEY
PASS  health (200)
PASS  health payload ok
PASS  rejects missing API key (401)
PASS  rejects invalid API key (401)
PASS  define cosine vector schema (200)
PASS  index documents and commit (200)
PASS  full-text + range search (200)
PASS  full-text matches b1 and b2
PASS  kNN vector search (200)
PASS  kNN ranks b1 first with scores
PASS  faceted search with avg metric (200)
PASS  facet buckets and avg_price match
PASS  streaming NDJSON bulk update (200)
PASS  search streamed document (200)
PASS  streamed doc b4 is searchable
PASS  node stats via X-API-Key (200)
PASS  node stats reports 4 live docs
PASS  clean SIGTERM shutdown (exit 0)
PASS  default PORT=80 health (fs backend) (200)
All checks passed.
```

## Caveats

- **Ephemeral storage in `v0.1.0`.** Vercel Functions scale idle container instances down (after 5 minutes in production or 30 seconds in preview) and do not persist local disk across instances or cold starts. Both `ram` and `fs` (`/tmp/luxir`) are per-instance and ephemeral—use this `v0.1.0` example for single-instance demos, ephemeral search, or pre-seeded read-only datasets. Upstream Luxir `main` is developing an experimental S3 backend (`--store.backend=s3 --store.layer=cache`) that will enable durable indexes on S3-compatible storage such as [Amazon S3 on the Vercel Marketplace](https://vercel.com/changelog/amazon-s3-joins-the-vercel-marketplace) once released.
- **Request size and memory limits.** Container Runtime functions share [Vercel Functions limits](https://vercel.com/docs/functions/limitations): 2 GB RAM on Hobby (4 GB on Pro and Enterprise) and a 4.5 MB default request body limit. Batch bulk NDJSON updates under 4.5 MB and keep `LUXIR_MAX_RAM_MB` well below your Function memory limit.
- **HTTP/JSON only.** Vercel routes HTTP traffic to `$PORT`; Luxir's gRPC listener runs internally on port `19401` and is not exposed.
- **Additional network protection.** For service-to-service access from other Vercel projects, you can layer [Vercel Deployment Protection](https://vercel.com/docs/deployment-protection/automated-agent-access) (Trusted Sources or Protection Bypass for Automation) in front of `LUXIR_API_KEY`.

## Learn more

- [Deploy a Container Image with Vercel Functions](https://vercel.com/docs/functions/runtimes/container)
- [Deploy a container from a plain Dockerfile](https://vercel.com/changelog/deploy-a-container-from-a-plain-dockerfile)
- [Luxir documentation](https://github.com/luxir-search/luxir/tree/main/docs)
