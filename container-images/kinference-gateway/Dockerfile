# Kinference gatewayd on Vercel: fetch pinned source, compile only the standalone gatewayd binary,
# and render its YAML config at startup from environment variables.

# Pin a commit on main because the latest alpha tag predates gatewayd's DialableBackend support.
ARG KINFERENCE_COMMIT=51f1182d80fd6bb972f66afee3f697581fa4fd0f

# 1. Fetch upstream source at the pinned commit.
FROM rust:1.100-slim-trixie AS build
ARG KINFERENCE_COMMIT
RUN apt-get update \
 && apt-get install -y --no-install-recommends git ca-certificates g++ \
 && rm -rf /var/lib/apt/lists/*
WORKDIR /src
RUN git init -q . \
 && git remote add origin https://github.com/Kinference-AI/kinference.git \
 && git fetch -q --depth 1 origin "$KINFERENCE_COMMIT" \
 && git checkout -q FETCH_HEAD

# 2. Compile only the standalone HTTP data-plane binary (no Kubernetes controller).
RUN cargo build --release --locked -p gatewayd \
 && strip target/release/gatewayd

# 3. Minimal runtime image: Debian Trixie slim + CA certs + non-root user + entrypoint.
FROM debian:trixie-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && groupadd --gid 10001 app \
 && useradd --uid 10001 --gid app --no-create-home --home-dir /home/app --shell /usr/sbin/nologin app \
 && install -d -o 10001 -g 10001 /home/app
COPY --from=build /src/target/release/gatewayd /usr/local/bin/gatewayd
COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh

USER 10001:10001
ENV HOME=/home/app PORT=80 RUST_LOG=info
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
