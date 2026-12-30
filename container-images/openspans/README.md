---
name: OpenSpans on Vercel
slug: openspans-container
description: Run OpenSpans, an open-source Rust router for AI agent OpenTelemetry traces, on Vercel Functions as a container image.
framework:
  - Other
type:
  - Starter
css:
  - None
githubUrl: https://github.com/vercel/examples/tree/main/container-images/openspans
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/container-images/openspans&project-name=openspans&repository-name=openspans&env=OPENSPANS_KEY,OPENSPANS_DESTINATIONS
publisher: Vercel
relatedTemplates:
  - container-images-demo
  - rust-axum
---

# OpenSpans on Vercel

Run [OpenSpans](https://github.com/openspans/openspans) (`v1.0.0`) on [Vercel Functions](https://vercel.com/docs/functions) using the [Container Runtime](https://vercel.com/docs/functions/runtimes/container) (beta). OpenSpans is a stateless Rust router for AI agent OpenTelemetry traces: send OTLP spans once and fan them out to 31+ observability backends (Langfuse, Braintrust, Datadog, LangSmith, S3, ClickHouse, Slack, and any OTLP/HTTP collector) with per-destination PII redaction, sampling, and reshaping.

This example ships no upstream OpenSpans code. The root [`Dockerfile`](./Dockerfile) fetches upstream tag `v1.0.0` (pinned commit `192214e0b05a0b7e72b32acd966887a7692784da`), compiles a static musl Rust binary, and copies it into `alpine:3.21` (~35.4 MB) alongside a small POSIX shell [`entrypoint.sh`](./entrypoint.sh) that generates `/tmp/openspans.yaml` from environment variables and `exec`s `openspans run` as PID 1.

> Update `OPENSPANS_TAG` and `OPENSPANS_COMMIT` in [`Dockerfile`](./Dockerfile) to track newer upstream releases.

## How to deploy

Deploy with the button above, or from this directory with the Vercel CLI:

```bash
vercel env add OPENSPANS_KEY
vercel env add OPENSPANS_DESTINATIONS
vercel deploy --prod
```

Generate a strong ingest key first (at least 16 characters):

```bash
openssl rand -hex 32
```

`vercel.json` sets `"framework": "container"` so Vercel builds the root `Dockerfile` directly on the Container Runtime (Fluid compute with Active CPU pricing).

Once deployed, point any OpenTelemetry exporter—including the [Vercel AI SDK](https://ai-sdk.dev/docs/ai-sdk-core/telemetry)—at your deployment URL:

```bash
export OTEL_EXPORTER_OTLP_ENDPOINT="https://<your-deployment>.vercel.app"
export OTEL_EXPORTER_OTLP_PROTOCOL="http/protobuf"
export OTEL_EXPORTER_OTLP_HEADERS="authorization=Bearer%20$OPENSPANS_KEY"
```

You can also verify the deployment with an empty OTLP/JSON probe or a gateway JSON log (`POST /ingest/litellm`, `/ingest/kong`, `/ingest/openrouter`, `/ingest/untrace`, `/ingest/generic`):

```bash
curl -i -H "Authorization: Bearer $OPENSPANS_KEY" \
  -H "content-type: application/json" \
  -d '{"resourceSpans":[]}' \
  https://<your-deployment>.vercel.app/v1/traces
```

To use destination presets (Langfuse, Braintrust, Datadog, S3, Slack), per-destination PII redaction, or session sampling, set `OPENSPANS_CONFIG_YAML` to a full OpenSpans YAML config with `server.otlp_http: "0.0.0.0:${env:PORT}"` and `shutdown.grace: "0s"`.

## Environment variables

See [`.env.example`](./.env.example).

| Variable | Required | Default | Description |
| --- | --- | --- | --- |
| `OPENSPANS_KEY` | Yes (quick-start) | — | Comma-separated bearer token(s) senders pass in `Authorization: Bearer <key>` (minimum 16 characters each). |
| `OPENSPANS_DESTINATIONS` | Yes (unless `OPENSPANS_CONFIG_YAML` is set) | — | Comma-separated `name=url` OTLP/HTTP endpoints (for example `langfuse=https://.../v1/traces,collector=https://.../v1/traces`). |
| `OPENSPANS_CONFIG_YAML` | No | unset | Full OpenSpans YAML configuration; overrides `OPENSPANS_DESTINATIONS` when set. Supports `${env:VAR}` interpolation for destination credentials and `PORT`. |
| `OPENSPANS_ACK_MODE` | No | `delivered` | Quick-start ack mode. `delivered` waits for every destination to return 2xx before replying 200 (recommended on Fluid compute); `received` queues asynchronously. |
| `OPENSPANS_ACK_TIMEOUT` | No | `10s` | Maximum time `delivered` mode waits before returning HTTP `503` with `Retry-After: 1`. |
| `OPENSPANS_ALLOW_PRIVATE` | No | `false` | Set to `true` to permit private/loopback destination URLs in quick-start mode (plain `http://` URLs enable this automatically). |
| `PORT` | No | `80` | HTTP listen port. Vercel Functions running containers expect traffic on port `80` by default. |

## Test locally

Requires Docker and Python 3. The smoke test builds the container image and runs it against a stdlib-only mock OTLP collector so no external accounts or real keys are needed.

```bash
docker build -t openspans-on-vercel .
bash ./local-test/smoke-test.sh
```

Expected output:

```text
PASS  unknown route returns 404 (404)
PASS  rejects missing bearer key (401)
PASS  rejects invalid bearer key (401)
PASS  empty OTLP trace probe (200)
COLLECTOR POST /archive/v1/traces type=application/x-protobuf bytes=213
COLLECTOR POST /primary/v1/traces type=application/x-protobuf bytes=213
PASS  OTLP trace fan-out to 2 destinations (200)
COLLECTOR POST /primary/v1/traces type=application/x-protobuf bytes=576
COLLECTOR POST /archive/v1/traces type=application/x-protobuf bytes=576
PASS  LiteLLM JSON log ingest -> GenAI span (200)
PASS  OTLP logs delivery (200)
COLLECTOR POST /archive/v1/logs type=application/x-protobuf bytes=133
COLLECTOR POST /primary/v1/logs type=application/x-protobuf bytes=133
PASS  primary received traces (OTLP + LiteLLM)
PASS  archive received traces (OTLP + LiteLLM)
PASS  primary received OTLP logs
PASS  archive received OTLP logs
COLLECTOR POST /failing/v1/traces type=application/x-protobuf bytes=213
COLLECTOR POST /failing/v1/traces type=application/x-protobuf bytes=213
COLLECTOR POST /failing/v1/traces type=application/x-protobuf bytes=213
COLLECTOR POST /failing/v1/traces type=application/x-protobuf bytes=213
COLLECTOR POST /failing/v1/traces type=application/x-protobuf bytes=213
PASS  ack=delivered returns 503 on failing destination (503)
COLLECTOR POST /redacted/v1/traces type=application/json bytes=551
PASS  PII redaction via OPENSPANS_CONFIG_YAML (200)
PASS  redacted collector received span
PASS  email address redacted before delivery
PASS  API key redacted before delivery
All checks passed.
```

## Caveats

- **Synchronous delivery (`ack: delivered`).** Vercel Functions scale to zero when idle and can suspend instances between requests. Quick-start mode defaults to `ingest.ack.mode: delivered` with `required: true` so every trace export is delivered downstream before returning HTTP `200`, rather than lingering in an in-memory queue. Note that OTLP log delivery (`/v1/logs`) remains asynchronous upstream.
- **OTLP/HTTP only.** Vercel Container Runtime routes a single HTTP port (`$PORT`, default `80`). OTLP/gRPC (`4317`), the admin API (`8888`), and Prometheus metrics (`9464`) are bound to loopback inside the container and are not publicly reachable.
- **Stateless sampling and rate limits.** Per-key rate limits and stateful samplers (`reservoir`, `adaptive`) live in each instance's memory and are not shared across concurrently scaled Vercel Function instances; stateless deterministic sampling (`per_session` / hash-based) works identically across instances.
- **Vercel Function limits.** Container functions inherit [Vercel Functions limits](https://vercel.com/docs/functions/limitations), including the 4.5 MB request body limit (smaller than OpenSpans' default 16 MiB `limits.max_request_bytes`) and Function max duration (300s on Hobby; 300s default / 800s max on Pro and Enterprise).

## Learn more

- [Container Runtime on Vercel Functions](https://vercel.com/docs/functions/runtimes/container)
- [Deploy a container from a plain Dockerfile](https://vercel.com/changelog/deploy-a-container-from-a-plain-dockerfile)
- [Deploy Rust on Vercel with Docker](https://vercel.com/kb/guide/deploy-rust-on-vercel-with-docker)
- [OpenSpans documentation](https://github.com/openspans/openspans/tree/v1.0.0/docs)
