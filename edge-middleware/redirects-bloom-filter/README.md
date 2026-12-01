---
name: Redirects with a Bloom Filter
slug: edge-redirects-bloom-filter
description: Serve a large list of redirects from Next.js Proxy, using a Bloom filter to skip lookups for paths that aren't redirects.
framework: Next.js
useCase: Redirects
css: Tailwind
deployUrl: https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/edge-middleware/redirects-bloom-filter&project-name=redirects-bloom-filter&repository-name=redirects-bloom-filter
demoUrl: https://redirects-bloom-filter.vercel.app/
relatedTemplates:
  - redirects-upstash
---

# Redirects with a Bloom Filter

This example serves 50,000 redirects from [Next.js Proxy](https://nextjs.org/docs/app/api-reference/file-conventions/proxy). A [Bloom filter](https://en.wikipedia.org/wiki/Bloom_filter) checks each request path in memory first. When the filter says a path is definitely not a redirect, the request continues with no lookup. When it says the path might be a redirect, the proxy confirms it against the redirect store, because Bloom filters can return false positives.

The redirects are stored in a JSON file and served from a Route Handler, which keeps the 5 MB file out of the proxy bundle. The same approach works with a store such as [Global Config](https://vercel.com/docs/global-config) or [Redis](https://vercel.com/docs/redis): query it from `lib/lookup.ts` instead.

## Demo

https://redirects-bloom-filter.vercel.app/

The demo traces a request through each step, including a false positive, and links to the real redirect so you can watch `proxy.ts` handle it.

## When to use this pattern

On Pro and Enterprise, start with [Bulk Redirects](https://vercel.com/docs/routing/redirects/bulk-redirects) for large lists of exact path redirects. The CDN serves them before your code runs, and you can update them without redeploying.

Use this pattern when your redirects already live in a store you manage, when you need logic around the lookup (such as checking a cookie or header before redirecting), or when you're on the Hobby plan. Before adopting it, measure whether the filter is faster than querying your store directly.

## How it works

| File                                 | Role                                                                                |
| ------------------------------------ | ----------------------------------------------------------------------------------- |
| `proxy.ts`                           | Checks the Bloom filter, looks up likely matches, and redirects with `307` or `308` |
| `lib/bloom-filter.ts`                | Loads the generated filter into memory once per instance                            |
| `lib/lookup.ts`                      | Looks up a path in the redirect store                                               |
| `app/api/redirects/route.ts`         | Serves the redirect store from `redirects/redirects.json`                           |
| `redirects/generate-bloom-filter.ts` | Rebuilds `bloom-filter.json` and `stats.json` from `redirects.json`                 |

Each entry in `redirects/redirects.json` maps a source path to a destination:

```json
{
  "/blog/should-redirect-to-vercel": {
    "destination": "https://www.vercel.com",
    "permanent": false
  }
}
```

The filter is built into the deployment. After you add redirect paths, rebuild it and redeploy:

```bash
pnpm generate-bloom-filter
```

The script needs Node.js 22.18 or later, which runs TypeScript files directly.

## How to Use

You can choose from one of the following two methods to use this repository:

### One-Click Deploy

Deploy the example using [Vercel](https://vercel.com?utm_source=github&utm_medium=readme&utm_campaign=vercel-examples):

[![Deploy with Vercel](https://vercel.com/button)](https://vercel.com/new/clone?repository-url=https://github.com/vercel/examples/tree/main/edge-middleware/redirects-bloom-filter&project-name=redirects-bloom-filter&repository-name=redirects-bloom-filter)

### Clone and Deploy

Use [`create-next-app`](https://nextjs.org/docs/app/api-reference/cli/create-next-app) to bootstrap the example:

```bash
pnpm create next-app --example https://github.com/vercel/examples/tree/main/edge-middleware/redirects-bloom-filter
```

Next, run Next.js in development mode:

```bash
pnpm dev
```

Deploy it to the cloud with [Vercel](https://vercel.com/new?utm_source=github&utm_medium=readme&utm_campaign=vercel-examples) ([Documentation](https://nextjs.org/docs/app/building-your-application/deploying)).
