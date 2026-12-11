# Mirabase Engine on Vercel: fetch the pinned upstream release, compile with pnpm, ship a slim Node.js runtime image.

ARG MIRABASE_VERSION=v0.11.3
ARG MIRABASE_COMMIT=c9e063db648ae2aec6d98e959ee1940179295e59

# 1. Fetch and compile the Mirabase engine at the pinned commit.
FROM node:24-bookworm-slim AS build
ARG MIRABASE_COMMIT
ENV COREPACK_ENABLE_DOWNLOAD_PROMPT=0
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates git \
 && rm -rf /var/lib/apt/lists/* \
 && corepack enable

WORKDIR /src
RUN git init -q . \
 && git remote add origin https://github.com/mirabase/mirabase.git \
 && git fetch -q --depth 1 origin "$MIRABASE_COMMIT" \
 && git checkout -q FETCH_HEAD \
 && test "$(git rev-parse HEAD)" = "$MIRABASE_COMMIT"

RUN pnpm install --frozen-lockfile --ignore-scripts \
 && node scripts/architecture/check-module-boundaries.mjs \
 && pnpm -C apps/mirabase-engine build \
 && node apps/mirabase-engine/dist/starter/source-digest-cli.js apps/mirabase-engine/src > /src/engine-source.sha256

# Keep only production .js files in dist (matches upstream Dockerfile guards).
RUN set -eu; \
    cd /src/apps/mirabase-engine/dist; \
    rm -rf testing; \
    rm -f cloud-api/test-fixture.js \
          cloud-api/mcp/vitest.config.js \
          cloud-api/resources/answer-test-support.js \
          cloud-api/resources/entry-delete-test-support.js \
          cloud-api/resources/source-route-test-support.js \
          authority/tier-review-test-support.js; \
    find . -type f ! -name '*.js' -delete

RUN pnpm --filter @mirabase/engine --prod --legacy --ignore-scripts deploy /prod \
 && rm -f /prod/node_modules/.modules.yaml \
 && for pkg in /prod/node_modules/@mirabase/*; do rm -f "$pkg/README.md"; done

# 2. Minimal Node.js runtime image (non-root).
FROM node:24-alpine AS runtime
ARG MIRABASE_COMMIT

ENV NODE_ENV=production \
    MIRABASE_HOST=0.0.0.0 \
    MIRABASE_DEVELOPER_API=on \
    MIRABASE_STORAGE_ROOT=/tmp/mirabase \
    MIRABASE_SOURCE_REVISION=${MIRABASE_COMMIT}

WORKDIR /app

RUN rm -rf /usr/local/lib/node_modules/npm /usr/local/lib/node_modules/corepack /opt/yarn-* \
 && rm -f /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack /usr/local/bin/yarn /usr/local/bin/yarnpkg \
 && install -d -o node -g node -m 0750 /tmp/mirabase

COPY --from=build --chown=node:node /src/apps/mirabase-engine/package.json ./package.json
COPY --from=build --chown=node:node /prod/node_modules ./node_modules
COPY --from=build --chown=node:node /src/apps/mirabase-engine/dist ./dist
COPY --from=build --chown=node:node /src/schema/tsp-output/developer/openapi.public.yaml ./contract/developer/openapi.public.yaml
COPY --from=build --chown=node:node /src/engine-source.sha256 ./engine-source.sha256
COPY --from=build --chown=node:node /src/LICENSE /src/NOTICE ./

# Map Vercel's PORT (default 80) to MIRABASE_PORT, ensure /tmp/mirabase exists on cold starts,
# and allow one-shot admin commands such as `node dist/migrate.js`.
RUN printf '%s\n' \
  '#!/bin/sh' \
  'set -eu' \
  'mkdir -p "${MIRABASE_STORAGE_ROOT:-/tmp/mirabase}"' \
  'if [ "$#" -gt 0 ]; then' \
  '  exec "$@"' \
  'fi' \
  'if [ -z "${MIRABASE_PORT:-}" ]; then' \
  '  export MIRABASE_PORT="${PORT:-80}"' \
  'fi' \
  'exec node dist/developer-server.js' \
  > /usr/local/bin/mirabase-entrypoint.sh \
 && chmod 0755 /usr/local/bin/mirabase-entrypoint.sh

USER node
EXPOSE 80
ENTRYPOINT ["/usr/local/bin/mirabase-entrypoint.sh"]
