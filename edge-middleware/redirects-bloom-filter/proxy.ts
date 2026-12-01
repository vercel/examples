import { NextResponse, type NextRequest } from 'next/server'
import { mightRedirect } from '@/lib/bloom-filter'
import { lookupRedirect } from '@/lib/lookup'

export async function proxy(request: NextRequest) {
  const { pathname, origin } = request.nextUrl

  // Most requests aren't redirects. The Bloom filter rules them out in
  // memory, so they never pay for a lookup.
  if (!mightRedirect(pathname)) {
    return NextResponse.next()
  }

  try {
    // The filter said "maybe". Confirm against the store, since Bloom
    // filters can return false positives.
    const entry = await lookupRedirect(pathname, origin)

    if (entry) {
      return NextResponse.redirect(
        new URL(entry.destination, request.url),
        entry.permanent ? 308 : 307
      )
    }
  } catch (error) {
    // Fail open: if the lookup fails, serve the page instead of an error
    console.error('Redirect lookup failed', error)
  }

  return NextResponse.next()
}

export const config = {
  // Skip API routes, Next.js internals, and static files
  matcher: ['/((?!api|_next/static|_next/image|favicon.ico).*)'],
}
