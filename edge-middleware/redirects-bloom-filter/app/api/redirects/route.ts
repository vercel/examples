import type { NextRequest } from 'next/server'
import redirects from '@/redirects/redirects.json'
import type { RedirectEntries } from '@/redirects/types'

const store: RedirectEntries = redirects

export function GET(request: NextRequest) {
  const pathname = request.nextUrl.searchParams.get('pathname')
  if (!pathname) {
    return Response.json({ error: 'Missing pathname' }, { status: 400 })
  }

  // Object.hasOwn avoids matching inherited keys such as `/constructor`
  if (!Object.hasOwn(store, pathname)) {
    // A Bloom filter false positive, or a path that was never a redirect
    return Response.json({ error: 'No redirect' }, { status: 404 })
  }

  return Response.json(store[pathname])
}
