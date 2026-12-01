import { ScalableBloomFilter } from 'bloom-filters'
import exportedFilter from '@/redirects/bloom-filter.json'

// `fromJSON` types its argument as the global `JSON` object rather than a
// plain object. Copying the export onto a prototype-less object gives the
// library the plain data it reads at runtime without an unsafe cast.
const bloomFilter: ScalableBloomFilter = ScalableBloomFilter.fromJSON(
  Object.assign(Object.create(null), exportedFilter)
)

/**
 * Returns `false` when the path is definitely not a redirect, and `true`
 * when it might be. A `true` result still needs a lookup to confirm.
 */
export function mightRedirect(pathname: string): boolean {
  return bloomFilter.has(pathname)
}
