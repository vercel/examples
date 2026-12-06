import 'server-only'
import { createHash, randomBytes, timingSafeEqual } from 'node:crypto'

export type OAuthClient = {
  id: string
  secret?: string
  method: 'none' | 'client_secret_basic' | 'client_secret_post'
}
export type Flow = {
  state: string
  verifier: string
  issuer: string
  resource: string
  tokenEndpoint: string
  redirectUri: string
  client: OAuthClient
}
export type Credentials = Omit<Flow, 'state' | 'verifier'> & {
  access: string
  refresh?: string
  expiresAt?: number
}

export function nonce() {
  return randomBytes(32).toString('base64url')
}

export function challenge(verifier: string) {
  return createHash('sha256').update(verifier).digest('base64url')
}

export function callbackCode(params: URLSearchParams, flow: Flow) {
  const states = params.getAll('state')
  const state = Buffer.from(states[0] ?? '')
  const expected = Buffer.from(flow.state)
  if (
    states.length !== 1 ||
    state.length !== expected.length ||
    !timingSafeEqual(state, expected)
  ) {
    throw new Error('Invalid OAuth state')
  }
  const codes = params.getAll('code')
  const issuers = params.getAll('iss')
  if (
    params.has('error') ||
    issuers.length > 1 ||
    (issuers.length === 1 && issuers[0] !== flow.issuer) ||
    codes.length !== 1 ||
    !/^[\x21-\x7e]{1,4096}$/.test(codes[0])
  ) {
    throw new Error('Invalid OAuth response')
  }
  return codes[0]
}

function object(value: unknown): Record<string, unknown> {
  if (!value || typeof value !== 'object' || Array.isArray(value)) {
    throw new Error('Invalid OAuth metadata')
  }
  return value as Record<string, unknown>
}

function string(value: unknown) {
  if (typeof value !== 'string' || !value || value.length > 16_384) {
    throw new Error('Invalid OAuth field')
  }
  return value
}

function strings(value: unknown): string[] {
  if (
    !Array.isArray(value) ||
    !value.every((item) => typeof item === 'string')
  ) {
    throw new Error('Invalid OAuth list')
  }
  return value
}

export function secureUrl(value: unknown) {
  const url = new URL(string(value))
  const loopback = ['localhost', '127.0.0.1', '[::1]'].includes(url.hostname)
  if (
    (url.protocol !== 'https:' && !(url.protocol === 'http:' && loopback)) ||
    url.username ||
    url.password ||
    url.hash
  ) {
    throw new Error('Invalid service URL')
  }
  return url
}

export function resourceUrl() {
  return secureUrl(process.env.MCP_SERVER_URL ?? 'https://kling.ai/mcp/plugin')
}

export function appUrl() {
  const url = secureUrl(process.env.APP_BASE_URL ?? 'http://localhost:3000')
  if (url.pathname !== '/' || url.search) throw new Error('Use an app origin')
  return url
}

function trusted(value: unknown, resource: URL) {
  const url = secureUrl(value)
  const origins = (process.env.MCP_OAUTH_ORIGINS ?? '')
    .split(',')
    .map((origin) => origin.trim())
  if (url.origin !== resource.origin && !origins.includes(url.origin)) {
    throw new Error('OAuth metadata points to an unconfigured origin')
  }
  return url
}

function request(fetcher: typeof fetch, url: URL, init?: RequestInit) {
  return fetcher(url, {
    ...init,
    redirect: 'error',
    cache: 'no-store',
    signal: AbortSignal.timeout(10_000),
  })
}

async function metadata(response: Response) {
  if (!response.ok) throw new Error('OAuth metadata request failed')
  return object(await response.json())
}

export async function beginOAuth(
  resource: URL,
  redirectUri: string,
  clientId?: string,
  fetcher = fetch
) {
  const probe = await request(fetcher, resource, {
    method: 'POST',
    headers: {
      Accept: 'application/json, text/event-stream',
      'Content-Type': 'application/json',
    },
    body: JSON.stringify({
      jsonrpc: '2.0',
      id: 1,
      method: 'initialize',
      params: {
        protocolVersion: '2025-11-25',
        capabilities: {},
        clientInfo: { name: 'Next.js OAuth MCP example', version: '1.0.0' },
      },
    }),
  })
  const header = probe.headers.get('www-authenticate') ?? ''
  if (!/^Bearer(?:\s|$)/i.test(header))
    throw new Error('Expected a Bearer challenge')
  const metadataMatch =
    /(?:^|[\s,])resource_metadata=(?:"([^"]+)"|([^\s,]+))/i.exec(header)
  const scopeMatch = /(?:^|[\s,])scope=(?:"([^"]+)"|([^\s,]+))/i.exec(header)
  const advertised = metadataMatch?.[1] ?? metadataMatch?.[2]
  const scope = scopeMatch?.[1] ?? scopeMatch?.[2]
  await probe.body?.cancel()
  if (probe.status !== 401) throw new Error('Expected an OAuth challenge')

  const resourcePath = resource.pathname.replace(/\/$/, '')
  const discovered = await metadata(
    await request(
      fetcher,
      advertised
        ? trusted(advertised, resource)
        : new URL(
            '/.well-known/oauth-protected-resource' + resourcePath,
            resource
          )
    )
  )
  if (secureUrl(discovered.resource).href !== resource.href) {
    throw new Error('OAuth resource does not match the MCP URL')
  }

  const issuer = strings(discovered.authorization_servers)[0]
  const server = trusted(issuer, resource)
  if (server.search) throw new Error('Invalid OAuth issuer')
  const path = server.pathname.replace(/\/$/, '')
  let response = await request(
    fetcher,
    new URL('/.well-known/oauth-authorization-server' + path, server)
  )
  if (response.status === 404) {
    await response.body?.cancel()
    response = await request(
      fetcher,
      new URL(path + '/.well-known/openid-configuration', server)
    )
  }
  const authorization = await metadata(response)
  if (
    authorization.issuer !== issuer ||
    !strings(authorization.code_challenge_methods_supported).includes('S256') ||
    !strings(authorization.response_types_supported).includes('code')
  ) {
    throw new Error(
      'OAuth server does not advertise S256 authorization code support'
    )
  }
  const url = trusted(authorization.authorization_endpoint, resource)
  const tokenEndpoint = trusted(authorization.token_endpoint, resource).href
  const selectedScope =
    scope ??
    (discovered.scopes_supported === undefined
      ? undefined
      : strings(discovered.scopes_supported).join(' '))
  let client: OAuthClient = { id: clientId ?? '', method: 'none' }
  if (!clientId) {
    const methods = strings(
      authorization.token_endpoint_auth_methods_supported ?? [
        'client_secret_basic',
      ]
    )
    const method = methods.includes('none')
      ? 'none'
      : methods.includes('client_secret_basic')
      ? 'client_secret_basic'
      : 'client_secret_post'
    if (!methods.includes(method))
      throw new Error('Unsupported client auth method')
    const registration = await metadata(
      await request(
        fetcher,
        trusted(authorization.registration_endpoint, resource),
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({
            client_name: 'Next.js OAuth MCP example',
            redirect_uris: [redirectUri],
            response_types: ['code'],
            grant_types: strings(
              authorization.grant_types_supported ?? ['authorization_code']
            ).includes('refresh_token')
              ? ['authorization_code', 'refresh_token']
              : ['authorization_code'],
            token_endpoint_auth_method: method,
            scope: selectedScope || undefined,
          }),
        }
      )
    )
    if ((registration.token_endpoint_auth_method ?? method) !== method) {
      throw new Error('Unexpected client auth method')
    }
    client = {
      id: string(registration.client_id),
      method,
      secret:
        method === 'none' ? undefined : string(registration.client_secret),
    }
  }
  const flow: Flow = {
    state: nonce(),
    verifier: nonce(),
    issuer,
    resource: string(discovered.resource),
    tokenEndpoint,
    redirectUri,
    client,
  }
  const params = new URLSearchParams({
    client_id: client.id,
    redirect_uri: redirectUri,
    response_type: 'code',
    code_challenge: challenge(flow.verifier),
    code_challenge_method: 'S256',
    state: flow.state,
    resource: flow.resource,
  })
  if (selectedScope) params.set('scope', selectedScope)
  params.forEach((value, key) => url.searchParams.set(key, value))
  return { url, flow }
}

export class InvalidCredentials extends Error {}

export async function fetchTokens(
  configuration: Flow | Credentials,
  grant: URLSearchParams,
  fetcher = fetch
): Promise<Credentials> {
  const { client, resource, tokenEndpoint, issuer, redirectUri } = configuration
  const headers = new Headers({
    'Content-Type': 'application/x-www-form-urlencoded',
    Accept: 'application/json',
  })
  grant.set('resource', resource)
  if (client.method === 'client_secret_basic') {
    const encode = (value: string) =>
      new URLSearchParams({ x: value }).toString().slice(2)
    headers.set(
      'Authorization',
      'Basic ' +
        Buffer.from(encode(client.id) + ':' + encode(client.secret!)).toString(
          'base64'
        )
    )
  } else {
    grant.set('client_id', client.id)
    if (client.secret) grant.set('client_secret', client.secret)
  }
  const response = await request(
    fetcher,
    trusted(tokenEndpoint, resourceUrl()),
    {
      method: 'POST',
      headers,
      body: grant,
    }
  )
  if (!response.ok) {
    const failure = await response.json().catch(() => null)
    if (
      ['invalid_grant', 'invalid_client', 'unauthorized_client'].includes(
        failure?.error
      )
    ) {
      throw new InvalidCredentials('Reconnect your MCP account')
    }
    throw new Error('OAuth token request failed')
  }
  const tokens = object(await response.json())
  const access = string(tokens.access_token)
  if (
    string(tokens.token_type).toLowerCase() !== 'bearer' ||
    !/^[A-Za-z0-9._~+/=-]+$/.test(access)
  ) {
    throw new Error('Invalid bearer token')
  }
  const expiry = tokens.expires_in
  if (
    expiry !== undefined &&
    (typeof expiry !== 'number' ||
      !Number.isSafeInteger(expiry) ||
      expiry < 0 ||
      expiry > 315360000)
  ) {
    throw new Error('Invalid token expiry')
  }
  return {
    issuer,
    client,
    resource,
    tokenEndpoint,
    redirectUri,
    access,
    refresh:
      tokens.refresh_token === undefined
        ? 'refresh' in configuration
          ? configuration.refresh
          : undefined
        : string(tokens.refresh_token),
    expiresAt: expiry === undefined ? undefined : Date.now() + expiry * 1000,
  }
}

export function exchangeCode(flow: Flow, code: string, fetcher = fetch) {
  return fetchTokens(
    flow,
    new URLSearchParams({
      grant_type: 'authorization_code',
      code,
      code_verifier: flow.verifier,
      redirect_uri: flow.redirectUri,
    }),
    fetcher
  )
}
