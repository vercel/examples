import 'server-only'
import { openMcp } from './mcp'
import { cookies } from 'next/headers'
import { NextResponse } from 'next/server'
import {
  appUrl,
  fetchTokens,
  InvalidCredentials,
  resourceUrl,
} from './oauth.ts'
import { sessionLifetime, store } from './store.ts'

function settings() {
  const secure = appUrl().protocol === 'https:'
  return {
    name: secure ? '__Host-mcp-session' : 'mcp-session',
    options: { httpOnly: true, secure, sameSite: 'lax' as const, path: '/' },
  }
}

export async function sessionId() {
  const value = (await cookies()).get(settings().name)?.value
  return value && /^[A-Za-z0-9_-]{43}$/.test(value) ? value : undefined
}

export function setSession(
  response: NextResponse,
  id: string,
  lifetime = sessionLifetime
) {
  const { name, options } = settings()
  response.cookies.set(name, id, {
    ...options,
    maxAge: Math.floor(lifetime / 1000),
  })
  return response
}

export function sameOrigin(request: Request) {
  return request.headers.get('origin') === appUrl().origin
}

export function redirectHome(status?: string) {
  const url = appUrl()
  if (status) url.searchParams.set('connection', status)
  return NextResponse.redirect(url, {
    status: 303,
    headers: { 'Cache-Control': 'no-store', 'Referrer-Policy': 'no-referrer' },
  })
}

export function json(data: unknown, status = 200) {
  return Response.json(data, {
    status,
    headers: { 'Cache-Control': 'no-store' },
  })
}

export async function readJson(
  request: Request,
  maxBytes = 64 * 1024
): Promise<unknown> {
  if (
    !request.body ||
    !request.headers.get('content-type')?.startsWith('application/json')
  ) {
    throw new Error('Expected JSON')
  }
  const reader = request.body.getReader()
  const chunks: Uint8Array[] = []
  let bytes = 0
  try {
    while (true) {
      const { done, value } = await reader.read()
      if (done) break
      bytes += value.length
      if (bytes > maxBytes) {
        await reader.cancel()
        throw new Error('Request too large')
      }
      chunks.push(value)
    }
  } finally {
    reader.releaseLock()
  }
  return JSON.parse(Buffer.concat(chunks).toString('utf8'))
}

export function invalidate(id: string, access: string) {
  store().update(id, (session) => {
    if (session.credentials?.access === access && !session.refreshingUntil) {
      // Keep the recovery state and any existing tasks in this account's session.
      session.credentials.expiresAt = 0
    }
  })
}

export async function accessToken(id: string) {
  const database = store()
  const now = Date.now()
  const claim = database.update(id, (session) => {
    const credentials = session.credentials
    if (
      !credentials ||
      new URL(credentials.resource).href !== resourceUrl().href
    )
      return
    if (
      credentials.expiresAt === undefined ||
      credentials.expiresAt > now + 15_000
    ) {
      return { credentials, refresh: false }
    }
    if (!credentials.refresh) {
      session.credentials = undefined
      return
    }
    if ((session.refreshingUntil ?? 0) > now)
      throw new Error('Refresh in progress')
    session.refreshingUntil = now + 15_000
    return { credentials, refresh: true }
  })
  if (!claim) throw new InvalidCredentials('Connect your MCP account')
  if (!claim.refresh) return claim.credentials.access

  let access: string | undefined
  try {
    const next = await fetchTokens(
      claim.credentials,
      new URLSearchParams({
        grant_type: 'refresh_token',
        refresh_token: claim.credentials.refresh!,
      })
    )
    access = database.update(id, (session) => {
      session.credentials = next
      return next.access
    })
  } catch (error) {
    if (error instanceof InvalidCredentials) {
      database.update(id, (session) => {
        session.credentials = undefined
      })
    }
    throw error
  } finally {
    database.update(id, (session) => {
      session.refreshingUntil = undefined
    })
  }
  if (!access) throw new InvalidCredentials('Connect your MCP account')
  return access
}

export async function connect(id: string) {
  const access = await accessToken(id)
  return openMcp(resourceUrl(), access, () => invalidate(id, access))
}
