---
name: Dropshelf on Vercel
slug: dropshelf-container
description: Run Dropshelf, an open-source artifact shelf and MCP server for AI agents, on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/dropshelf
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/dropshelf&project-name=dropshelf&repository-name=dropshelf&env=DROPSHELF_SERVER_BASE_DOMAIN,DROPSHELF_DATABASE_URL,DROPSHELF_STORAGE_S3_BUCKET,DROPSHELF_STORAGE_S3_REGION,AWS_ACCESS_KEY_ID,AWS_SECRET_ACCESS_KEY,DROPSHELF_AUTH_OIDC_ISSUER,DROPSHELF_AUTH_OIDC_CLIENT_ID,DROPSHELF_AUTH_OIDC_CLIENT_SECRET,DROPSHELF_AUTH_SESSION_SECRETS,DROPSHELF_AUTH_ADMINS_EMAILS
publisher: Vercel
relatedTemplates:
  - container-images-demo
  - go
---

# Dropshelf on Vercel

Run [Dropshelf](https://github.com/dropshelf/dropshelf), an open-source artifact shelf for AI agents, on [Vercel Functions](https://vercel.com/docs/functions) using the [Container Runtime](https://vercel.com/docs/functions/runtimes/container). Agents (Claude Code, Codex, Cursor, OpenCode, or any MCP client) publish dashboards, reports, and interactive prototypes over MCP, CLI, or REST, and each drop gets its own subdomain (`<slug>.<base-domain>`) and single-label version previews (`v<n>--<slug>.<base-domain>`), backed by Postgres, S3-compatible object storage, and OIDC sign-in.

This example contains no upstream Dropshelf source code. The root `Dockerfile` fetches Dropshelf at pinned release `v0.2.0` (`3479716`), builds the React/Vite dashboard with Node 26, compiles the static Go server binary (`CGO_ENABLED=0`) with the dashboard embedded, and ships it in a minimal non-root Alpine image (about 27 MB compressed / 105 MB unpacked). At startup, `entrypoint.sh` maps Vercel's `$PORT` (default `80`) to `DROPSHELF_SERVER_LISTEN`, places ephemeral spool and cache directories under `/tmp`, sets shutdown drain timeouts inside Vercel's 30-second `SIGTERM` grace period, and `exec`s `dropshelf-server serve`.

> This example pins release `v0.2.0` (commit `34797161a649fdf8beaef1545932d31af08a8d73`). Update `DROPSHELF_REF` and `DROPSHELF_COMMIT` in `Dockerfile` to upgrade.

## How to use

### 1. Provision backing services

Dropshelf requires three external dependencies:

- **Postgres 14+** — install a managed Postgres integration (Neon, Supabase, or Prisma Postgres) from [Vercel Marketplace Postgres](https://vercel.com/docs/postgres). Schema migrations run automatically on startup (`database.autoMigrate` defaults to `true`).
- **Object storage** — an Amazon S3 bucket or an S3-compatible store such as Cloudflare R2 or Tigris (GCS and Azure Blob are also supported via `DROPSHELF_STORAGE_DRIVER`).
- **OIDC identity provider** — an application registered with Auth0, Entra ID, Okta, or Clerk whose redirect URI is `https://<your-base-domain>/auth/callback`.

### 2. Configure wildcard domains on Vercel

Add both your control host (`drop.example.com`) and its wildcard domain (`*.drop.example.com`) to the Vercel project. Point the domain to Vercel's nameservers (or delegate DNS-01 certificate validation) so [Vercel Wildcard Domains](https://vercel.com/docs/platforms/multi-tenant-platforms/quickstart) automatically issue and renew a wildcard TLS certificate covering `<slug>.drop.example.com` and `v<n>--<slug>.drop.example.com`.

### 3. Set environment variables and deploy

Deploy with the button above, or from this folder:

```bash
vercel env add DROPSHELF_SERVER_BASE_DOMAIN
vercel env add DROPSHELF_DATABASE_URL
vercel env add DROPSHELF_STORAGE_S3_BUCKET
vercel env add DROPSHELF_STORAGE_S3_REGION
vercel env add AWS_ACCESS_KEY_ID
vercel env add AWS_SECRET_ACCESS_KEY
vercel env add DROPSHELF_AUTH_OIDC_ISSUER
vercel env add DROPSHELF_AUTH_OIDC_CLIENT_ID
vercel env add DROPSHELF_AUTH_OIDC_CLIENT_SECRET
vercel env add DROPSHELF_AUTH_SESSION_SECRETS
vercel env add DROPSHELF_AUTH_ADMINS_EMAILS
vercel deploy --prod
```

`vercel.json` sets `"framework": "container"` so Vercel builds the root `Dockerfile` on the Container Runtime even alongside `package.json`.

### 4. Verify the deployment

```bash
curl https://<your-base-domain>/healthz
curl https://<your-base-domain>/readyz
```

Open `https://<your-base-domain>` to sign in via OIDC, or connect an MCP client to `https://<your-base-domain>/mcp`.

## Environment variables

See [`.env.example`](./.env.example). Dropshelf supports `DROPSHELF_*` environment overrides for every key in its [configuration reference](https://dropshelf.ai/docs/reference).

| Variable | Required | Default | Meaning |
| --- | --- | --- | --- |
| `DROPSHELF_SERVER_BASE_DOMAIN` | Yes | — | Bare hostname for the dashboard and API (for example `drop.example.com`). Drops are served at `<slug>.<base-domain>`. |
| `DROPSHELF_SERVER_PUBLIC_BASE_URL` | No | `https://<base-domain>` | Public origin used for OIDC callbacks and CSRF checks. |
| `DROPSHELF_DATABASE_URL` | Yes | — | Postgres 14+ connection URL (`postgres://...`). |
| `DROPSHELF_STORAGE_DRIVER` | No | `s3` | Object store driver (`s3`, `gcs`, or `azure`). Do not use `fs` on Vercel's ephemeral container filesystem. |
| `DROPSHELF_STORAGE_S3_BUCKET` | When `s3` | — | S3 bucket storing deployed files and manifests. |
| `DROPSHELF_STORAGE_S3_REGION` | When `s3` | `eu-north-1` | Bucket region (set to your bucket's region, e.g. `us-east-1`). |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | When `s3` | — | Credentials with read/write and `s3:ListBucket` (`HeadBucket`) access to the bucket. |
| `DROPSHELF_STORAGE_S3_ENDPOINT`, `DROPSHELF_STORAGE_S3_FORCE_PATH_STYLE` | No | — | Optional endpoint and path-style toggle for S3-compatible providers (Cloudflare R2, Tigris, MinIO). |
| `DROPSHELF_AUTH_PROVIDER` | No | `oidc` | Identity provider mode (`oidc` for production; `none` disables auth for local testing only). |
| `DROPSHELF_AUTH_OIDC_ISSUER`, `DROPSHELF_AUTH_OIDC_CLIENT_ID`, `DROPSHELF_AUTH_OIDC_CLIENT_SECRET` | When `oidc` | — | OIDC provider discovery URL and client credentials. |
| `DROPSHELF_AUTH_SESSION_SECRETS` | When `oidc` | — | Comma-separated session encryption keys, each at least 32 bytes (e.g. `openssl rand -hex 32`). |
| `DROPSHELF_AUTH_ADMINS_EMAILS` | When `oidc` | — | Comma-separated email addresses granted admin access. |
| `DROPSHELF_PLATFORM_DB_ENABLED` | No | `false` | Enables per-drop Postgres-backed live collections (`/_dropshelf/db/{collection}`). |
| `PORT` | No | `80` | HTTP port bound on `0.0.0.0` via `DROPSHELF_SERVER_LISTEN`. `80` matches Vercel Container Runtime's default. |

## Test locally

Requires Docker and Python 3. The smoke test runs the built image against an ephemeral `postgres:17-alpine` container and a stdlib-only Python mock S3 and OIDC discovery server—no real cloud accounts or API keys are used.

```bash
docker build -t dropshelf-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output:

```text
PASS  healthz (OIDC mode) (200)
PASS  readyz (Postgres + S3 + OIDC) (200)
PASS  rejects unauthenticated API (401)
PASS  rejects unauthenticated MCP (401)
PASS  OIDC login redirects to IdP (303)
PASS  embedded web dashboard (200)
PASS  rejects unknown Host header (404)
PASS  default PORT=80 as non-root (200)
PASS  instance metadata API (200)
PASS  instance reports baseDomain
PASS  deploy drop archive (ZIP -> S3) (202)
PASS  wait for deploy to go live (200)
PASS  deploy status is live
PASS  serve live drop via subdomain Host (200)
PASS  live drop HTML body
PASS  serve version preview subdomain (200)
PASS  preview drop HTML body
PASS  objects uploaded to S3 mock
PASS  refuses start without DROPSHELF_DATABASE_URL
PASS  clean SIGTERM shutdown (exit 0 in 182ms)
All checks passed.
```

## Caveats

- **Request body limit.** [Vercel Functions](https://vercel.com/docs/functions/runtimes/container/migrate) enforce a 4.5 MB request body limit. `entrypoint.sh` defaults `DROPSHELF_DEPLOY_MAX_ZIP_BYTES` to `4MB` so oversized zip archives fail cleanly at Dropshelf's validator rather than hitting an edge 413; keep deployed artifacts and uploads under 4 MB.
- **Scale-to-zero and background reaping.** Idle container instances scale down after 5 minutes in production (30 seconds in preview) and receive `SIGTERM` with a 30-second grace period (`entrypoint.sh` sets `DROPSHELF_SERVER_TIMEOUTS_DEFAULT=20s` and `DROPSHELF_SERVER_TIMEOUTS_SHUTDOWN=25s`). Dropshelf's in-process retention reaper only runs while an instance is active, and `/tmp` object caches reset on cold start—always use S3, GCS, or Azure Blob storage, never `fs`.
- **Wildcard TLS requires a custom domain.** Per-drop subdomains (`<slug>.<base-domain>`) and version previews (`v<n>--<slug>.<base-domain>`) require attaching a custom domain and wildcard domain (`*.<base-domain>`) to the Vercel project.

## Learn more

- [Container Runtime on Vercel](https://vercel.com/docs/functions/runtimes/container)
- [Deploy a container from a plain Dockerfile](https://vercel.com/changelog/deploy-a-container-from-a-plain-dockerfile)
- [Multi-Tenant Wildcard Domains on Vercel](https://vercel.com/docs/platforms/multi-tenant-platforms/quickstart)
- [Dropshelf Self-Hosting Documentation](https://dropshelf.ai/docs/self-host)
