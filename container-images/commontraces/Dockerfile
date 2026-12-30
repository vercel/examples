# commontraces on Vercel: fetch the pinned release, install dependencies and gitleaks, ship a non-root image.

ARG COMMONTRACES_VERSION=v0.4.9

# 1. Fetch the pinned release and build the Python virtual environment + gitleaks binary.
FROM python:3.12-slim AS build
ARG COMMONTRACES_VERSION
WORKDIR /app

RUN python3 -c "import io, os, tarfile, urllib.request; \
    ver = os.environ['COMMONTRACES_VERSION']; \
    url = f'https://github.com/MonliH/commontraces/archive/refs/tags/{ver}.tar.gz'; \
    data = urllib.request.urlopen(url, timeout=60).read(); \
    tf = tarfile.open(fileobj=io.BytesIO(data), mode='r:gz'); \
    prefix = tf.getnames()[0].split('/')[0] + '/'; \
    members = [m for m in tf.getmembers() if m.name.startswith((prefix + 'cli/', prefix + 'server/'))]; \
    tf.extractall('/app', members=members, filter='data'); \
    src = os.path.join('/app', prefix.rstrip('/')); \
    os.rename(os.path.join(src, 'cli'), '/app/cli'); \
    os.rename(os.path.join(src, 'server'), '/app/server'); \
    os.rmdir(src)"

RUN python3 -m venv /opt/venv \
 && /opt/venv/bin/pip install --no-cache-dir -r /app/server/requirements.txt

# gitleaks scans every upload for secrets; the CLI pins the exact release and SHA-256 checksum.
RUN XDG_CACHE_HOME=/tmp/fetch COMMONTRACES_NO_UPDATE=1 /opt/venv/bin/python /app/cli/commontraces.py gitleaks install \
 && cp /tmp/fetch/commontraces/gitleaks/*/gitleaks /usr/local/bin/gitleaks \
 && rm -rf /tmp/fetch \
 && /usr/local/bin/gitleaks version

# 2. Runtime: Python 3.12 slim, virtual environment, gitleaks, and app files as a non-root user.
FROM python:3.12-slim
RUN groupadd --gid 10001 app \
 && useradd --uid 10001 --gid 10001 --home-dir /app --no-create-home --shell /usr/sbin/nologin app \
 && install -d -o 10001 -g 10001 /tmp/commontraces-data

COPY --from=build /opt/venv /opt/venv
COPY --from=build /usr/local/bin/gitleaks /usr/local/bin/gitleaks
COPY --from=build /app/cli /app/cli
COPY --from=build /app/server /app/server

WORKDIR /app/server
ENV PATH="/opt/venv/bin:$PATH" \
    COMMONTRACES_GITLEAKS=/usr/local/bin/gitleaks \
    CP_DATA_DIR=/tmp/commontraces-data \
    CP_CLIENT_IP_HEADER=x-vercel-forwarded-for \
    CP_EXPORT_HOURS=0 \
    PORT=80

USER 10001:10001
EXPOSE 80
# uvicorn binds 0.0.0.0:$PORT (80 is Vercel's default).
CMD ["sh", "-c", "exec uvicorn app:app --host 0.0.0.0 --port ${PORT:-80}"]
