'use client'

import { useChat } from '@ai-sdk/react'
import { DefaultChatTransport } from 'ai'
import { useEffect, useRef, useState, type FormEvent } from 'react'
import type { Media, Task } from '../lib/store'
import type { taskList } from '../lib/tasks'

type DisplayTask = ReturnType<typeof taskList>[number]

const transport = new DefaultChatTransport({
  prepareSendMessagesRequest: ({ messages }) => ({
    body: {
      messages: messages.slice(-30).flatMap(({ id, role, parts }) => {
        const text = parts.flatMap((part) =>
          part.type === 'text' && part.text
            ? [{ type: 'text', text: part.text }]
            : []
        )
        return text.length ? [{ id, role, parts: text }] : []
      }),
    },
  }),
})

const labels: Record<Task['state'], string> = {
  approval: 'Approval required',
  rejected: 'Rejected',
  submitting: 'Submitting',
  unknown: 'Submission uncertain',
  pending: 'Queued',
  processing: 'Processing',
  succeeded: 'Completed',
  failed: 'Failed',
  'timed-out': 'Tracking ended',
}

function MediaPreview({ media }: { media: Media }) {
  const [failed, setFailed] = useState(false)
  return (
    <figure>
      {!failed && media.kind === 'video' && (
        <video
          controls
          aria-label="Generated video"
          preload="metadata"
          src={media.url}
          onError={() => setFailed(true)}
        />
      )}
      {!failed && media.kind === 'image' && (
        /* The browser loads the provider's signed URL directly. */
        // eslint-disable-next-line @next/next/no-img-element
        <img
          src={media.url}
          alt="Generated image"
          loading="lazy"
          referrerPolicy="no-referrer"
          onError={() => setFailed(true)}
        />
      )}
      <figcaption>
        {failed && 'Preview unavailable. '}
        <a href={media.url} target="_blank" rel="noreferrer noopener">
          Open generated media
        </a>
      </figcaption>
    </figure>
  )
}

async function request<T>(url: string, init?: RequestInit): Promise<T> {
  const response = await fetch(url, { ...init, cache: 'no-store' })
  const data = await response.json()
  if (!response.ok) throw new Error(data.error || 'Request failed.')
  return data
}

export default function Chat({
  connectionError,
}: {
  connectionError?: string
}) {
  const [connected, setConnected] = useState<boolean>()
  const [tasks, setTasks] = useState<DisplayTask[]>([])
  const [input, setInput] = useState('')
  const [problem, setProblem] = useState('')
  const [deciding, setDeciding] = useState<string>()
  const snapshot = useRef(0)
  const { messages, sendMessage, status, stop, error, clearError } = useChat({
    transport,
  })
  const busy = status === 'submitted' || status === 'streaming'

  useEffect(() => {
    const controller = new AbortController()
    let timer: ReturnType<typeof setTimeout>
    async function update() {
      const version = ++snapshot.current
      let delay = 5000
      try {
        const [{ connected }, { tasks }] = await Promise.all([
          request<{ connected: boolean }>('/api/connection', {
            signal: controller.signal,
          }),
          request<{ tasks: DisplayTask[] }>('/api/tasks', {
            method: 'POST',
            signal: controller.signal,
          }).catch((error) => {
            if (error.message === 'Session ended.') return { tasks: [] }
            throw error
          }),
        ])
        if (version === snapshot.current && !controller.signal.aborted) {
          setConnected(connected)
          setTasks(tasks)
        }
      } catch {
        if (!controller.signal.aborted) {
          setConnected((previous) => previous ?? false)
          delay = 10_000
        }
      } finally {
        if (!controller.signal.aborted) timer = setTimeout(update, delay)
      }
    }
    void update()
    return () => {
      controller.abort()
      clearTimeout(timer)
    }
  }, [])

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault()
    const text = input.trim()
    if (!text || !connected || busy) return
    clearError()
    setProblem('')
    void sendMessage({ text }).catch(() => undefined)
    setInput('')
  }

  async function decide(id: string, approve: boolean) {
    setDeciding(id)
    setProblem('')
    try {
      const { tasks } = await request<{ tasks: DisplayTask[] }>(
        '/api/approve',
        {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ id, approve }),
        }
      )
      ++snapshot.current
      setTasks(tasks)
    } catch (error) {
      setProblem(
        error instanceof Error
          ? error.message
          : 'Could not submit your decision.'
      )
    } finally {
      setDeciding(undefined)
    }
  }

  return (
    <main>
      <header className="masthead">
        <div>
          <h1>Kling MCP Studio</h1>
          <p>
            Chat with Kling and review generation requests before spending
            credits.
          </p>
        </div>
        <div className="connection">
          <span role="status">
            {connected === undefined
              ? 'Checking connection…'
              : connected
              ? 'Connected'
              : 'Disconnected'}
          </span>
          <form
            action={connected ? '/api/auth/logout' : '/api/auth/login'}
            method="post"
          >
            <button
              type="submit"
              disabled={connected === undefined || !!deciding}
            >
              {connected ? 'Disconnect' : 'Connect Kling'}
            </button>
          </form>
        </div>
      </header>

      {(problem || error || (!connected && connectionError)) && (
        <p role="alert" className="error">
          {problem ||
            (error &&
              'Chat failed. Check your connection and model configuration, then try again.') ||
            connectionError}
        </p>
      )}

      <div className="workspace">
        <section className="panel chat" aria-labelledby="chat-label">
          <h2 id="chat-label">Chat</h2>
          <div role="log" aria-label="Conversation" className="messages">
            {!messages.length && (
              <p className="muted">
                Ask about available models or describe an image or video to
                generate.
              </p>
            )}
            {messages.map((message) => (
              <article className={'message ' + message.role} key={message.id}>
                <strong>{message.role === 'user' ? 'You' : 'Assistant'}</strong>
                {message.parts.map((part, index) => {
                  if (part.type === 'text')
                    return <p key={index}>{part.text}</p>
                  if (part.type.startsWith('tool-') && 'state' in part) {
                    const name = part.type.slice(5)
                    const output = 'output' in part ? part.output : undefined
                    const outcome =
                      output && typeof output === 'object'
                        ? 'error' in output
                          ? 'Failed'
                          : 'approvalId' in output
                          ? 'Review in generation panel'
                          : 'Complete'
                        : part.state === 'output-error'
                        ? 'Failed'
                        : 'Working…'
                    return (
                      <div className="tool" key={index}>
                        {name} · {outcome}
                      </div>
                    )
                  }
                  return null
                })}
              </article>
            ))}
            {status === 'submitted' && <p role="status">Starting response…</p>}
          </div>
          <form className="composer" onSubmit={submit}>
            <label htmlFor="prompt">Message</label>
            <textarea
              id="prompt"
              rows={3}
              maxLength={4000}
              value={input}
              onChange={(event) => setInput(event.target.value)}
              disabled={!connected}
            />
            <div className="actions">
              <button
                className="primary"
                type="submit"
                disabled={!connected || busy || !input.trim()}
              >
                Send
              </button>
              {busy && (
                <button type="button" onClick={stop}>
                  Stop response
                </button>
              )}
            </div>
          </form>
        </section>

        <section
          className="panel generation"
          aria-labelledby="generation-label"
        >
          <h2 id="generation-label">Generations</h2>
          {!tasks.length && (
            <p className="muted">
              Generation requests, Element changes, and media appear here.
            </p>
          )}
          {tasks
            .slice()
            .reverse()
            .map((task) => (
              <article className="task" key={task.id}>
                <div className="task-title">
                  <h3>{task.name.replaceAll('_', ' ')}</h3>
                  <span role="status">{labels[task.state]}</span>
                </div>
                {task.state === 'approval' && (
                  <>
                    <p>
                      {task.name === 'element_delete'
                        ? 'This permanently deletes the specified Element from your Kling account.'
                        : 'This operation may spend credits or change an Element in your Kling account. A verified credit estimate is unavailable.'}
                    </p>
                    <pre aria-label="Tool parameters">
                      {JSON.stringify(task.args, null, 2)}
                    </pre>
                    <div className="actions">
                      <button
                        className="primary"
                        disabled={!!deciding || !connected}
                        onClick={() => void decide(task.id, true)}
                      >
                        {task.name === 'element_delete'
                          ? 'Delete Element'
                          : 'Approve operation'}
                      </button>
                      <button
                        disabled={!!deciding || !connected}
                        onClick={() => void decide(task.id, false)}
                      >
                        Reject
                      </button>
                    </div>
                    {deciding === task.id && (
                      <p role="status">Recording decision…</p>
                    )}
                  </>
                )}
                {task.generationId && (
                  <p className="muted">ID {task.generationId}</p>
                )}
                {task.creditsConsumed !== undefined && (
                  <p>{task.creditsConsumed} credits used</p>
                )}
                {task.detail && <p>{task.detail}</p>}
                {task.state === 'succeeded' &&
                  task.generationId &&
                  !task.media?.length && (
                    <p>
                      No usable preview URL was returned. Check the generation
                      in Kling.
                    </p>
                  )}
                {task.media?.map((media, index) => (
                  <MediaPreview key={index} media={media} />
                ))}
              </article>
            ))}
        </section>
      </div>
    </main>
  )
}
