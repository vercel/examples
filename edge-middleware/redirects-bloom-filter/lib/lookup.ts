import type { RedirectEntry } from '@/redirects/types'

/**
 * Looks up a path in the full redirect store.
 *
 * This example serves the store from a Route Handler backed by a JSON file,
 * which keeps the 5 MB file out of the proxy bundle. In production, query
 * your store directly instead, for example Global Config or Redis.
 */
export async function lookupRedirect(
  pathname: string,
  origin: string
): Promise<RedirectEntry | null> {
  const url = new URL('/api/redirects', origin)
  url.searchParams.set('pathname', pathname)

  const response = await fetch(url)
  if (!response.ok) return null

  const entry: RedirectEntry = await response.json()
  return entry
}
