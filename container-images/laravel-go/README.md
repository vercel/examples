---
name: Laravel Go on Vercel
slug: laravel-go-container
description: Run Laravel Go, Laravel's full-stack Go and Inertia web framework, on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - Tailwind
githubUrl: https://github.com/vercel/examples/tree/main/container-images/laravel-go
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/laravel-go&project-name=laravel-go&repository-name=laravel-go&env=APP_KEY
publisher: Vercel
relatedTemplates:
  - container-images-demo
---

# Laravel Go on Vercel

Run [Laravel Go](https://github.com/laravel/go), Laravel's full-stack Go web framework with Inertia, React, and Tailwind v4, on [Vercel Functions](https://vercel.com/docs/functions) using the [Container runtime](https://vercel.com/docs/functions/runtimes/container).

This example contains no upstream application code. The root [`Dockerfile`](./Dockerfile) fetches `laravel/go` at the pinned release tag (`v0.1.1`), builds its Vite/React/Inertia frontend assets, compiles a static Go 1.27 binary, and ships both on an `alpine:3.22` non-root image (about 65 MB). [`vercel.json`](./vercel.json) sets `"framework": "container"` so Vercel selects the Container preset even with `package.json` present.

The container entrypoint binds `0.0.0.0:$PORT` (defaulting to port `80`), derives `APP_URL` from `VERCEL_PROJECT_PRODUCTION_URL` or `VERCEL_URL` when `APP_URL` is unset so Laravel's `TrustHosts` middleware accepts Vercel deployment hosts, and uses `exec` so `SIGTERM` triggers Laravel's built-in graceful shutdown directly.

> This example pins `LARAVEL_GO_VERSION=v0.1.1` in `Dockerfile`. Update that build arg to upgrade.

## How to use

Generate an application encryption key (`APP_KEY`):

```bash
docker build -t laravel-go-on-vercel .
docker run --rm --entrypoint /app/laravel-go laravel-go-on-vercel key:generate --show
```

Deploy with the Vercel CLI from this folder:

```bash
vercel env add APP_KEY
vercel deploy --prod
```

To attach a Postgres database or Redis store from [Vercel Marketplace](https://vercel.com/docs/marketplace-storage), run `vercel install neon` (injects `DATABASE_URL`) or `vercel install upstash` / `vercel install redis` (injects `REDIS_URL`), then redeploy.

Once deployed, verify the endpoints:

```bash
curl https://<your-deployment>.vercel.app/up
curl https://<your-deployment>.vercel.app/api/version
```

Open `https://<your-deployment>.vercel.app/` in a browser to see the Inertia + React welcome page.

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Meaning |
| --- | --- | --- |
| `APP_KEY` | Yes | 32-byte encryption key (`base64:...`) for encrypted cookies and sessions. Invalid keys fail fast at startup. |
| `APP_URL` | No | Public base URL used by Laravel's `TrustHosts` middleware and URL generator. Defaults to `https://$VERCEL_PROJECT_PRODUCTION_URL` (production) or `https://$VERCEL_URL` (preview) when unset; set explicitly for custom domains. |
| `APP_ENV` | No | Defaults to `production` in the image. |
| `PORT` | No | Defaults to `80` in the image, matching Vercel's default container port. |
| `DATABASE_URL` | No | Postgres connection string (for example from Neon, Supabase, or Prisma Postgres on Vercel Marketplace). The starter boots without a database when unset. |
| `REDIS_URL` | No | Redis connection string (for example from Redis or Upstash on Vercel Marketplace) for shared cache, sessions, or queues. |
| `SESSION_DRIVER` | No | Defaults to `cookie` in the image for stateless multi-instance Functions. Set to `database` or `redis` when backed by an external store. |
| `CACHE_STORE` | No | Defaults to `memory` in the image. Set to `database` or `redis` for cache shared across instances. |
| `QUEUE_CONNECTION` | No | Defaults to `sync` in the image. Set to `database`, `redis`, or `sqs` when running dedicated queue workers. |
| `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT` | No | OTLP/HTTP trace endpoint URL (with optional `OTEL_EXPORTER_OTLP_TRACES_HEADERS`) to export OpenTelemetry spans. |

## Test locally

Requires Docker and Python 3. The smoke test runs the built image against a local stdlib-only mock OTLP collector and uses an ephemeral generated `APP_KEY` — no external accounts or real secrets are needed.

```bash
docker build -t laravel-go-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output:

```text
PASS  rejects invalid APP_KEY at startup
PASS  health endpoint /up (200)
PASS  JSON API /api/version (200)
PASS  API returns laravel version JSON
PASS  Inertia welcome page / (200)
PASS  compiled Vite JS asset (200)
PASS  Inertia XHR JSON response (200)
PASS  Inertia payload renders Welcome component
PASS  sets encrypted session cookie
PASS  static asset /favicon.ico (200)
PASS  rejects untrusted Host header (400)
PASS  web 404 fallback (404)
PASS  API JSON 404 fallback (404)
PASS  API 404 returns JSON content-type
OTLP POST /v1/traces bytes=1830 content-type=application/x-protobuf token=mock-secret-token
PASS  clean SIGTERM shutdown (exit 0 in 0s)
PASS  exports OTLP traces to mock collector with configured header
PASS  default PORT=80 with VERCEL_PROJECT_PRODUCTION_URL (200)
All checks passed.
```

## Caveats

- **Stateless Function instances and ephemeral disk.** Vercel Functions have a read-only root filesystem with ephemeral `/tmp` scratch space and scale horizontally across instances. Keep `SESSION_DRIVER=cookie` (or switch to Postgres/Redis), switch `CACHE_STORE` from `memory` to Postgres/Redis for shared caching, and configure S3-compatible object storage instead of `FILESYSTEM_DISK=local`.
- **Trusted hosts (`APP_URL`).** In `APP_ENV=production`, Laravel Go rejects requests whose `Host` header does not match `APP_URL` with `400 Bad Request`. The entrypoint automatically derives `APP_URL` from `VERCEL_PROJECT_PRODUCTION_URL` (production) or `VERCEL_URL` (preview), but if you serve traffic from additional custom domains, set `APP_URL` or configure `middleware.TrustHosts` accordingly.
- **Background workers, schedules, and Reverb WebSockets.** `QUEUE_CONNECTION=sync` runs jobs inline during a request. For asynchronous background workers (`queue:work`), run a separate worker such as [Vercel Daemons](https://vercel.com/docs/daemons/limits) (beta); trigger scheduled commands via Vercel Cron instead of an always-on scheduler; and note that [Vercel Functions WebSockets](https://vercel.com/docs/functions/websockets) close when a function reaches its maximum duration.
- **Database migrations.** When using `DATABASE_URL`, run `./laravel-go migrate` against your Postgres database as part of your release workflow.

## Learn more

- [Container Runtime on Vercel Functions](https://vercel.com/docs/functions/runtimes/container)
- [Deploy Go apps on Vercel using Docker](https://vercel.com/kb/guide/deploy-go-using-docker-vercel)
- [Storage on Vercel Marketplace](https://vercel.com/docs/marketplace-storage)
- [Laravel Go documentation](https://laravel.com/go/docs)
