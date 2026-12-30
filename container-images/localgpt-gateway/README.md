---
name: localGPT Gateway on Vercel
slug: localgpt-gateway-container
description: Run localGPT's zero-dependency Python LLM gateway on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/localgpt-gateway
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/localgpt-gateway&project-name=localgpt-gateway&repository-name=localgpt-gateway&env=UPSTREAM_URL,LOCALGPT_CLIENT_KEYS
publisher: Vercel
relatedTemplates:
  - container-images-demo
  - python-fastapi
---

# localGPT Gateway on Vercel

Run the [localGPT](https://github.com/yazinsai/localgpt) LLM gateway on [Vercel Functions](https://vercel.com/docs/functions) using the [Container Runtime](https://vercel.com/docs/functions/runtimes/container) (beta). It puts Bearer-token client authentication, route allowlisting, and upstream API-key isolation in front of any OpenAI-compatible model endpoint (`/v1/models`, `/v1/chat/completions` with SSE streaming, and `/props`).

This example ships no upstream gateway code. The root [`Dockerfile`](./Dockerfile) fetches `server/gateway/gateway.py` at a pinned commit (`1445529`) onto `python:3.13-alpine` (about 68.6 MB) and pairs it with a small [`entrypoint.py`](./entrypoint.py) that materializes `config.json` and SHA-256-hashed `devices.json` from environment variables before `exec`-ing `gateway.py serve` as PID 1.

> `localGPT` does not publish a standalone gateway package yet. This example pins commit `14455295a952aed9a5290a84211e746477eab391`; update `LOCALGPT_COMMIT` in [`Dockerfile`](./Dockerfile) to upgrade.

## How to deploy

Deploy with the button above, or from this directory with the Vercel CLI:

```bash
vercel env add UPSTREAM_URL
vercel env add LOCALGPT_CLIENT_KEYS
vercel env add UPSTREAM_API_KEY
vercel deploy --prod
```

`vercel.json` sets `"framework": "container"` so Vercel builds the root `Dockerfile` directly on the Container Runtime (Fluid compute with Active CPU pricing).

Once deployed, call the gateway with any OpenAI-compatible client or the localGPT mobile app:

```bash
curl https://<your-deployment>.vercel.app/localgpt/health
curl -H "Authorization: Bearer <client-key>" https://<your-deployment>.vercel.app/localgpt/info
curl -H "Authorization: Bearer <client-key>" https://<your-deployment>.vercel.app/v1/models
curl -H "Authorization: Bearer <client-key>" -H "content-type: application/json" \
  -d '{"model":"anthropic/claude-sonnet-5","stream":true,"messages":[{"role":"user","content":"hello"}]}' \
  https://<your-deployment>.vercel.app/v1/chat/completions
```

To back the gateway with [Vercel AI Gateway](https://vercel.com/docs/ai-gateway/sdks-and-apis/openai-chat-completions), set `UPSTREAM_URL=https://ai-gateway.vercel.sh/v1` and `UPSTREAM_API_KEY=<your-ai-gateway-key>`.

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Default | Description |
| --- | --- | --- | --- |
| `UPSTREAM_URL` | Yes | — | Base URL of an OpenAI-compatible model server (for example `https://ai-gateway.vercel.sh/v1` or a hosted vLLM/Ollama endpoint). A trailing `/v1` is accepted and normalized. |
| `LOCALGPT_CLIENT_KEYS` | Yes | — | Comma-separated bearer tokens clients send in `Authorization: Bearer <token>`. Hashed with SHA-256 at startup and never forwarded upstream. |
| `UPSTREAM_API_KEY` | No | empty | API key sent upstream as `Authorization: Bearer <key>`. |
| `LOCALGPT_UPSTREAM_LABEL` | No | `OpenAI-compatible` | Label returned by `GET /localgpt/info`. |
| `LOCALGPT_ADVERTISE_URL` | No | `https://$VERCEL_URL` or `https://localhost` | Public HTTPS URL reported in gateway metadata. |
| `LOCALGPT_SVC_<NAME>_URL` | No | unset | Optional URL for localGPT auxiliary services (`TTS`, `STT`, `EMBEDDINGS`, `BROWSER`, `CODE`) routed under `/svc/<name>/...`. |
| `PORT` | No | `80` | HTTP listen port. Vercel Functions running containers expect traffic on port `80` by default. |

## Test locally

Requires Docker and Python 3. The smoke test builds the container image and runs it against a stdlib-only mock OpenAI server so no real API keys are used.

```bash
docker build -t localgpt-gateway-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output (each `UPSTREAM ...` line is printed by the mock server, confirming only the upstream key is forwarded):

```text
PASS  health (200)
PASS  rejects missing client key (401)
PASS  rejects invalid client key (401)
PASS  gateway info (200)
PASS  blocks unlisted route (404)
UPSTREAM GET /v1/models auth=Bearer sk-mock-u
PASS  lists models (key isolated) (200)
PASS  models payload includes mock-llm
UPSTREAM POST /v1/chat/completions auth=Bearer sk-mock-u
PASS  chat completion (200)
PASS  chat completion text
UPSTREAM POST /v1/chat/completions auth=Bearer sk-mock-u
PASS  streaming chat completion (200)
PASS  stream ends with [DONE]
All checks passed.
```

## Caveats

- **Stateless device keys.** Upstream `gateway.py` stores QR-paired devices on local disk (`devices.json`). Because Vercel Functions scale across instances with ephemeral filesystems, this example pre-provisions client tokens from `LOCALGPT_CLIENT_KEYS` at startup; runtime pairing (`POST /localgpt/pair`) and revocation (`DELETE /localgpt/device`) are per-instance only unless backed by external storage.
- **Reachable upstream required.** Vercel Functions cannot reach `127.0.0.1` on your laptop directly. Point `UPSTREAM_URL` at an HTTPS OpenAI-compatible provider (such as [Vercel AI Gateway](https://vercel.com/docs/ai-gateway/sdks-and-apis/openai-chat-completions)), a hosted vLLM/Ollama server, or a private HTTPS tunnel.
- **Vercel Function limits.** Container functions inherit [Vercel Functions limits](https://vercel.com/docs/functions/limitations), including the 4.5 MB request body limit (smaller than upstream `gateway.py`'s 64 MB `MAX_BODY`) and Function max duration (300s on Hobby; 300s default / 800s max on Pro and Enterprise) for long-running streaming responses.

## Learn more

- [Container Runtime on Vercel Functions](https://vercel.com/docs/functions/runtimes/container)
- [Deploy a container from a plain Dockerfile](https://vercel.com/changelog/deploy-a-container-from-a-plain-dockerfile)
- [Deploy Python apps on Vercel using Docker](https://vercel.com/kb/guide/vercel-docker-python-apps)
- [OpenAI Chat Completions API with Vercel AI Gateway](https://vercel.com/docs/ai-gateway/sdks-and-apis/openai-chat-completions)
- [localGPT gateway documentation](https://github.com/yazinsai/localgpt/blob/main/server/gateway/README.md)
