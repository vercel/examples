# localGPT Gateway on Vercel: fetch the pinned upstream gateway.py, add an env-var bootstrap, ship a minimal Python image.

# Pin a commit because localGPT does not yet publish a standalone gateway package.
ARG LOCALGPT_COMMIT=14455295a952aed9a5290a84211e746477eab391

# 1. Fetch upstream source at the pinned commit.
FROM python:3.13-alpine AS source
ARG LOCALGPT_COMMIT
RUN apk add --no-cache git
WORKDIR /src
RUN git init -q . \
 && git remote add origin https://github.com/yazinsai/localgpt.git \
 && git fetch -q --depth 1 origin "$LOCALGPT_COMMIT" \
 && git checkout -q FETCH_HEAD

# 2. Runtime: Python 3.13 stdlib, CA certificates, upstream gateway.py, and the env-var bootstrap.
FROM python:3.13-alpine
RUN apk add --no-cache ca-certificates \
 && addgroup -S app \
 && adduser -S -D -H -u 10001 -G app app
WORKDIR /app
COPY --from=source /src/server/gateway/gateway.py /app/server/gateway/gateway.py
COPY entrypoint.py /app/entrypoint.py
USER 10001:10001
# Vercel Functions running containers expect an HTTP listener on $PORT (default 80).
ENV PORT=80 LOCALGPT_HOME=/tmp/localgpt-gateway PYTHONUNBUFFERED=1
ENTRYPOINT ["python3", "/app/entrypoint.py"]
