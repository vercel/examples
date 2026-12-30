---
name: Shmem MCP Server on Vercel
slug: shmem-mcp-container
description: Run shmem-mcp, an open-source Go Streamable HTTP Model Context Protocol (MCP) memory server for coding agents, on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/shmem-mcp
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/shmem-mcp&project-name=shmem-mcp&repository-name=shmem-mcp&env=SHMEM_CLIENT_TOKEN,AI_GATEWAY_API_KEY
publisher: Vercel
relatedTemplates:
  - container-images-demo
  - go-hello-world
---

# Shmem MCP Server on Vercel

Run [`shmem-mcp`](https://github.com/second-moment-ai/shmem), an open-source Go [Model Context Protocol (MCP)](https://modelcontextprotocol.io/) memory server for coding agents, on [Vercel Functions](https://vercel.com/docs/functions) using the [Container Runtime](https://vercel.com/docs/functions/runtimes/container).

`shmem-mcp` exposes Streamable HTTP MCP tools (`add_memory`, `recall_memory`, `ask_memory`, `delete_memory`, plus project and sharing tools) backed by SQLite FTS5/BM25 retrieval and provider-agnostic QA synthesis:

- **Streamable HTTP MCP (`POST /mcp`)**: atomic JSON responses over HTTP with per-token caller identity stamping (`keys.json`) or OIDC login (`SHMEM_OAUTH_ISSUER`).
- **Per-user isolation**: separate `root` directories in `SHMEM_KEYS_JSON` isolate each caller's memory store so one token cannot read another user's private facts.
- **Health and readiness probes**: unauthenticated `GET /health` and `GET /ready` endpoints plus graceful `SIGTERM` shutdown.
- **Vercel AI Gateway ready**: setting `AI_GATEWAY_API_KEY` automatically routes `ask_memory` QA synthesis through [Vercel AI Gateway](https://vercel.com/docs/ai-gateway/sdks-and-apis/openai-chat-completions) (`https://ai-gateway.vercel.sh/v1`), or you can configure Anthropic, OpenAI, Gemini, OpenRouter, or any OpenAI-compatible endpoint directly.

This example ships no upstream `shmem` source code. The plain root [`Dockerfile`](./Dockerfile) fetches `second-moment-ai/shmem` at release `v0.3.48` (pinned commit `3d2e1d2baa3db210b02d2cafbc9a855f87891173`), compiles `cmd/shmem-mcp` with `CGO_ENABLED=1` and `-tags sqlite_fts5`, and packages it alongside a minimal fail-closed Go launcher (`entrypoint.go`) into `gcr.io/distroless/cc-debian12:nonroot` (~24.5 MB). The launcher:

- Refuses to start unless `SHMEM_CLIENT_TOKEN`, `SHMEM_KEYS_JSON`, or `SHMEM_OAUTH_ISSUER` is configured.
- Writes `<SHMEM_ROOT>/keys.json` under `/tmp/shmem` (compatible with read-only root filesystems), strips bootstrap token env vars, and replaces itself via `exec` so `shmem-mcp` runs as PID 1 on `0.0.0.0:$PORT` (defaulting to `80`).
- Defaults `SHMEM_EMBED_MODEL=off` and `SHMEM_EMBED_DOWNLOAD=off` so cold starts do not download a 125 MB Hugging Face model, and defaults `SHMEM_SHUTDOWN_DRAIN=0s` with `SHMEM_SHUTDOWN_TIMEOUT=20s` to fit inside Vercel Container Runtime's 30-second `SIGTERM` grace period.

[`vercel.json`](./vercel.json) sets `"framework": "container"` so Vercel selects the Container preset with `package.json` present.

## How to deploy

### One-Click Deploy

[![Deploy with Vercel](https://vercel.com/button)](https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/shmem-mcp&project-name=shmem-mcp&repository-name=shmem-mcp&env=SHMEM_CLIENT_TOKEN,AI_GATEWAY_API_KEY)

### Vercel CLI

```bash
vercel env add SHMEM_CLIENT_TOKEN
vercel env add AI_GATEWAY_API_KEY
vercel deploy --prod
```

Once deployed, check `/health` and initialize an MCP session:

```bash
curl https://<your-deployment>.vercel.app/health

curl -i -X POST https://<your-deployment>.vercel.app/mcp \
  -H "Authorization: Bearer ${SHMEM_CLIENT_TOKEN}" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"curl","version":"1.0"}}}'
```

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Meaning |
| --- | --- | --- |
| `SHMEM_CLIENT_TOKEN` | One of three auth vars | Single bearer token for quickstart deploys. Maps to `SHMEM_CLIENT_USER` (default `agent@vercel`) and `SHMEM_CLIENT_AGENT` (default `mcp-client`). |
| `SHMEM_KEYS_JSON` | One of three auth vars | Full `keys.json` object for multi-user deployments with optional per-user `"root"` directories (overrides `SHMEM_CLIENT_TOKEN`). |
| `SHMEM_OAUTH_ISSUER` | One of three auth vars | OIDC issuer URL for per-user OAuth login instead of static bearer tokens. |
| `AI_GATEWAY_API_KEY` | Recommended | Vercel AI Gateway key. When no other LLM provider key is set, automatically configures `SHMEM_PROVIDER=openai`, `SHMEM_OPENAI_BASE_URL=https://ai-gateway.vercel.sh/v1`, and `SHMEM_MODEL=anthropic/claude-sonnet-5`. |
| `SHMEM_PROVIDER` | No | Explicit QA LLM provider (`anthropic`, `openai`, `gemini`, `openrouter`, `bedrock`, `vertex`, `ollama`). |
| `SHMEM_MODEL` | No | Model ID for the configured QA provider. |
| `SHMEM_OPENAI_BASE_URL` | No | Base URL for any OpenAI-compatible Chat Completions endpoint. |
| `OPENAI_API_KEY` / `ANTHROPIC_API_KEY` / `GEMINI_API_KEY` | No | Direct provider API key when not using `AI_GATEWAY_API_KEY`. |
| `SHMEM_SERVER_DOMAIN` | No | Public host advertised by the server. Defaults to `VERCEL_PROJECT_PRODUCTION_URL` or `VERCEL_URL` on Vercel. |
| `SHMEM_ROOT` | No | Data directory for SQLite databases and `keys.json`. Defaults to `/tmp/shmem`. |
| `SHMEM_EMBED_MODEL` | No | Embedding model for dense retrieval. Defaults to `off` (FTS5/BM25 keyword + recency search only) to avoid runtime model downloads. |
| `SHMEM_SHUTDOWN_DRAIN` | No | Pre-close drain window after `SIGTERM` while `/ready` returns `503`. Defaults to `0s`. |
| `SHMEM_SHUTDOWN_TIMEOUT` | No | Graceful in-flight request timeout on `SIGTERM`. Defaults to `20s`. |
| `PORT` | No | HTTP listen port. Defaults to `80`, matching Vercel Container Runtime routing. |

## Test locally

Requires Docker and Python 3. The smoke test runs the built container image on a read-only root filesystem against a stdlib-only mock OpenAI Chat Completions server in [`local-test/`](./local-test/), exercising fail-closed startup, `/health`, `/ready`, bearer auth, Streamable HTTP MCP (`initialize`, `tools/list`, `add_memory`, `recall_memory`, `ask_memory`), per-user database isolation, provider key isolation, `SIGTERM` shutdown, and default `PORT=80` with zero real API keys.

```bash
docker build -t shmem-mcp-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output:

```text
PASS  rejects startup without auth configuration (exit 1)
PASS  GET /health (200, v0.3.48)
PASS  GET /ready (200)
PASS  rejects unauthenticated MCP request (401)
PASS  rejects invalid bearer token (401)
PASS  Alice MCP initialize (200)
PASS  Alice tools/list exposes memory tools (200)
PASS  Alice add_memory stores fact (200)
PASS  Alice recall_memory retrieves stored fact (200)
PASS  per-user isolation hides Alice's facts from Bob (200)
PASS  Alice ask_memory synthesizes answer via OpenAI-compatible upstream (200)
PASS  upstream received provider API key only (never client token)
PASS  clean SIGTERM shutdown (exit 0 in 0s)
PASS  default PORT=80 with SHMEM_CLIENT_TOKEN on read-only rootfs (200)
All checks passed.
```

## Caveats

- **Ephemeral SQLite storage on Vercel Functions.** `shmem-mcp` stores facts in local SQLite files under `SHMEM_ROOT` (`/tmp/shmem`). On Vercel Functions' Container Runtime, instances scale to zero after 5 minutes of inactivity in production (30 seconds in preview), and concurrent instances do not share local disk. Writes made through `add_memory` live only for the lifetime of that instance. This setup is suitable for pre-seeded read-only knowledge corpora or ephemeral evaluation; durable multi-user read-write memory requires an external database backend (such as Turso or Postgres via [Vercel Marketplace Storage](https://vercel.com/docs/marketplace-storage)) or running on a persistent [Vercel Sandbox](https://vercel.com/docs/sandbox) with Drives.
- **Dense embeddings disabled by default.** To keep container cold starts fast and avoid downloading a 125 MB Hugging Face model on boot, the entrypoint sets `SHMEM_EMBED_MODEL=off` and `SHMEM_EMBED_DOWNLOAD=off` by default, using SQLite FTS5/BM25 keyword and temporal ranking. Override `SHMEM_EMBED_MODEL` and `SHMEM_EMBED_PROVIDER` (for example `openai`) if you want dense vector embeddings.
- **In-memory MCP session IDs.** Streamable HTTP `Mcp-Session-Id` state lives in process memory. Clients hitting a new instance after scale-to-zero or across replicas must re-initialize their MCP session.
- **Not verified in local testing.** A live Vercel build and deployment, live Vercel AI Gateway or third-party LLM provider calls, OIDC login (`SHMEM_OAUTH_ISSUER`), and Vercel cold-start latency have not been verified in the local smoke test.

## Learn more

- [Container Runtime on Vercel Functions](https://vercel.com/docs/functions/runtimes/container)
- [Deploy a container from a plain Dockerfile](https://vercel.com/changelog/deploy-a-container-from-a-plain-dockerfile)
- [OpenAI Chat Completions API with Vercel AI Gateway](https://vercel.com/docs/ai-gateway/sdks-and-apis/openai-chat-completions)
- [shmem repository](https://github.com/second-moment-ai/shmem)
