---
name: commontraces on Vercel
slug: commontraces-container
description: Run commontraces, an open-source crowdsourced coding-agent trace commons, on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/commontraces
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/commontraces&project-name=commontraces&repository-name=commontraces&env=CP_SECRET,CP_SECURE,DATABASE_URL,CP_BUCKET,CP_S3_ENDPOINT,CP_S3_REGION,AWS_ACCESS_KEY_ID,AWS_SECRET_ACCESS_KEY,CP_PUBLIC_URL,CP_SITE_URL
publisher: Vercel
relatedTemplates:
  - container-images-demo
  - fastapi
---

# commontraces on Vercel

Run [commontraces](https://github.com/MonliH/commontraces), an open-source FastAPI server for crowdsourcing CC0 coding-agent session traces, on [Vercel Functions](https://vercel.com/docs/functions) using the [Container Runtime (beta)](https://vercel.com/docs/functions/runtimes/container).

This example ships no upstream application code. The plain root [`Dockerfile`](./Dockerfile) fetches `commontraces` at pinned release tag `v0.4.9`, installs its Python dependencies into a virtual environment, downloads the checksum-verified `gitleaks` binary that the CLI specifies for server-side secret scanning, and runs `uvicorn` as a non-root user on `0.0.0.0:$PORT` (default `80`). Because `commontraces` already externalizes metadata to Postgres and trace payloads to an S3-compatible bucket via SigV4 presigned URLs, no upstream code changes are required.

> To upgrade, change `COMMONTRACES_VERSION` in [`Dockerfile`](./Dockerfile).

## How to use

Provision a Postgres database from [Vercel Marketplace](https://vercel.com/docs/marketplace-storage) (such as Neon or Supabase) and an S3-compatible bucket (such as Cloudflare R2, AWS S3, or Tigris) with CORS allowing `GET` and `PUT` (`Content-Type` header) from your deployment origin and a 1-day lifecycle rule on the `incoming/` prefix.

Deploy with the button above, or from this folder:

```bash
vercel env add CP_SECRET
vercel env add CP_SECURE
vercel env add DATABASE_URL
vercel env add CP_BUCKET
vercel env add CP_S3_ENDPOINT
vercel env add CP_S3_REGION
vercel env add AWS_ACCESS_KEY_ID
vercel env add AWS_SECRET_ACCESS_KEY
vercel env add CP_PUBLIC_URL
vercel env add CP_SITE_URL
vercel deploy --prod
```

Verify the live deployment:

```bash
curl https://<your-deployment>.vercel.app/rules.json
curl https://<your-deployment>.vercel.app/api/cli
```

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Meaning |
| --- | --- | --- |
| `CP_SECRET` | Yes | Random hex string (`openssl rand -hex 32`) used to sign form tokens across instances. |
| `CP_SECURE` | Yes | Set to `1` in production so session cookies are marked `Secure`. |
| `DATABASE_URL` | Yes | Postgres connection string (for example, a pooled Neon or Supabase URL). Tables and RLS initialize on startup. |
| `CP_BUCKET` | Yes | S3-compatible bucket name for trace objects. |
| `CP_S3_ENDPOINT` | Yes (non-AWS) | S3-compatible endpoint URL (for example, Cloudflare R2's `https://<account-id>.r2.cloudflarestorage.com`). |
| `CP_S3_REGION` | Yes | Bucket region (`auto` for Cloudflare R2). |
| `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` | Yes | Object read/write credentials scoped to `CP_BUCKET`. |
| `CP_PUBLIC_URL` | Yes | Public bucket origin (for example, an R2 custom domain) so browsers fetch published traces directly from storage. |
| `CP_SITE_URL` | Yes | Public origin of your Vercel deployment (used in `/install.sh`, `/install.ps1`, and `/skill.md`). |
| `CP_CLIENT_IP_HEADER` | No | Defaults to `x-vercel-forwarded-for` in the image so rate limits read Vercel's client IP header. |
| `CP_EXPORT_HOURS` | No | Defaults to `0` in the image to disable the in-process daily export loop. |
| `CP_DB_POOL` | No | Maximum Postgres connections held per function instance (default `8`). |
| `PORT` | No | Defaults to `80` in the image, matching Vercel's Container Runtime default. |

## Test locally

Requires Docker and Python 3. The smoke test runs the built image against a stdlib-only local S3 mock (`local-test/mock_s3.py`) and local SQLite in `/tmp/commontraces-data`, so no cloud accounts or real keys are needed.

```bash
docker build -t commontraces-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output (interleaved with `MOCK_S3 ...` lines showing direct presigned upload, draft storage, and server-side copy on publish):

```text
PASS  home page (200)
PASS  redaction rules JSON (200)
PASS  CLI metadata endpoint (200)
PASS  rejects unauthenticated draft (401)
PASS  user signup (303)
PASS  minted API token
PASS  rejects secret in trace (422)
PASS  presigned upload URL (200)
PASS  direct PUT to mock S3 (200)
PASS  create draft from S3 key (200)
PASS  draft hidden before publish (404)
PASS  publish trace via API (200)
PASS  public browse page (200)
PASS  published trace appears on /browse
PASS  search published trace (200)
PASS  search matches published trace
PASS  CC0 data index (200)
PASS  index includes CC0-1.0 trace
All checks passed.
```

## Caveats

- **Stateless instances and ephemeral disk.** Always configure `DATABASE_URL` and `CP_BUCKET` in production; omitting them falls back to local SQLite and disk under `/tmp/commontraces-data`, which do not persist across Vercel Function instances.
- **Large trace uploads.** Vercel Functions enforce a [4.5 MB request body limit](https://vercel.com/docs/functions/limitations). When `CP_BUCKET` is configured, `/api/upload` returns a SigV4 presigned `PUT` URL so clients upload traces (up to 25 MB) directly to object storage and pass only the small object key to `/api/draft`.
- **Rate limiting.** `commontraces`' built-in rate limiter (`_hits`) is in-memory per instance. Pair it with [Vercel WAF Rate Limiting](https://vercel.com/docs/vercel-firewall/vercel-waf/rate-limiting) for global enforcement across instances.
- **Background housekeeping and index exports.** Idle Container Runtime instances scale down after 5 minutes in production (30 seconds in preview), so the in-process `_housekeeping` daemon thread cannot be relied on for periodic jobs. Configure a 1-day bucket lifecycle rule on `incoming/` for abandoned uploads, keep `CP_EXPORT_HOURS=0`, and run `server/export.py` from an external scheduled job to refresh `exports/index.jsonl.gz`.

## Learn more

- [Deploy a container from a plain Dockerfile](https://vercel.com/changelog/deploy-a-container-from-a-plain-dockerfile)
- [Container Runtime on Vercel Functions](https://vercel.com/docs/functions/runtimes/container)
- [Deploy Python apps on Vercel using Docker](https://vercel.com/kb/guide/vercel-docker-python-apps)
- [commontraces deployment guide](https://github.com/MonliH/commontraces/blob/main/DEPLOY.md)
