import Link from 'next/link'
import { DEPLOY_URL, REPO_URL } from '@/lib/site'

export function SiteHeader() {
  return (
    <header className="sticky top-0 z-10 border-b border-gray-400 bg-background-100/85 backdrop-blur">
      <div className="mx-auto flex h-16 max-w-5xl items-center justify-between px-4">
        <Link href="/" className="flex items-center gap-2.5 font-semibold">
          <svg
            aria-label="Vercel"
            viewBox="0 0 76 65"
            className="h-4 w-4"
            fill="currentColor"
          >
            <path d="M37.5274 0L75.0548 65H0L37.5274 0Z" />
          </svg>
          <span className="text-xl font-light text-gray-400">/</span>
          <span>Redirects with a Bloom filter</span>
        </Link>
        <nav className="flex items-center gap-4">
          <a
            href={REPO_URL}
            className="text-gray-900 transition-colors hover:text-gray-1000 max-sm:hidden"
          >
            Source
          </a>
          <a
            href={DEPLOY_URL}
            className="inline-flex h-8 items-center gap-2 rounded-md bg-gray-1000 px-3 font-medium text-background-100 transition-opacity hover:opacity-90"
          >
            <svg
              viewBox="0 0 76 65"
              className="h-3 w-3"
              fill="currentColor"
              aria-hidden
            >
              <path d="M37.5274 0L75.0548 65H0L37.5274 0Z" />
            </svg>
            Deploy
          </a>
        </nav>
      </div>
    </header>
  )
}
