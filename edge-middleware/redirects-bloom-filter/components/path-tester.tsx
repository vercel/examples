'use client'

import { useState, useTransition, type FormEvent } from 'react'
import type { CheckResult } from '@/app/api/check/route'
import { Badge, type BadgeTone } from '@/components/badge'

export interface Preset {
  label: string
  pathname: string
}

type StepState = { tone: BadgeTone; label: string; detail: string }

function formatMs(ms: number) {
  return ms < 1 ? `${(ms * 1000).toFixed(0)} µs` : `${ms.toFixed(1)} ms`
}

function describe(result: CheckResult): StepState[] {
  const filter: StepState = result.mightRedirect
    ? {
        tone: 'blue',
        label: 'Maybe',
        detail: `The path might be a redirect (${formatMs(result.filterMs)}).`,
      }
    : {
        tone: 'green',
        label: 'Definitely not',
        detail: `Ruled out in memory (${formatMs(result.filterMs)}).`,
      }

  const lookupTime =
    result.lookupMs === null ? '' : ` (${formatMs(result.lookupMs)})`
  const lookup: StepState = !result.mightRedirect
    ? { tone: 'gray', label: 'Skipped', detail: 'No lookup needed.' }
    : result.entry
    ? {
        tone: 'green',
        label: 'Found',
        detail: `Entry confirmed in the store${lookupTime}.`,
      }
    : {
        tone: 'amber',
        label: 'False positive',
        detail: `The filter said maybe, but the store has no entry${lookupTime}.`,
      }

  const response: StepState = result.entry
    ? {
        tone: 'blue',
        label: result.entry.permanent ? '308' : '307',
        detail: `Redirects to ${result.entry.destination}`,
      }
    : { tone: 'gray', label: '200', detail: 'The app renders the page.' }

  return [filter, lookup, response]
}

const STEP_NAMES = ['Bloom filter', 'Store lookup', 'Response']

export function PathTester({ presets }: { presets: Preset[] }) {
  const [pathname, setPathname] = useState(presets[0]?.pathname ?? '/')
  const [result, setResult] = useState<CheckResult | null>(null)
  const [error, setError] = useState<string | null>(null)
  const [isPending, startTransition] = useTransition()

  function check(path: string) {
    setPathname(path)
    startTransition(async () => {
      setError(null)
      const response = await fetch(
        `/api/check?pathname=${encodeURIComponent(path)}`
      )
      if (!response.ok) {
        setError('The check failed. Try again.')
        return
      }
      const data: CheckResult = await response.json()
      setResult(data)
    })
  }

  function onSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    check(pathname)
  }

  const steps = result ? describe(result) : null

  return (
    <div className="flex flex-col gap-4">
      <form onSubmit={onSubmit} className="flex gap-2 max-sm:flex-col">
        <label htmlFor="pathname" className="sr-only">
          Path
        </label>
        <input
          id="pathname"
          value={pathname}
          onChange={(event) => setPathname(event.target.value)}
          spellCheck={false}
          className="h-10 flex-1 rounded-md border border-gray-400 bg-background-100 px-3 font-mono outline-none transition-shadow focus:ring-2 focus:ring-blue-300"
        />
        <button
          type="submit"
          disabled={isPending}
          className="h-10 rounded-md bg-gray-1000 px-4 font-medium text-background-100 transition-opacity hover:opacity-90 disabled:opacity-60"
        >
          {isPending ? 'Checking…' : 'Check path'}
        </button>
      </form>

      <div className="flex flex-wrap gap-2">
        {presets.map((preset) => (
          <button
            key={preset.pathname}
            type="button"
            onClick={() => check(preset.pathname)}
            className="rounded-full border border-gray-400 px-3 py-1 text-gray-900 transition-colors hover:border-gray-700 hover:text-gray-1000"
          >
            {preset.label}
          </button>
        ))}
      </div>

      <ol className="grid gap-3 md:grid-cols-3" aria-live="polite">
        {STEP_NAMES.map((name, index) => {
          const step = steps?.[index]
          return (
            <li
              key={name}
              className={`flex flex-col gap-2 rounded-md border border-gray-400 p-4 transition-opacity ${
                isPending ? 'opacity-50' : ''
              }`}
            >
              <div className="flex items-center justify-between gap-2">
                <span className="font-mono text-xs uppercase tracking-wide text-gray-900">
                  {index + 1}. {name}
                </span>
                {step ? <Badge tone={step.tone}>{step.label}</Badge> : null}
              </div>
              <p className="break-all leading-6 text-gray-900">
                {step ? step.detail : 'Check a path to see this step.'}
              </p>
            </li>
          )
        })}
      </ol>

      {error ? <p className="text-amber-900">{error}</p> : null}

      {result ? (
        <p className="text-gray-900">
          See it for real: open{' '}
          <a
            href={result.pathname}
            target="_blank"
            rel="noreferrer"
            className="font-mono text-blue-700 hover:underline"
          >
            {result.pathname}
          </a>{' '}
          in a new tab and <code className="font-mono">proxy.ts</code> handles
          it.
        </p>
      ) : null}
    </div>
  )
}
