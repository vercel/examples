---
name: Mirabase on Vercel
slug: mirabase-container
description: Run Mirabase, an open-source file system, knowledge base, and long-term memory engine for AI agents over REST and MCP, on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/mirabase
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/mirabase&project-name=mirabase&repository-name=mirabase&env=MIRABASE_DATABASE_URL,MIRABASE_API_KEY,MIRABASE_OBJECT_STORE_KEY_SECRET,MIRABASE_ACCOUNT_MEMORY_KEY_SECRET,MIRABASE_PUBLIC_BASE_URL,MIRABASE_OBJECT_STORE_ENDPOINT,MIRABASE_OBJECT_STORE_BUCKET,MIRABASE_OBJECT_STORE_ACCESS_KEY_ID,MIRABASE_OBJECT_STORE_SECRET_ACCESS_KEY,MIRABASE_EMBED_API_KEY,LLM_API_KEY
publisher: Vercel
relatedTemplates:
  - container-images-demo
---

# Mirabase on Vercel

Run [Mirabase](https://github.com/mirabase/mirabase) (`v0.11.3`), an open-source (Apache-2.0) file system, knowledge base, and long-term memory engine for AI agents over REST (`/v2`) and Streamable HTTP MCP (`/mcp`), on [Vercel Functions](https://vercel.com/docs/functions) using the [Container runtime](https://vercel.com/docs/functions/runtimes/container).

This example ships no upstream Mirabase source code. The root [`Dockerfile`](./Dockerfile) fetches `mirabase/mirabase` at pinned release `v0.11.3` (commit `c9e063db`), builds `@mirabase/engine` with `pnpm`, and packages the production Node.js closure onto `node:24-alpine` (about 422 MB uncompressed, non-root `node` user). A small entrypoint maps Vercel's `PORT` (default `80`) to `MIRABASE_PORT`, ensures `/tmp/mirabase` exists on cold starts, and lets you invoke one-shot commands such as `node dist/migrate.js` with the same image.

## Prerequisites

1. **PostgreSQL 17 with `pg_trgm`** (for example via [Vercel Marketplace](https://vercel.com/docs/storage) such as Neon or Supabase). Mirabase refuses to serve as a superuser or a role with `BYPASSRLS`; create dedicated `mirabase_owner` (migrations and bootstrap) and `mirabase_runtime` (serving) roles with `NOSUPERUSER NOBYPASSRLS` and install `pg_trgm`.
2. **S3-compatible object storage** (such as AWS S3 or Cloudflare R2) with `MIRABASE_OBJECT_STORE_DRIVER=s3` and `MIRABASE_CAPTURE_ORIGIN_STORE=object`, since [Vercel Functions have a read-only filesystem with ephemeral 500 MB `/tmp`](https://vercel.com/docs/functions/runtimes).
3. **OpenAI-compatible embeddings and chat LLM** (such as Vercel AI Gateway or OpenAI).

## How to deploy

### 1. Run migrations and bootstrap a tenant (once)

Mirabase does not auto-migrate on startup (`openDb` refuses to serve if migrations are pending). Run migrations and open your first tenant before sending traffic:

```bash
docker build -t mirabase-on-vercel .

docker run --rm \
  -e MIRABASE_DATABASE_URL="$MIRABASE_DATABASE_URL" \
  -e MIRABASE_MIGRATION_DATABASE_URL="$MIRABASE_MIGRATION_DATABASE_URL" \
  mirabase-on-vercel node dist/migrate.js

docker run --rm \
  -e MIRABASE_DEVELOPER_API=on \
  -e MIRABASE_DEVELOPER_BOOTSTRAP_DATABASE_URL="$MIRABASE_DEVELOPER_BOOTSTRAP_DATABASE_URL" \
  mirabase-on-vercel node dist/ops/developer-bootstrap-cli.js --tenant my-org --key-name root
```

Save the `key.token` printed once by `developer-bootstrap-cli.js` — that is your tenant root API key for `/v2` and `/mcp`.

### 2. Deploy to Vercel

Deploy with the button, or from this folder with the Vercel CLI:

```bash
vercel env add MIRABASE_DATABASE_URL
vercel env add MIRABASE_API_KEY
vercel env add MIRABASE_OBJECT_STORE_KEY_SECRET
vercel env add MIRABASE_ACCOUNT_MEMORY_KEY_SECRET
vercel env add MIRABASE_PUBLIC_BASE_URL
# Add your S3 and OpenAI-compatible embedding/LLM variables (see .env.example)
vercel deploy --prod
```

[`vercel.json`](./vercel.json) sets `"framework": "container"` so Vercel builds the root `Dockerfile` on the Container runtime with Fluid compute Active CPU pricing.

### 3. Verify endpoints

```bash
curl https://<your-deployment>.vercel.app/health
curl https://<your-deployment>.vercel.app/ready
curl -H "Authorization: Bearer <tenant-key>" https://<your-deployment>.vercel.app/v2/whoami
```

Connect MCP clients to `https://<your-deployment>.vercel.app/mcp` with `Authorization: Bearer <tenant-key>`.

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Meaning |
| --- | --- | --- |
| `MIRABASE_DATABASE_URL` | Yes | Runtime PostgreSQL connection URL using a `NOSUPERUSER NOBYPASSRLS` role. |
| `MIRABASE_MIGRATION_DATABASE_URL` | Setup only | Owner PostgreSQL URL used by `node dist/migrate.js`. |
| `MIRABASE_DEVELOPER_BOOTSTRAP_DATABASE_URL` | Setup only | Owner PostgreSQL URL used by `node dist/ops/developer-bootstrap-cli.js`. |
| `MIRABASE_API_KEY` | Yes | Operator bearer secret protecting `/metrics` and signing change-feed cursors (at least 32 random chars, e.g. `openssl rand -hex 32`). Not a tenant API key. |
| `MIRABASE_OBJECT_STORE_KEY_SECRET` | Yes | Secret deriving object names and signed URLs (at least 32 random chars; keep stable across deploys). |
| `MIRABASE_ACCOUNT_MEMORY_KEY_SECRET` | Yes | Secret fingerprinting forgotten/corrected memories in production. |
| `MIRABASE_PUBLIC_BASE_URL` | Yes | Public `https://` URL of your deployment (used in `/llms.txt` and remediation links). |
| `MIRABASE_OBJECT_STORE_DRIVER`, `MIRABASE_CAPTURE_ORIGIN_STORE`, `MIRABASE_OBJECT_STORE_*` | Yes | External S3-compatible object store configuration (`s3` and `object` in production on Vercel). |
| `MIRABASE_SEARCH_PROJECTION_STORE`, `MIRABASE_PG_DENSE_SEARCH` | No | `pg` + `on` runs exact dense vector search in PostgreSQL (up to 50k chunks per scope); set `qdrant` with `MIRABASE_QDRANT_*` for larger deployments. |
| `MIRABASE_ROLE` | No | `all` (default) or `ingest,retriever` to run the stateless API on Vercel Functions while a separate process runs `MIRABASE_ROLE=worker`. |
| `MIRABASE_EMBEDDING`, `MIRABASE_EMBED_URL`, `MIRABASE_EMBED_MODEL`, `MIRABASE_EMBED_DIM`, `MIRABASE_EMBED_API_KEY` | No | OpenAI-compatible embeddings endpoint (`MIRABASE_EMBEDDING=local`) or `hash` for offline lexical-only mode. |
| `LLM_BASE_URL`, `LLM_MODEL`, `LLM_API_KEY` | No | OpenAI-compatible chat model for cited answers (`/v2/retrieval/answer`) and memory distillation. |
| `PORT` | No | Set by Vercel (defaults to `80` in the image and maps to `MIRABASE_PORT`). |

## Test locally

Requires Docker and Python 3. The smoke test starts a temporary `postgres:17-alpine` container and a stdlib-only mock OpenAI-compatible server (handling both `/v1/embeddings` and streaming `/v1/chat/completions`), so no real API keys or external services are used.

```bash
docker build -t mirabase-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output (the mock also prints an `UPSTREAM POST ...` line for each embeddings and chat call it receives, confirming the upstream only sees the mock provider keys and never the tenant key):

```text
UPSTREAM POST /v1/embeddings auth=Bearer sk-mock-embed model=mock-embed stream=None
PASS  health (200)
PASS  ready (200)
PASS  rejects /metrics without op key (401)
PASS  serves /metrics with op key (200)
PASS  rejects /v2 without tenant key (401)
PASS  whoami with tenant key (200)
PASS  serves OpenAPI spec (200)
PASS  create Space (201)
PASS  write Markdown file (201)
UPSTREAM POST /v1/embeddings auth=Bearer sk-mock-embed model=mock-embed stream=None
PASS  edit file with If-Match (200)
UPSTREAM POST /v1/embeddings auth=Bearer sk-mock-embed model=mock-embed stream=None
PASS  version diff (200)
PASS  diff contains edited line
UPSTREAM POST /v1/embeddings auth=Bearer sk-mock-embed model=mock-embed stream=None
PASS  semantic search indexed edited version (200)
UPSTREAM POST /v1/chat/completions auth=Bearer sk-mock-llm model=mock-chat stream=True
PASS  cited answer via LLM (200)
PASS  answer grounded in indexed file
PASS  MCP initialize (200)
PASS  MCP tools/list (200)
PASS  MCP returned tool definitions
PASS  clean SIGTERM shutdown (exit 0 in 128ms)
All checks passed.
```

## Caveats

- **Background workers and scale-to-zero.** Container Functions scale down after 5 minutes without traffic in production (30 seconds in preview), sending `SIGTERM` with a 30-second grace period. For production workloads with async ingestion, summarization, and memory distillation, deploy the API on Vercel with `MIRABASE_ROLE=ingest,retriever` and run `MIRABASE_ROLE=worker` on a continuously running host.
- **Ephemeral filesystem.** Vercel Functions have a read-only root filesystem and 500 MB ephemeral `/tmp`. Always use `MIRABASE_OBJECT_STORE_DRIVER=s3` and `MIRABASE_CAPTURE_ORIGIN_STORE=object` in production (the smoke test uses the `local` driver inside `/tmp/mirabase/objects` only for self-contained testing).
- **Optional media and legacy Office tools.** To keep the image small and fast to build, this `Dockerfile` omits `ffmpeg`, `poppler-utils`, and `libreoffice` from the runtime stage. Text, Markdown, code, JSON, text-layer PDFs, and OOXML documents work out of the box; install those Alpine packages in the runtime stage if you need audio/video transcription, scanned-PDF OCR rendering, or legacy `.doc`/`.xls`/`.ppt` conversion.
- **Request body limit.** Container Functions share Vercel Functions' 4.5 MB request body limit; use Mirabase's presigned S3 upload flow for larger files.

## Learn more

- [Container Runtime on Vercel Functions](https://vercel.com/docs/functions/runtimes/container)
- [Deploy a container from a plain Dockerfile](https://vercel.com/changelog/deploy-a-container-from-a-plain-dockerfile)
- [Mirabase self-hosting documentation](https://github.com/mirabase/mirabase/blob/v0.11.3/docs/self-hosting.md)
- [Mirabase configuration reference](https://github.com/mirabase/mirabase/blob/v0.11.3/docs/configuration.md)
