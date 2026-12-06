import { fileURLToPath } from 'node:url'
import type { NextConfig } from 'next'

const nextConfig: NextConfig = {
  outputFileTracingRoot: fileURLToPath(new URL('.', import.meta.url)),
  logging: {
    incomingRequests: { ignore: [/^\/api\/auth\/callback(?:\?|$)/] },
  },
  async headers() {
    return [
      {
        source: '/:path*',
        headers: [{ key: 'Referrer-Policy', value: 'no-referrer' }],
      },
    ]
  },
}

export default nextConfig
