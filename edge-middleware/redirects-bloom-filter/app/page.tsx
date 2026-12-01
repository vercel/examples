import { Panel } from '@/components/panel'
import { PathTester, type Preset } from '@/components/path-tester'
import { DEPLOY_URL, REPO_URL } from '@/lib/site'
import stats from '@/redirects/stats.json'
import type { FilterStats } from '@/redirects/types'

const filterStats: FilterStats = stats

function formatBytes(bytes: number) {
  return bytes >= 1_000_000
    ? `${(bytes / 1_000_000).toFixed(1)} MB`
    : `${Math.round(bytes / 1000)} KB`
}

// Round down for the headline, for example 50,003 becomes 50,000
const headlineCount = (
  Math.floor(filterStats.redirectCount / 1000) * 1000
).toLocaleString('en-US')

const presets: Preset[] = [
  { label: 'Redirect', pathname: '/blog/should-redirect-to-vercel' },
  { label: 'Redirect with query', pathname: '/blog/should-redirect-to-9999' },
  { label: 'Regular page', pathname: '/blog/hello-world' },
  ...(filterStats.sampleFalsePositive
    ? [{ label: 'False positive', pathname: filterStats.sampleFalsePositive }]
    : []),
]

const metrics = [
  {
    label: 'Redirects',
    value: filterStats.redirectCount.toLocaleString('en-US'),
  },
  { label: 'Redirect store', value: formatBytes(filterStats.storeBytes) },
  { label: 'Bloom filter', value: formatBytes(filterStats.filterBytes) },
  { label: 'False positive rate', value: `${filterStats.errorRate * 100}%` },
]

const steps = [
  {
    title: 'Check the filter',
    body: 'proxy.ts loads the Bloom filter into memory once and checks every request path against it.',
  },
  {
    title: 'Skip most lookups',
    body: 'When the filter says a path is definitely not a redirect, the request continues with no lookup.',
  },
  {
    title: 'Confirm the rest',
    body: 'When the filter says maybe, proxy.ts looks the path up in the store. A miss is a false positive, and the page renders.',
  },
]

export default function Page() {
  return (
    <main className="mx-auto flex max-w-5xl flex-col gap-6 px-4 pb-16 pt-12">
      <section className="flex flex-col gap-4">
        <h1 className="max-w-3xl text-4xl font-semibold leading-tight tracking-tight">
          Serve {headlineCount} redirects without a lookup on every request
        </h1>
        <p className="max-w-2xl text-base leading-7 text-gray-900">
          A{' '}
          <a
            href="https://en.wikipedia.org/wiki/Bloom_filter"
            className="text-gray-1000 underline underline-offset-4"
          >
            Bloom filter
          </a>{' '}
          in Next.js Proxy rules out paths that can&apos;t be redirects, so only
          likely matches query the redirect store.
        </p>
        <div className="flex gap-3">
          <a
            href={DEPLOY_URL}
            className="inline-flex h-10 items-center rounded-md bg-gray-1000 px-4 font-medium text-background-100 transition-opacity hover:opacity-90"
          >
            Deploy
          </a>
          <a
            href={REPO_URL}
            className="inline-flex h-10 items-center rounded-md border border-gray-400 bg-background-100 px-4 font-medium transition-colors hover:bg-gray-100"
          >
            View source
          </a>
        </div>
      </section>

      <dl className="grid grid-cols-2 gap-px overflow-hidden rounded-lg border border-gray-400 bg-gray-400 md:grid-cols-4">
        {metrics.map((metric) => (
          <div
            key={metric.label}
            className="flex flex-col gap-1 bg-background-100 p-4"
          >
            <dt className="font-mono text-xs uppercase tracking-wide text-gray-900">
              {metric.label}
            </dt>
            <dd className="text-2xl font-semibold tracking-tight">
              {metric.value}
            </dd>
          </div>
        ))}
      </dl>

      <Panel
        eyebrow="Try it"
        title="Trace a request"
        description="Pick a path or type your own to see what the proxy does at each step."
      >
        <PathTester presets={presets} />
      </Panel>

      <Panel
        eyebrow="How it works"
        title="One in-memory check, then a lookup only when needed"
      >
        <ol className="grid gap-3 md:grid-cols-3">
          {steps.map((step, index) => (
            <li
              key={step.title}
              className="flex flex-col gap-2 rounded-md bg-gray-100 p-4"
            >
              <span className="font-mono text-xs text-gray-900">
                0{index + 1}
              </span>
              <h3 className="font-semibold">{step.title}</h3>
              <p className="leading-6 text-gray-900">{step.body}</p>
            </li>
          ))}
        </ol>
      </Panel>

      <Panel eyebrow="Choosing an approach" title="When to use this pattern">
        <div className="flex flex-col gap-3 leading-6 text-gray-900">
          <p>
            On Pro and Enterprise, start with{' '}
            <a
              href="https://vercel.com/docs/routing/redirects/bulk-redirects"
              className="text-blue-700 hover:underline"
            >
              Bulk Redirects
            </a>{' '}
            for large lists of exact path redirects. The CDN serves them before
            any of your code runs, using the same Bloom filter technique, and
            you can update them without redeploying.
          </p>
          <p>
            Use this pattern when your redirects already live in a store you
            manage, such as{' '}
            <a
              href="https://vercel.com/docs/global-config"
              className="text-blue-700 hover:underline"
            >
              Global Config
            </a>{' '}
            or{' '}
            <a
              href="https://vercel.com/docs/redis"
              className="text-blue-700 hover:underline"
            >
              Redis
            </a>
            , when you need logic around the lookup, such as checking a cookie
            or header before redirecting, or when you&apos;re on the Hobby plan.
          </p>
          <p>
            The filter is built into the deployment, so rebuild and redeploy it
            when you add redirect paths. Measure first: if your store is already
            fast to read, the filter may not be worth it.
          </p>
        </div>
      </Panel>
    </main>
  )
}
