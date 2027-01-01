---
name: Laravel Rust on Vercel
slug: laravel-rust-container
description: Run Laravel Rust, a full-stack Rust + Inertia web framework, on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - Tailwind
githubUrl: https://github.com/vercel/examples/tree/main/container-images/laravel-rust
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/laravel-rust&project-name=laravel-rust&repository-name=laravel-rust&env=APP_KEY
publisher: Vercel
relatedTemplates:
  - container-images-demo
  - rust-axum
---

# Laravel Rust on Vercel

Run [Laravel Rust](https://github.com/laravel/rust) on [Vercel Functions](https://vercel.com/docs/functions) using the [Container Runtime](https://vercel.com/docs/functions/runtimes/container). Laravel Rust is a full-stack web framework built on Axum and Tokio with Inertia + React + Tailwind, typed validation, database models, migrations, queues, workflows, and broadcasting.

This example ships no application source code. `Dockerfile.vercel` fetches `laravel/rust` at a pinned commit, builds the Vite/Inertia frontend assets with Node 24, compiles the release Rust binary with Rust 1.99, and packages the binary with `public/`, `resources/views/`, and `storage/` into a slim Debian runtime image (about 222 MB uncompressed / 56 MB compressed).

A small entrypoint wrapper maps Vercel's `PORT` (default `80`) to `SERVER_PORT` and derives `APP_URL` from Vercel's [System Environment Variables](https://vercel.com/docs/environment-variables/system-environment-variables) (`VERCEL_PROJECT_PRODUCTION_URL` in production, `VERCEL_URL` on previews) when `APP_URL` is not explicitly set, so Laravel Rust's production `TrustHosts` middleware accepts deployment traffic automatically.

> Laravel Rust is in beta with no tagged release on the starter repository yet. This example pins commit `af5a71e`; change `LARAVEL_RUST_COMMIT` in `Dockerfile.vercel` to upgrade.

## How to deploy

Generate a 32-byte base64 `APP_KEY` (for example `echo "base64:$(openssl rand -base64 32)"` or `docker run --rm laravel-rust-on-vercel key:generate --show`), then deploy with the button or from this folder:

```bash
vercel env add APP_KEY
vercel deploy --prod
```

Then verify the deployment:

```bash
curl https://<your-deployment>.vercel.app/up
curl https://<your-deployment>.vercel.app/api/version
```

Open `https://<your-deployment>.vercel.app/` in a browser to view the Inertia + React welcome page.

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Meaning |
| --- | --- | --- |
| `APP_KEY` | Yes | 32-byte base64 key (`base64:...`) used to encrypt cookies and sessions. Requests to `/` return `500` without it. |
| `APP_URL` | No | Public URL for `TrustHosts` and URL generation. Derived automatically from `VERCEL_PROJECT_PRODUCTION_URL` / `VERCEL_URL` if unset. |
| `APP_ENV` | No | `production` by default in the image. |
| `APP_DEBUG` | No | `false` by default in the image. |
| `SESSION_DRIVER` | No | `cookie` by default (stateless encrypted cookies). Set `database` or `redis` when backed by external storage. |
| `CACHE_STORE` | No | `memory` by default. Set `database` or `redis` for shared cache across instances. |
| `DATABASE_URL` | No | PostgreSQL connection string (for example from a [Vercel Marketplace](https://vercel.com/docs/marketplace-storage) Neon, Supabase, Prisma Postgres, or AWS Aurora Postgres integration). |
| `REDIS_URL` | No | Redis / Valkey connection string (for example from Marketplace Redis or Upstash Redis). |
| `PORT` | No | Defaults to `80` in the image, matching Vercel's Container Runtime default; forwarded to `SERVER_PORT`. |
| `SERVER_SHUTDOWN_TIMEOUT` | No | `20` seconds by default, fitting within Vercel's 30-second `SIGTERM` grace period. |

## Test locally

Requires Docker, `curl`, and Python 3. No real secrets or external database are needed — the smoke test generates a throwaway `APP_KEY` using the image itself and tests default `PORT=80`, Vercel system env var host derivation, `TrustHosts` rejection, JSON API, Inertia HTML and XHR responses, Vite assets, encrypted `Secure` session cookies, CSRF protection, `404` fallback, clean `SIGTERM` shutdown, and custom `PORT` override.

```bash
docker build -f Dockerfile.vercel -t laravel-rust-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output:

```text
PASS  key:generate --show produces base64 key
PASS  health on default PORT=80 (/up) (200)
PASS  rejects untrusted Host header (400)
PASS  JSON API (/api/version) (200)
PASS  API response includes laravel version
PASS  Inertia welcome page (/) (200)
PASS  encrypted Secure session cookie set
PASS  Vite manifest (/build/manifest.json) (200)
PASS  built Vite JS asset (/build/assets/app-a0SRAFGt.js) (200)
PASS  Inertia XHR version mismatch (409)
PASS  Inertia XHR JSON page (/) (200)
PASS  Inertia JSON returns Welcome component
PASS  CSRF rejects unauthenticated POST (419)
PASS  404 fallback (/does-not-exist) (404)
PASS  clean SIGTERM shutdown (exit 0)
PASS  custom PORT override (/api/version) (200)
All checks passed.
```

The first build takes a few minutes because it builds the Vite assets and compiles the `laravel-rust` crate graph in release mode.

## Caveats

- **Ephemeral filesystem and multi-instance state.** Vercel Functions scale horizontally and scale to zero when idle; local `storage/` and in-memory cache do not persist across instances or deploys. Use an S3-compatible disk (`AWS_*`) or Vercel Blob for uploads, and a Marketplace Postgres or Redis integration for `SESSION_DRIVER`, `CACHE_STORE`, and application data.
- **Trusted proxies and multiple custom domains.** If your app reads forwarded client IPs or serves multiple custom domains beyond `APP_URL`, configure `middleware.trust_proxies(...)` and `middleware.trust_hosts(...)` in `src/app.rs`.
- **Background queues and schedules.** Container Functions scale to zero when idle, so do not run continuous `queue:work` processes inside the web container. Run `queue:work` as a [Vercel Daemon](https://vercel.com/kb/guide/vercel-functions-containers-daemons) and trigger scheduled tasks with [Vercel Cron Jobs](https://vercel.com/docs/schedules/cron-jobs).
- **Database migrations.** Run `migrate` as part of your release or CI workflow rather than on every container cold start.

## Learn more

- [Container Runtime on Vercel](https://vercel.com/docs/functions/runtimes/container)
- [Deploy Rust on Vercel with Docker](https://vercel.com/kb/guide/deploy-rust-on-vercel-with-docker)
- [Laravel Rust Deployment Documentation](https://laravel.com/rust/docs/deployment)
