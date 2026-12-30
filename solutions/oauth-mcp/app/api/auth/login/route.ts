import { NextResponse } from 'next/server'
import { appUrl, beginOAuth, nonce, resourceUrl } from '../../../../lib/oauth'
import {
  json,
  redirectHome,
  sameOrigin,
  sessionId,
  setSession,
} from '../../../../lib/session'
import { store } from '../../../../lib/store'

const lifetime = 10 * 60 * 1000

export async function POST(request: Request) {
  if (!sameOrigin(request)) return json({ error: 'Invalid origin' }, 403)
  try {
    const { url, flow } = await beginOAuth(
      resourceUrl(),
      new URL('/api/auth/callback', appUrl()).href,
      process.env.MCP_CLIENT_ID
    )
    const previous = await sessionId()
    const id = nonce()
    store().create(id, { flow, tasks: [], expires: Date.now() + lifetime })
    if (previous) store().delete(previous)
    return setSession(
      NextResponse.redirect(url, {
        status: 303,
        headers: {
          'Cache-Control': 'no-store',
          'Referrer-Policy': 'no-referrer',
        },
      }),
      id,
      lifetime
    )
  } catch {
    return redirectHome('unavailable')
  }
}
