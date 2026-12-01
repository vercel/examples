// Rebuilds the Bloom filter after you change redirects.json.
// Run with `pnpm generate-bloom-filter` (Node.js 22.18+ runs TypeScript directly).
import { readFileSync, statSync, writeFileSync } from 'node:fs'
import { createRequire } from 'node:module'

const require = createRequire(import.meta.url)
const { ScalableBloomFilter } = require('bloom-filters')

const ERROR_RATE = 0.0001
const dir = new URL('./', import.meta.url)
const redirects: Record<string, unknown> = JSON.parse(
  readFileSync(new URL('redirects.json', dir), 'utf8')
)
const paths = Object.keys(redirects)

// Size the filter for the current redirect list and target error rate
const filter = new ScalableBloomFilter(paths.length, ERROR_RATE)
for (const path of paths) filter.add(path)

const serializedFilter = JSON.stringify(filter.saveAsJSON())
writeFileSync(new URL('bloom-filter.json', dir), serializedFilter)

// Find one path that the filter reports as "maybe" but isn't a redirect,
// so the demo can show how the lookup handles a false positive
let sampleFalsePositive: string | null = null
for (let i = 0; i < 1_000_000 && !sampleFalsePositive; i++) {
  const candidate = `/blog/post-${i}`
  if (filter.has(candidate) && !(candidate in redirects)) {
    sampleFalsePositive = candidate
  }
}

const stats = {
  redirectCount: paths.length,
  errorRate: ERROR_RATE,
  // Measure the minified JSON, which is what the proxy bundle contains
  filterBytes: Buffer.byteLength(serializedFilter),
  storeBytes: statSync(new URL('redirects.json', dir)).size,
  sampleFalsePositive,
}
writeFileSync(new URL('stats.json', dir), JSON.stringify(stats, null, 2) + '\n')

console.log(stats)
