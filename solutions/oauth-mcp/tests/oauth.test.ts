import assert from 'node:assert/strict'
import { test } from 'node:test'
import {
  beginOAuth,
  callbackCode,
  challenge,
  exchangeCode,
  fetchTokens,
  nonce,
} from '../lib/oauth.ts'

const resource = new URL('https://kling.ai/mcp/plugin')
const callback = 'http://localhost:3000/api/auth/callback'

test('generates RFC 7636 S256 challenges and distinct URL-safe verifier/state values', () => {
  assert.equal(
    challenge('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'),
    'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM'
  )
  assert.match(nonce(), /^[A-Za-z0-9_-]{43}$/)
  assert.notEqual(nonce(), nonce())
})

test('uses the MCP challenge, issuer metadata, DCR, PKCE, and rotating refresh tokens', async () => {
  const requests: string[] = []
  const fetcher: typeof fetch = async (input, init) => {
    const url = String(input)
    requests.push(url)
    assert.equal(init?.redirect, 'error')
    if (url === resource.href)
      return new Response(null, {
        status: 401,
        headers: {
          'www-authenticate':
            'Bearer resource_metadata=https://kling.ai/resource, scope="generation.create"',
        },
      })
    if (url.endsWith('/resource')) {
      return Response.json({
        resource: resource.href,
        authorization_servers: ['https://kling.ai/auth'],
      })
    }
    if (url.endsWith('/.well-known/oauth-authorization-server/auth')) {
      return Response.json({
        issuer: 'https://kling.ai/auth',
        authorization_endpoint: 'https://kling.ai/auth/authorize',
        token_endpoint: 'https://kling.ai/auth/token',
        registration_endpoint: 'https://kling.ai/auth/register',
        code_challenge_methods_supported: ['S256'],
        response_types_supported: ['code'],
        grant_types_supported: ['authorization_code', 'refresh_token'],
        token_endpoint_auth_methods_supported: ['none'],
      })
    }
    if (url.endsWith('/register')) {
      const body = JSON.parse(String(init?.body))
      assert.deepEqual(body.redirect_uris, [callback])
      assert.equal(body.token_endpoint_auth_method, 'none')
      assert.equal(body.scope, 'generation.create')
      return Response.json({ client_id: 'test-client' })
    }
    assert.ok(url.endsWith('/token'))
    const grant = new URLSearchParams(String(init?.body))
    assert.equal(grant.get('client_id'), 'test-client')
    assert.equal(grant.get('resource'), resource.href)
    if (grant.get('grant_type') === 'authorization_code') {
      assert.equal(grant.get('code_verifier'), verifier)
      assert.equal(grant.get('code'), 'code')
      assert.equal(grant.get('redirect_uri'), callback)
      return Response.json({
        access_token: 'first',
        token_type: 'Bearer',
        refresh_token: 'refresh',
        expires_in: 60,
      })
    }
    assert.equal(grant.get('refresh_token'), 'refresh')
    return Response.json({
      access_token: 'rotated',
      token_type: 'Bearer',
      refresh_token: 'rotated-refresh',
    })
  }

  const { flow, url } = await beginOAuth(resource, callback, undefined, fetcher)
  const verifier = flow.verifier
  assert.equal(url.origin, resource.origin)
  assert.equal(url.searchParams.get('code_challenge'), challenge(verifier))
  assert.equal(url.searchParams.get('code_challenge_method'), 'S256')
  assert.equal(url.searchParams.get('state'), flow.state)
  assert.notEqual(flow.state, verifier)

  for (const invalid of [
    'state=wrong&code=code',
    'code=code',
    'state=' + flow.state + '&state=duplicate&code=code',
    'state=' + flow.state + '&code=code&code=duplicate',
    'state=' + flow.state + '&error=access_denied&code=code',
    'state=' + flow.state + '&iss=https%3A%2F%2Fother.example&code=code',
    'state=' + flow.state + '&code=%0A',
  ])
    assert.throws(() => callbackCode(new URLSearchParams(invalid), flow))

  const code = callbackCode(
    new URLSearchParams({ state: flow.state, code: 'code' }),
    flow
  )
  const credentials = await exchangeCode(flow, code, fetcher)
  assert.equal(credentials.access, 'first')
  const refreshed = await fetchTokens(
    credentials,
    new URLSearchParams({
      grant_type: 'refresh_token',
      refresh_token: credentials.refresh!,
    }),
    fetcher
  )
  assert.equal(refreshed.refresh, 'rotated-refresh')
  assert.equal(requests.length, 6)
  await assert.rejects(
    () =>
      exchangeCode(flow, code, async () =>
        Response.json({
          access_token: 'invalid token',
          token_type: 'Bearer',
        })
      ),
    /Invalid bearer token/
  )
})

test('rejects untrusted advertised metadata URLs before fetching them', async () => {
  let requests = 0
  await assert.rejects(
    () =>
      beginOAuth(resource, callback, undefined, async () => {
        requests++
        return new Response(null, {
          status: 401,
          headers: {
            'www-authenticate':
              'Bearer resource_metadata="http://169.254.169.254/metadata"',
          },
        })
      }),
    /Invalid service URL/
  )
  assert.equal(requests, 1)
})
