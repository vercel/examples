---
name: GoModel on Vercel
slug: gomodel-container
description: Run GoModel, an open-source Go AI gateway, on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/gomodel
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/gomodel&project-name=gomodel&repository-name=gomodel&env=GOMODEL_MASTER_KEY,OPENAI_API_KEY
publisher: Vercel
relatedTemplates:
  - container-images-demo
---

# GoModel on Vercel

Run [GoModel](https://github.com/ENTERPILOT/GoModel), an open-source Go AI gateway, on [Vercel Functions](https://vercel.com/docs/functions) using the [Container Runtime](https://vercel.com/docs/functions/runtimes/container). Expose OpenAI- and Anthropic-compatible endpoints across multiple LLM providers with streaming, cost tracking, routing, failover, and an embedded Svelte admin dashboard.

This example contains no gateway source code. `Dockerfile.vercel` fetches GoModel at the pinned `v0.2.7` release tag, builds the embedded Svelte dashboard, compiles the static Go binary (`CGO_ENABLED=0`), and ships it on `gcr.io/distroless/static-debian12:nonroot` (about 78 MB). GoModel already listens on `$PORT` and configures itself from environment variables, so it runs on Vercel without code changes.

> This example pins GoModel release `v0.2.7`; change `GOMODEL_VERSION` in `Dockerfile.vercel` to upgrade.

## How to use

Deploy with the button, or from this folder:

```bash
vercel env add GOMODEL_MASTER_KEY
vercel env add OPENAI_API_KEY
vercel deploy --prod
```

Then call the gateway with any OpenAI- or Anthropic-compatible client:

```bash
curl https://<your-deployment>.vercel.app/health
curl -H "Authorization: Bearer <master-key>" https://<your-deployment>.vercel.app/v1/models
curl -H "Authorization: Bearer <master-key>" -H "content-type: application/json" \
  -d '{"model":"gpt-4o-mini","messages":[{"role":"user","content":"hello"}]}' \
  https://<your-deployment>.vercel.app/v1/chat/completions
```

The embedded admin dashboard is served at `/admin/dashboard`.

For durable request logs, usage tracking, managed API keys, and cross-instance response caching in production, attach a Postgres database (such as [Neon](https://vercel.com/marketplace/neon) or Supabase) and [Upstash for Redis](https://vercel.com/marketplace/upstash/upstash-kv) from [Vercel Marketplace Storage](https://vercel.com/docs/marketplace-storage), then set `STORAGE_TYPE=postgresql`, `POSTGRES_URL`, and `REDIS_URL`.

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Meaning |
| --- | --- | --- |
| `GOMODEL_MASTER_KEY` | Yes | Master key clients send (`Authorization: Bearer` or `x-api-key`). Without it, GoModel starts in unauthenticated mode. |
| `OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, `GEMINI_API_KEY` | At least one | Enables the corresponding provider. Upstreams only ever receive provider keys, never the gateway master key. |
| `STORAGE_TYPE` | No | `sqlite` (default, ephemeral in containers), `postgresql`, or `mongodb`. Set to `postgresql` with `POSTGRES_URL` for durable multi-instance storage. |
| `POSTGRES_URL` | No | PostgreSQL connection string used when `STORAGE_TYPE=postgresql`. |
| `REDIS_URL` | No | Redis connection string for shared model and response caching across instances. |
| `GOMODEL_ENCRYPTION_KEY` | No | Base64-encoded 32-byte key to encrypt dashboard-managed secrets at rest. |
| `PORT` | No | Defaults to `80` in the image, matching Vercel's container router default. |
| `LOG_FORMAT` | No | Defaults to `json` in the image. |

## Test locally

Requires Docker and Python 3. The smoke test runs the built image against a local stdlib-only mock OpenAI server, so no real API keys are used.

```bash
docker build -f Dockerfile.vercel -t gomodel-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output (the mock also prints an `UPSTREAM ...` line for each request it receives, showing the provider key rather than the master key):

```
UPSTREAM GET /v1/models auth=Bearer sk-mock-u
PASS  health (200)
PASS  readiness (200)
PASS  rejects missing master key (401)
PASS  lists models (200)
UPSTREAM POST /v1/chat/completions auth=Bearer sk-mock-u model=gpt-mock stream=None
PASS  OpenAI chat completion (200)
UPSTREAM POST /v1/chat/completions auth=Bearer sk-mock-u model=gpt-mock stream=True
PASS  OpenAI streaming (200)
PASS  stream ends with [DONE]
UPSTREAM POST /v1/chat/completions auth=Bearer sk-mock-u model=gpt-mock stream=None
PASS  Anthropic Messages -> OpenAI (200)
PASS  Anthropic-shaped response
PASS  admin dashboard UI (200)
All checks passed.
```

## Caveats

- **Ephemeral filesystem.** Container instances scale to zero and local files are not durable across instances or deployments. Default SQLite (`data/gomodel.db`), local file cache (`.cache`), and filesystem media logging (`MEDIA_STORAGE_TYPE=filesystem`) are per-instance only; use external PostgreSQL or MongoDB (`STORAGE_TYPE`), Redis (`REDIS_URL`), and OTLP (`OTEL_ENABLED=true`) for production deployments.
- **Configuration reloads.** Hot reload (`SIGHUP` / `gomodel --reload`) only affects a single process; manage configuration through Vercel environment variables and redeploy to apply changes.
- **Realtime endpoints.** Vercel Functions support [WebSockets](https://vercel.com/docs/functions/websockets), which GoModel's `/v1/realtime` routes use. WebSocket realtime sessions have not been tested with this example.

## Learn more

- [Deploy Go apps on Vercel using Docker](https://vercel.com/kb/guide/deploy-go-using-docker-vercel)
- [Container Runtime on Vercel Functions](https://vercel.com/docs/functions/runtimes/container)
- [GoModel configuration reference](https://github.com/ENTERPILOT/GoModel/blob/v0.2.7/.env.template)
