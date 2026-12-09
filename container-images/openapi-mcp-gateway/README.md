---
name: OpenAPI MCP Gateway on Vercel
slug: openapi-mcp-gateway-container
description: Run openapi-mcp-gateway, an open-source OpenAPI-to-MCP server with per-client OAuth 2.1 scopes, parameter guardrails, and dynamic exposure, on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/openapi-mcp-gateway
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/openapi-mcp-gateway&project-name=openapi-mcp-gateway&repository-name=openapi-mcp-gateway&env=MCP_CLIENT_SECRET
publisher: Vercel
relatedTemplates:
  - container-images-demo
  - python-fastapi
---

# OpenAPI MCP Gateway on Vercel

Run [openapi-mcp-gateway](https://github.com/mroops0111/openapi-mcp-gateway), an open-source Python gateway that mounts any OpenAPI specification as a [Model Context Protocol (MCP)](https://modelcontextprotocol.io/) Streamable HTTP server from one YAML file, on [Vercel Functions](https://vercel.com/docs/functions) using the [Container Runtime](https://vercel.com/docs/functions/runtimes/container).

Instead of exposing every operation in an API directly to an agent, `openapi-mcp-gateway` enforces access control and context boundaries at the gateway:

- **Per-client OAuth 2.1 / OIDC scopes**: issue scoped tokens (`client_credentials`, `authorization_code`, or external OIDC `token_exchange`) so each agent only lists and calls the operations its scopes allow.
- **Deterministic parameter guardrails & response shaping**: hide, pin, or enum-constrain parameters and reshape upstream payloads with JSONata before responses reach the model.
- **Dynamic exposure**: serve large OpenAPI specs as three meta-tools (search, describe, call) so hundred-endpoint APIs stay within model context windows.
- **Built-in health & discovery endpoints**: `GET /healthz` plus RFC 8414 and RFC 9728 `/.well-known/` OAuth metadata routes.

This example ships no upstream gateway source code. The plain root [`Dockerfile`](./Dockerfile) fetches `openapi-mcp-gateway` at release `v1.0.1` (pinned commit `2873b894c9a1fd8de87a59cdb9aa1ebc7889a8f1`), installs the wheel with the `[redis,oidc]` extras into an isolated virtual environment, and starts Uvicorn as PID 1 via a thin POSIX entrypoint that:

- Binds `0.0.0.0:$PORT` (defaulting to `80`, matching Vercel Container Runtime routing).
- Populates `url` for OAuth 2.1 discovery metadata from `GATEWAY_PUBLIC_URL`, `VERCEL_PROJECT_PRODUCTION_URL`, or `VERCEL_URL`.
- Automatically enables the shared Redis token store (`store.type: redis`) when `REDIS_URL` (or `KV_URL`) is set.
- Runs as non-root UID `10001` with `STOPSIGNAL SIGTERM` for clean scale-down.

[`vercel.json`](./vercel.json) sets `"framework": "container"` so Vercel selects the Container preset with `package.json` present.

## How to deploy

Edit [`config.yml`](./config.yml) to mount your OpenAPI specs and credentials (by default it mounts a read-only subset of PokéAPI at `/pokeapi/mcp` protected by `MCP_CLIENT_SECRET`), then deploy with the button above or from this folder using the Vercel CLI:

```bash
vercel env add MCP_CLIENT_SECRET
# Optional: attach Upstash Redis or Redis Cloud from the Vercel Marketplace for shared OAuth tokens
# vercel install upstash
vercel deploy --prod
```

Once deployed, verify health and mint a scoped OAuth token for the default `agent` client:

```bash
curl https://<your-deployment>.vercel.app/healthz

TOKEN=$(curl -s -X POST https://<your-deployment>.vercel.app/pokeapi/token \
  -H "Content-Type: application/x-www-form-urlencoded" \
  -d "grant_type=client_credentials&client_id=agent&client_secret=${MCP_CLIENT_SECRET}" \
  | python3 -c 'import json,sys; print(json.load(sys.stdin)["access_token"])')

curl -X POST https://<your-deployment>.vercel.app/pokeapi/mcp \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "Content-Type: application/json" \
  -H "Accept: application/json, text/event-stream" \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"curl","version":"1.0"}}}'
```

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Meaning |
| --- | --- | --- |
| `MCP_CLIENT_SECRET` | Yes (default config) | OAuth 2.1 `client_secret` for the pre-registered `agent` client in `config.yml`. Startup fails closed if unset. |
| `GATEWAY_PUBLIC_URL` | No | Public origin advertised in OAuth 2.1 discovery documents and redirect URLs. Defaults to `https://$VERCEL_PROJECT_PRODUCTION_URL` or `https://$VERCEL_URL` on Vercel. |
| `REDIS_URL` | No | Redis connection URL (also falls back to `KV_URL`) for sharing OAuth tokens and client registrations across Function instances (for example, [Upstash Redis](https://vercel.com/marketplace/upstash) or Redis Cloud from [Vercel Marketplace](https://vercel.com/docs/marketplace-storage)). |
| `GATEWAY_REDIS_PREFIX` | No | Redis key prefix when `REDIS_URL` is set (defaults to `mcp_gw`). |
| `GATEWAY_CONFIG` | No | Path to a YAML config file inside the container (defaults to `/app/config/config.yml`). |
| `GATEWAY_UPSTREAM_BASE_URL` | No | Optional upstream `base_url` override applied to servers that omit `base_url` in config. |
| `GATEWAY_LOG_LEVEL` | No | Log level: `DEBUG`, `INFO` (default), `WARNING`, `ERROR`, or `CRITICAL`. |
| `PORT` | No | HTTP listen port. Defaults to `80`, matching Vercel Container Runtime routing. |

Any additional upstream API credentials you reference as `${VAR}` in `config.yml` (such as `GITHUB_TOKEN`) should also be added as Vercel environment variables.

## Test locally

Requires Docker and Python 3. The smoke test runs the built image against a stdlib-only mock OpenAPI server in [`local-test/`](./local-test/), exercising per-client OAuth scopes (`reader` vs `writer`), hidden/pinned parameter guardrails, JSONata response shaping, dynamic 3-tool exposure, `SIGTERM` shutdown, and default `PORT=80` on a read-only root filesystem with no real API keys or external network calls.

```bash
docker build -t openapi-mcp-gateway-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output:

```text
PASS  rejects missing upstream/client secrets at startup
PASS  healthz endpoint (200)
PASS  healthz lists catalog and dynamic servers
PASS  unauthenticated MCP request rejected (401)
PASS  401 includes RFC 9728 WWW-Authenticate metadata header
PASS  OAuth authorization server metadata (200)
PASS  OAuth metadata advertises public token_endpoint
PASS  OAuth protected resource metadata (200)
PASS  rejects wrong OAuth client secret (401)
PASS  mints reader OAuth token (items:read) (200)
PASS  mints writer OAuth token (items:read items:write) (200)
PASS  reader MCP initialize (200)
PASS  reader MCP tools/list (200)
PASS  reader sees read tools only and hidden tenant param is omitted
PASS  reader calls list_items (200)
PASS  list_items returns JSONata-shaped acme items only
PASS  mock upstream received pinned tenant=acme and shared Bearer credential
PASS  reader blocked from create_item (200)
PASS  scope enforcement rejects reader create_item (requires items:write)
PASS  writer MCP initialize (200)
PASS  writer MCP tools/list (200)
PASS  writer sees read+write tools (delete blocked by policy)
PASS  writer calls create_item (200)
PASS  mock upstream created item with shared Bearer credential
PASS  dynamic MCP initialize (200)
PASS  dynamic MCP tools/list (200)
PASS  dynamic endpoint exposes 3 context-efficient meta-tools
PASS  clean SIGTERM shutdown (exit 0 in 1s)
PASS  default PORT=80 on read-only rootfs (200)
All checks passed.
```

## Caveats

- **Shared Redis store for multi-instance OAuth.** Without `REDIS_URL`, `openapi-mcp-gateway` keeps OAuth tokens and client registrations in process memory, which resets on scale-to-zero (5 minutes idle in production, 30 seconds in preview) and is not shared across concurrent instances. Attach a Redis database from [Vercel Marketplace](https://vercel.com/docs/marketplace-storage) for production OAuth deployments.
- **In-memory MCP Streamable HTTP sessions.** Even with `store.type: redis`, Redis stores OAuth tokens and client registrations rather than MCP `StreamableHTTPSessionManager` session IDs. Clients that hit a fresh instance after scale-to-zero or across replicas need to re-initialize their MCP session.
- **Remote OpenAPI spec fetch at cold start.** Spec URLs in `config.yml` are fetched on startup. To keep cold starts fast and avoid runtime dependency on third-party spec hosts, bundle your OpenAPI spec files alongside `config.yml` and reference them by relative path.
- **Semantic search extra omitted.** The image includes `[redis,oidc]` extras but omits `[embeddings]` to keep image size small (~285 MB). If you enable `exposure.search.semantic`, add `embeddings` to the `uv pip install` extras in [`Dockerfile`](./Dockerfile).
- **Unverified in local testing.** A live Vercel build and deployment, real Marketplace Redis persistence across instances, external OIDC identity providers (`authorization_code` / `token_exchange`), and Vercel cold-start latency have not been verified in the local smoke test.

## Learn more

- [Container Runtime on Vercel Functions](https://vercel.com/docs/functions/runtimes/container)
- [Deploy a container from a plain Dockerfile](https://vercel.com/changelog/deploy-a-container-from-a-plain-dockerfile)
- [Storage on Vercel Marketplace](https://vercel.com/docs/marketplace-storage)
- [openapi-mcp-gateway repository](https://github.com/mroops0111/openapi-mcp-gateway)
