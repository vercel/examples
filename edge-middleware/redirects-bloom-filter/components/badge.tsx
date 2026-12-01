import type { ReactNode } from 'react'

const tones = {
  gray: 'border-gray-400 bg-gray-100 text-gray-900',
  blue: 'border-blue-300 bg-blue-100 text-blue-900',
  green: 'border-green-300 bg-green-100 text-green-900',
  amber: 'border-amber-300 bg-amber-100 text-amber-900',
} as const

export type BadgeTone = keyof typeof tones

export function Badge({
  tone = 'gray',
  children,
}: {
  tone?: BadgeTone
  children: ReactNode
}) {
  return (
    <span
      className={`inline-flex shrink-0 items-center whitespace-nowrap rounded-full border px-2 py-0.5 font-mono text-xs font-medium ${tones[tone]}`}
    >
      {children}
    </span>
  )
}
