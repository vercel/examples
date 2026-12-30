#!/bin/sh
# Render a standalone gatewayd YAML configuration from environment variables, then exec gatewayd.
set -eu

PORT="${PORT:-80}"
ADMIN_PORT="${ADMIN_PORT:-9090}"
DRAIN_GRACE="${DRAIN_GRACE:-25}"
CLIENT_KEY="${KINFERENCE_CLIENT_KEY:-}"
OPENAI_KEY="${OPENAI_API_KEY:-}"
ANTHROPIC_KEY="${ANTHROPIC_API_KEY:-}"

if [ -z "$CLIENT_KEY" ]; then
  echo "error: KINFERENCE_CLIENT_KEY must be set" >&2
  exit 1
fi

if [ -z "$OPENAI_KEY" ] && [ -z "$ANTHROPIC_KEY" ]; then
  echo "error: set at least one of OPENAI_API_KEY or ANTHROPIC_API_KEY" >&2
  exit 1
fi

# Safely single-quote a scalar for YAML (rejects newlines and doubles single quotes).
yaml_quote() {
  case "$1" in
    *"
"*)
      echo "error: environment variable value must not contain newlines" >&2
      exit 1
      ;;
  esac
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/''/g")"
}

OPENAI_HOST="${OPENAI_UPSTREAM_HOST:-api.openai.com}"
OPENAI_PORT="${OPENAI_UPSTREAM_PORT:-443}"
OPENAI_TLS="${OPENAI_UPSTREAM_TLS:-true}"
OPENAI_PREFIX="${OPENAI_UPSTREAM_PATH_PREFIX:-}"

ANTHROPIC_HOST="${ANTHROPIC_UPSTREAM_HOST:-api.anthropic.com}"
ANTHROPIC_PORT="${ANTHROPIC_UPSTREAM_PORT:-443}"
ANTHROPIC_TLS="${ANTHROPIC_UPSTREAM_TLS:-true}"
ANTHROPIC_PREFIX="${ANTHROPIC_UPSTREAM_PATH_PREFIX:-}"

CONFIG_FILE="/tmp/gateway.yaml"
umask 077

{
  cat <<EOF
gatewayConfig:
  name: kinference-vercel
  binds:
    - name: http
      address: 0.0.0.0
      port: ${PORT}
      bindProtocol: HTTP
      listeners:
        - name: main
          listenerProtocol: HTTP
          routes:
            - name: healthz
              matches:
                - method: GET
                  path:
                    type: Exact
                    value: /healthz/ready
              backendRefs:
                - name: admin
            - name: metrics
              matches:
                - method: GET
                  path:
                    type: Exact
                    value: /metrics
                  headers:
                    - name: authorization
                      value:
                        type: Exact
                        value: $(yaml_quote "Bearer ${CLIENT_KEY}")
              filters:
                - type: ExtensionRef
                  name: strip-client-auth
              backendRefs:
                - name: admin
EOF

  if [ -n "$OPENAI_KEY" ]; then
    cat <<EOF
            - name: openai-models
              matches:
                - method: GET
                  path:
                    type: Exact
                    value: /v1/models
                  headers:
                    - name: authorization
                      value:
                        type: Exact
                        value: $(yaml_quote "Bearer ${CLIENT_KEY}")
              filters:
                - type: ExtensionRef
                  name: strip-client-auth
              backendRefs:
                - name: openai
            - name: openai-chat
              matches:
                - method: POST
                  path:
                    type: Exact
                    value: /v1/chat/completions
                  headers:
                    - name: authorization
                      value:
                        type: Exact
                        value: $(yaml_quote "Bearer ${CLIENT_KEY}")
              filters:
                - type: ExtensionRef
                  name: strip-client-auth
              backendRefs:
                - name: openai
            - name: openai-responses
              matches:
                - method: POST
                  path:
                    type: Exact
                    value: /v1/responses
                  headers:
                    - name: authorization
                      value:
                        type: Exact
                        value: $(yaml_quote "Bearer ${CLIENT_KEY}")
              filters:
                - type: ExtensionRef
                  name: strip-client-auth
              backendRefs:
                - name: openai
EOF
  fi

  if [ -n "$ANTHROPIC_KEY" ]; then
    cat <<EOF
            - name: anthropic-messages
              matches:
                - method: POST
                  path:
                    type: PathPrefix
                    value: /v1/messages
                  headers:
                    - name: x-api-key
                      value:
                        type: Exact
                        value: $(yaml_quote "${CLIENT_KEY}")
              filters:
                - type: ExtensionRef
                  name: strip-client-auth
              backendRefs:
                - name: anthropic
EOF
  fi

  cat <<EOF
  backends:
    - type: Static
      name: admin
      endpoints:
        - name: local-admin
          address: 127.0.0.1
          port: ${ADMIN_PORT}
EOF

  if [ -n "$OPENAI_KEY" ]; then
    cat <<EOF
    - type: Dialable
      name: openai
      host: $(yaml_quote "${OPENAI_HOST}")
      port: ${OPENAI_PORT}
EOF
    if [ -n "$OPENAI_PREFIX" ]; then
      printf "      pathPrefix: %s\n" "$(yaml_quote "${OPENAI_PREFIX}")"
    fi
    if [ "$OPENAI_TLS" = "true" ]; then
      cat <<EOF
      tls:
        ca:
          type: System
EOF
    fi
    cat <<EOF
      auth:
        type: ApiKey
        secretRef:
          name: openai-creds
          key: apiKey
        header: authorization
        prefix: "Bearer "
EOF
  fi

  if [ -n "$ANTHROPIC_KEY" ]; then
    cat <<EOF
    - type: Dialable
      name: anthropic
      host: $(yaml_quote "${ANTHROPIC_HOST}")
      port: ${ANTHROPIC_PORT}
EOF
    if [ -n "$ANTHROPIC_PREFIX" ]; then
      printf "      pathPrefix: %s\n" "$(yaml_quote "${ANTHROPIC_PREFIX}")"
    fi
    if [ "$ANTHROPIC_TLS" = "true" ]; then
      cat <<EOF
      tls:
        ca:
          type: System
EOF
    fi
    cat <<EOF
      auth:
        type: ApiKey
        secretRef:
          name: anthropic-creds
          key: apiKey
        header: x-api-key
        prefix: ""
EOF
  fi

  cat <<EOF
  secrets:
EOF

  if [ -n "$OPENAI_KEY" ]; then
    cat <<EOF
    - type: Opaque
      name: openai-creds
      data:
        apiKey: $(yaml_quote "${OPENAI_KEY}")
EOF
  fi

  if [ -n "$ANTHROPIC_KEY" ]; then
    cat <<EOF
    - type: Opaque
      name: anthropic-creds
      data:
        apiKey: $(yaml_quote "${ANTHROPIC_KEY}")
EOF
  fi

  cat <<EOF
  extensions:
    - name: strip-client-auth
      class: request_header_modifier
      config:
        remove:
          - authorization
          - x-api-key
EOF
} > "$CONFIG_FILE"

exec /usr/local/bin/gatewayd \
  --config "$CONFIG_FILE" \
  --admin-addr "127.0.0.1:${ADMIN_PORT}" \
  --drain-grace "${DRAIN_GRACE}" \
  --log-format json
