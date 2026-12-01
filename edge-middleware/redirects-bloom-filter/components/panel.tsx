import type { ReactNode } from 'react'

export function Panel({
  eyebrow,
  title,
  description,
  children,
}: {
  eyebrow: string
  title: string
  description?: ReactNode
  children: ReactNode
}) {
  return (
    <section className="rounded-lg border border-gray-400 bg-background-100 p-5">
      <div className="mb-4 flex flex-col gap-1">
        <span className="font-mono text-xs font-medium uppercase tracking-wide text-gray-900">
          {eyebrow}
        </span>
        <h2 className="text-base font-semibold">{title}</h2>
        {description ? (
          <p className="max-w-2xl leading-6 text-gray-900">{description}</p>
        ) : null}
      </div>
      {children}
    </section>
  )
}
