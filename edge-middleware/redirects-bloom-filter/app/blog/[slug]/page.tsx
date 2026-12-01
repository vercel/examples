import Link from 'next/link'

export default async function BlogPost({
  params,
}: {
  params: Promise<{ slug: string }>
}) {
  const { slug } = await params

  return (
    <main className="mx-auto flex max-w-5xl flex-col gap-4 px-4 pb-16 pt-12">
      <span className="font-mono text-xs uppercase tracking-wide text-gray-900">
        200 · rendered by the app
      </span>
      <h1 className="text-4xl font-semibold tracking-tight">Blog post</h1>
      <p className="max-w-2xl text-base leading-7 text-gray-900">
        <code className="font-mono text-gray-1000">/blog/{slug}</code>{' '}
        isn&apos;t a redirect, so the proxy let the request through.
      </p>
      <Link href="/" className="text-blue-700 hover:underline">
        ← Back to the demo
      </Link>
    </main>
  )
}
