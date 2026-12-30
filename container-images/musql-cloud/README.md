---
name: musql Cloud on Vercel
slug: musql-cloud-container
description: Run musql cloud, a self-hosted libSQL/Hrana server for JIT-compiled SQLite databases, on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/musql-cloud
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/musql-cloud&project-name=musql-cloud&repository-name=musql-cloud&env=MUSQL_ADMIN_EMAIL,MUSQL_ADMIN_PASSWORD
publisher: Vercel
relatedTemplates:
  - container-images-demo
---

# musql Cloud on Vercel

Run [musql cloud](https://github.com/samyfodil/musql/blob/main/cloud/README.md), a self-hosted server for [musql](https://github.com/samyfodil/musql) (a pure-Go, columnar, JIT-compiled SQLite-compatible database), on [Vercel Functions](https://vercel.com/docs/functions) using the [Container Runtime](https://vercel.com/docs/functions/runtimes/container).

One container serves the full `musql-cloud` stack on a single HTTP/WebSocket listener:

- **libSQL / Hrana endpoints** (`/db/<org>/<name>/`) compatible with `@libsql/client` over HTTP and WebSockets
- **Built-in OIDC provider** (`/.well-known/openid-configuration`, `/oidc/*`, `/login`) with Ed25519 keys and PKCE sign-in
- **ConnectRPC management API** (`/cloud.v1.*`) for organizations, users, groups, databases, tokens, and point-in-time history
- **Web console** (`/console/`)
- **Optional AI SQL generation** (`cloud.v1.AIService/GenerateSQL`) backed by OpenAI, Anthropic, or OpenRouter

This example ships no upstream source code. The plain root [`Dockerfile`](./Dockerfile) downloads the pinned `v0.9.0` Linux release archive (`amd64` or `arm64`), verifies its SHA-256 checksum against the release `SHA256SUMS` file, and adds a thin POSIX entrypoint that renders `/tmp/musql-cloud/config.yaml` from environment variables, initializes the admin account in `/tmp/musql-cloud/data`, and runs `musql-cloud` as PID 1 on non-root UID `65532`. [`vercel.json`](./vercel.json) sets `"framework": "container"` so Vercel selects the Container preset even with `package.json` present.

> To upgrade musql, change `MUSQL_VERSION` in `Dockerfile`.

## How to deploy

Deploy with the button, or from this folder using the Vercel CLI:

```bash
vercel env add MUSQL_ADMIN_EMAIL
vercel env add MUSQL_ADMIN_PASSWORD
vercel deploy --prod
```

Once deployed, open `https://<your-deployment>.vercel.app/console/` to sign in with the configured admin email and password, create an organization and database, and mint a database token. Connect with `@libsql/client` using the returned database URL (including the trailing slash):

```ts
import { createClient } from "@libsql/client";

const db = createClient({
  url: "https://<your-deployment>.vercel.app/db/<org>/<database>/",
  authToken: process.env.MUSQL_DB_TOKEN,
});

const result = await db.execute("SELECT 1 + 1 AS total");
```

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Meaning |
| --- | --- | --- |
| `MUSQL_ADMIN_EMAIL` | Yes | Admin user email initialized on startup. The container exits immediately if unset. |
| `MUSQL_ADMIN_PASSWORD` | Yes | Admin user password passed to `musql-cloud init` via stdin. The container exits immediately if unset. |
| `MUSQL_PUBLIC_URL` | No | Public HTTPS origin used as the OIDC issuer and database URL prefix. Defaults to `https://$VERCEL_PROJECT_PRODUCTION_URL`, then `https://$VERCEL_URL`, then `http://localhost:$PORT`. |
| `PORT` | No | HTTP listen port. Defaults to `80`, matching Vercel Container Runtime routing. |
| `MUSQL_DATA_DIR` | No | Writable data directory for `state.musq`, databases, and snapshots. Defaults to `/tmp/musql-cloud/data`. |
| `MUSQL_AI_PROVIDER` | No | Enables AI SQL generation when set to `openai`, `anthropic`, or `openrouter`. |
| `MUSQL_AI_MODEL` | No | Model name passed to the configured AI provider. |
| `MUSQL_AI_API_KEY` | No | Provider API key. Falls back to `OPENAI_API_KEY`, `ANTHROPIC_API_KEY`, or `OPENROUTER_API_KEY` matching `MUSQL_AI_PROVIDER`. |
| `MUSQL_AI_BASE_URL` | No | Optional base URL override for OpenAI-compatible gateways or proxies. |
| `MUSQL_NODE_NAME` | No | Node display name written to `config.yaml` (default `node-1`). |
| `MUSQL_NODE_LOCATION` | No | Node location slug written to `config.yaml` (default `local`). |

## Test locally

Requires Docker and Python 3. The smoke test runs the built image against a stdlib-only mock OpenAI server in [`local-test/`](./local-test/), so no real API keys or cloud accounts are needed.

```bash
docker build -t musql-cloud-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output:

```text
PASS  rejects missing admin credentials at startup
PASS  OIDC discovery (200)
PASS  OIDC discovery issuer matches MUSQL_PUBLIC_URL
PASS  OIDC JWKS (200)
PASS  OIDC JWKS exposes Ed25519 signing key
PASS  root redirects to console (302)
PASS  web console (200)
PASS  web console returns HTML
PASS  rejects unauthenticated ConnectRPC call (401)
PASS  OIDC PKCE login returns access token
PASS  create org via ConnectRPC (200)
PASS  create database via ConnectRPC (200)
PASS  database response includes Hrana URL
PASS  create database token via ConnectRPC (200)
PASS  rejects unauthenticated Hrana request (401)
PASS  Hrana CREATE TABLE and INSERT (200)
PASS  Hrana SELECT query (200)
PASS  Hrana SELECT returns expected row (beta, 99)
PASS  AI SQL GenerateSQL against mock OpenAI (200)
PASS  AI SQL returns EXPLAIN-validated query
MOCK POST /v1/chat/completions auth=Bearer sk-mock-upstr model=gpt-mock
PASS  AI SQL upstream received configured provider key
PASS  clean SIGTERM shutdown (exit 0 in 0s)
PASS  default PORT=80 on read-only rootfs with VERCEL_PROJECT_PRODUCTION_URL (200)
All checks passed.
```

## Caveats

- **Ephemeral storage and scale-to-zero.** `musql-cloud` stores `state.musq`, database files, and snapshots on local disk (`/tmp/musql-cloud/data`). Vercel Functions use an ephemeral filesystem, scale to zero after idle (5 minutes in production, 30 seconds in preview), and scale horizontally across independent instances. Use this setup for disposable environments, demos, CI, or read-only analytical workloads hydrated at startup; for durable multi-write production databases, back up and restore via S3-compatible storage (`musql backup` / `musql restore`) or run the primary writer on persistent compute.
- **WebSockets and live providers.** Vercel Functions support [WebSockets](https://vercel.com/docs/functions/websockets), which Hrana `wss://` clients use. WebSocket upgrades, live AI providers, multi-node clustering, and a live Vercel deployment have not been verified in the local smoke test.
- **Request body limits.** Console file uploads and large imports are subject to [Vercel Functions request body size limits](https://vercel.com/docs/functions/limitations).

## Learn more

- [Container Runtime on Vercel Functions](https://vercel.com/docs/functions/runtimes/container)
- [Deploy a container from a plain Dockerfile](https://vercel.com/changelog/deploy-a-container-from-a-plain-dockerfile)
- [musql Cloud documentation](https://github.com/samyfodil/musql/blob/main/cloud/README.md)
