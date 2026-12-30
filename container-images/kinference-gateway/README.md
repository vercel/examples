---
name: Kinference Gateway on Vercel
slug: kinference-gateway-container
description: Run Kinference's standalone Rust HTTP gateway (gatewayd) on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/kinference-gateway
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/kinference-gateway&project-name=kinference-gateway&repository-name=kinference-gateway&env=KINFERENCE_CLIENT_KEY,OPENAI_API_KEY
publisher: Vercel
relatedTemplates:
  - container-images-demo
  - rust-axum
---

# Kinference Gateway on Vercel

Run [`gatewayd`](https://github.com/Kinference-AI/kinference), the standalone Rust HTTP data plane from [Kinference](https://kinference.ai), on [Vercel Functions](https://vercel.com/docs/functions) using the [Container Runtime](https://vercel.com/docs/functions/runtimes/container). Expose a single authenticated endpoint in front of OpenAI, Anthropic, or external OpenAI-compatible inference servers (such as vLLM or LiteLLM), with upstream credential injection, SSE streaming, OpenMetrics telemetry, and graceful `SIGTERM` draining.

This example ships no upstream gateway code. The root `Dockerfile` fetches Kinference at a pinned commit, compiles only the `gatewayd` crate in release mode (`cargo build --release --locked -p gatewayd`), and copies the stripped binary into `debian:trixie-slim` running as a non-root user (about 43 MB compressed). At container startup, `entrypoint.sh` renders `gatewayd`'s YAML configuration from environment variables, binds `0.0.0.0:$PORT` (default `80`), proxies `/healthz/ready` and `/metrics` to `gatewayd`'s local admin listener, and `exec`s `gatewayd` so it receives `SIGTERM` directly.

> This example pins commit `51f1182` on `main` because earlier alpha tags predate `gatewayd`'s `DialableBackend` and `ApiKey` auth support. Change `KINFERENCE_COMMIT` in `Dockerfile` to upgrade.

## How to use

Deploy with the button above, or from this folder:

```bash
vercel env add KINFERENCE_CLIENT_KEY
vercel env add OPENAI_API_KEY
# Optional: enable Anthropic /v1/messages routes too
vercel env add ANTHROPIC_API_KEY
vercel deploy --prod
```

`vercel.json` sets `"framework": "container"` so Vercel builds the root `Dockerfile` on the Container Runtime even alongside `package.json`.

Then call your deployment:

```bash
# Readiness probe
curl https://<your-deployment>.vercel.app/healthz/ready

# OpenAI-compatible routes (require Authorization: Bearer <KINFERENCE_CLIENT_KEY>)
curl -H "Authorization: Bearer <client-key>" \
  https://<your-deployment>.vercel.app/v1/models

curl -H "Authorization: Bearer <client-key>" -H "content-type: application/json" \
  -d '{"model":"gpt-4o-mini","messages":[{"role":"user","content":"hello"}]}' \
  https://<your-deployment>.vercel.app/v1/chat/completions

# Anthropic Messages route (requires x-api-key: <KINFERENCE_CLIENT_KEY>)
curl -H "x-api-key: <client-key>" -H "anthropic-version: 2023-06-01" \
  -H "content-type: application/json" \
  -d '{"model":"claude-sonnet-4-5","max_tokens":64,"messages":[{"role":"user","content":"hello"}]}' \
  https://<your-deployment>.vercel.app/v1/messages

# OpenMetrics endpoint (requires Authorization: Bearer <KINFERENCE_CLIENT_KEY>)
curl -H "Authorization: Bearer <client-key>" \
  https://<your-deployment>.vercel.app/metrics
```

Requests without a matching `KINFERENCE_CLIENT_KEY` header fail route matching with `404` and never reach upstream providers. Before dialing upstream, `gatewayd` strips client `Authorization` and `x-api-key` headers via `request_header_modifier` and injects only the configured provider credential.

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Default | Meaning |
| --- | --- | --- | --- |
| `KINFERENCE_CLIENT_KEY` | Yes | — | Shared key clients send (`Authorization: Bearer <key>` for OpenAI and `/metrics`, `x-api-key: <key>` for Anthropic). The container refuses to start without it. |
| `OPENAI_API_KEY` | One of OpenAI / Anthropic | — | Enables `/v1/models`, `/v1/chat/completions`, and `/v1/responses` and injects `Authorization: Bearer <key>` upstream. |
| `ANTHROPIC_API_KEY` | One of OpenAI / Anthropic | — | Enables `/v1/messages` and injects `x-api-key: <key>` upstream. |
| `PORT` | No | `80` | HTTP port `gatewayd` binds on `0.0.0.0`. `80` matches Vercel Container Runtime's default. |
| `DRAIN_GRACE` | No | `25` | Seconds `gatewayd` waits for in-flight requests to finish on `SIGTERM` (under Vercel's 30-second grace period). |
| `RUST_LOG` | No | `info` | Tracing filter for JSON logs written to stdout. |
| `OPENAI_UPSTREAM_HOST`, `OPENAI_UPSTREAM_PORT`, `OPENAI_UPSTREAM_TLS`, `OPENAI_UPSTREAM_PATH_PREFIX` | No | `api.openai.com`, `443`, `true`, `""` | Override the OpenAI upstream target (for example, to front an external vLLM or LiteLLM endpoint or run local tests). |
| `ANTHROPIC_UPSTREAM_HOST`, `ANTHROPIC_UPSTREAM_PORT`, `ANTHROPIC_UPSTREAM_TLS`, `ANTHROPIC_UPSTREAM_PATH_PREFIX` | No | `api.anthropic.com`, `443`, `true`, `""` | Override the Anthropic upstream target. |

## Test locally

Requires Docker and Python 3. The smoke test runs the container against a stdlib-only mock OpenAI and Anthropic upstream, so no real API keys are used.

```bash
docker build -t kinference-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output:

```text
PASS  healthz readiness (200)
PASS  rejects missing client key (404)
PASS  rejects wrong client key (404)
PASS  rejects unauthenticated metrics (404)
PASS  OpenMetrics endpoint (200)
PASS  metrics exposes gateway_* series
PASS  OpenAI list models (200)
PASS  OpenAI chat completion (200)
PASS  OpenAI completion body
PASS  OpenAI SSE streaming (200)
PASS  stream ends with [DONE]
PASS  OpenAI Responses API (200)
PASS  Anthropic Messages API (200)
PASS  Anthropic response body
PASS  client key never sent to upstream
PASS  refuses start without KINFERENCE_CLIENT_KEY
PASS  default PORT=80 as non-root (200)
PASS  clean SIGTERM shutdown (exit 0 in 217ms)

--- Upstream mock log ---
UPSTREAM GET /v1/models auth=Bearer sk-mock-openai
UPSTREAM POST /v1/chat/completions auth=Bearer sk-mock-openai x-api-key= model=gpt-mock stream=None
UPSTREAM POST /v1/chat/completions auth=Bearer sk-mock-openai x-api-key= model=gpt-mock stream=True
UPSTREAM POST /v1/responses auth=Bearer sk-mock-openai x-api-key= model=gpt-mock stream=None
UPSTREAM POST /v1/messages auth= x-api-key=sk-ant-mock-upstream model=claude-mock stream=None
-------------------------
All checks passed.
```

## Caveats

- **Standalone data plane only.** This example deploys `gatewayd` with static YAML config rendered from environment variables and omits Kinference's Kubernetes control-plane binary (`kinference`). Kubernetes CRD discovery, ZMQ vLLM KV-cache prefix-aware routing, and leader election require a Kubernetes cluster and are not active here.
- **Per-instance metrics and scaling.** Vercel Functions scale horizontally and scale to zero after idle periods (5 minutes in production, 30 seconds in preview). The `/metrics` endpoint reflects only the Function instance handling that request; send structured JSON stdout logs to an external observability backend for fleet-wide visibility.
- **Function limits apply.** Custom container images run as Vercel Functions with Fluid compute and Active CPU pricing, so Vercel Function limits (such as request body size and maximum invocation duration) apply to long-running streaming responses.

## Learn more

- [Container Runtime on Vercel](https://vercel.com/docs/functions/runtimes/container)
- [Deploy Rust on Vercel with Docker](https://vercel.com/kb/guide/deploy-rust-on-vercel-with-docker)
- [Kinference documentation](https://kinference.ai/docs/)
