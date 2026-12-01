import type { NextRequest } from 'next/server'
import { mightRedirect } from '@/lib/bloom-filter'
import { lookupRedirect } from '@/lib/lookup'
import type { RedirectEntry } from '@/redirects/types'

export interface CheckResult {
  pathname: string
  mightRedirect: boolean
  filterMs: number
  lookupMs: number | null
  entry: RedirectEntry | null
}

// Runs the same steps as proxy.ts and reports what happened at each one,
// so the demo can show the work behind a request.
export async function GET(request: NextRequest) {
  const raw = request.nextUrl.searchParams.get('pathname')?.trim()
  if (!raw) {
    return Response.json({ error: 'Missing pathname' }, { status: 400 })
  }
  const pathname = raw.startsWith('/') ? raw : `/${raw}`

  const filterStart = performance.now()
  const maybe = mightRedirect(pathname)
  const filterMs = performance.now() - filterStart

  let entry: RedirectEntry | null = null
  let lookupMs: number | null = null
  if (maybe) {
    const lookupStart = performance.now()
    entry = await lookupRedirect(pathname, request.nextUrl.origin)
    lookupMs = performance.now() - lookupStart
  }

  const result: CheckResult = {
    pathname,
    mightRedirect: maybe,
    filterMs,
    lookupMs,
    entry,
  }
  return Response.json(result)
}
