import 'server-only'
import { nonce } from './oauth.ts'
import {
  approvalLifetime,
  pollingLifetime,
  type Media,
  type Session,
  type Task,
} from './store.ts'
import { declaresTraceId, record } from './tools.ts'

export function decoded(result: unknown) {
  const value = record(result)
  if (!value || value.isError === true)
    throw new Error('MCP tool returned an error')
  const structured = record(value.structuredContent)
  if (structured) return structured
  if (Array.isArray(value.content)) {
    for (const item of value.content) {
      const text = record(item)?.text
      if (typeof text !== 'string') continue
      try {
        const parsed = record(JSON.parse(text))
        if (parsed) return parsed
      } catch {
        // Some MCP responses contain human-readable text alongside JSON.
      }
    }
  }
  return value
}

function generationId(value: unknown) {
  return typeof value === 'string' && /^[A-Za-z0-9_.:+/=-]{1,512}$/.test(value)
    ? value
    : undefined
}

function media(value: unknown, name: string): Media[] {
  if (!Array.isArray(value)) return []
  return value.slice(0, 20).flatMap((work) => {
    const item = record(work)
    if (!item) return []
    const raw = item.url
    if (typeof raw !== 'string' || raw.length > 8192) return []
    try {
      const url = new URL(raw)
      if (url.protocol !== 'https:' || url.username || url.password) return []
      const kind =
        item.contentType === 'video' || item.contentType === 'image'
          ? item.contentType
          : /\.(mp4|webm|mov|m4v)$/i.test(url.pathname) ||
            /video|motion_control/.test(name)
          ? 'video'
          : /\.(png|jpe?g|webp|gif|avif)$/i.test(url.pathname) ||
            /_to_image/.test(name)
          ? 'image'
          : 'unknown'
      return [{ url: url.href, kind }]
    } catch {
      return []
    }
  })
}

function applyResult(task: Task, result: Record<string, unknown>) {
  if (
    typeof result.creditsConsumed === 'number' &&
    Number.isFinite(result.creditsConsumed) &&
    result.creditsConsumed >= 0
  ) {
    task.creditsConsumed = result.creditsConsumed
  }
  const status =
    typeof result.status === 'string' ? result.status.toLowerCase() : ''
  if (
    [
      'succeed',
      'succeeded',
      'success',
      'completed',
      'partial_completed',
    ].includes(status)
  ) {
    task.state = 'succeeded'
    task.media = media(result.works, task.name)
    task.detail =
      status === 'partial_completed'
        ? 'The service completed part of this generation.'
        : undefined
  } else if (
    ['failed', 'fail', 'error', 'cancelled', 'canceled'].includes(status)
  ) {
    task.state = 'failed'
    task.detail = 'The service reported a terminal failure or cancellation.'
  } else if (['processing', 'running', 'in_progress'].includes(status)) {
    task.state = 'processing'
  } else if (
    ['pending', 'submitted', 'queued', 'queuing', 'queueing'].includes(status)
  ) {
    task.state = 'pending'
  } else {
    return false
  }
  return true
}

export function submitted(
  session: Session,
  id: string,
  result: Record<string, unknown>,
  now = Date.now()
) {
  const task = session.tasks.find(
    (item) => item.id === id && item.state === 'submitting'
  )
  if (!task) return
  const generation = generationId(result.generationId)
  if (
    generation &&
    session.tasks.some((item) => item.generationId === generation)
  ) {
    task.state = 'unknown'
    task.detail = 'This generation ID is already tracked in this session.'
    return
  }
  task.generationId = generation
  const known = applyResult(task, result)
  // Element mutations may finish synchronously. Only use explicit success signals.
  const element = generationId(result.elementId ?? result.id)
  if (
    !generation &&
    task.name.startsWith('element_') &&
    !known &&
    (result.success === true || (task.name === 'element_create' && element))
  ) {
    task.state = 'succeeded'
    task.detail = element ? 'Element ID ' + element : undefined
  } else if (
    task.state === 'submitting' ||
    task.state === 'pending' ||
    task.state === 'processing'
  ) {
    task.state = generation
      ? task.state === 'processing'
        ? 'processing'
        : 'pending'
      : 'unknown'
    task.detail = generation
      ? undefined
      : task.name.startsWith('element_')
      ? 'The service did not return an explicit outcome. Check your Elements before submitting again.'
      : 'The service returned no usable generation ID. Check your Kling account before submitting again.'
    task.nextPoll = now + 3000
    task.deadline = now + pollingLifetime
  }
}

export function expireTasks(session: Session, now = Date.now()) {
  for (const task of session.tasks) {
    if (task.state === 'approval' && now >= task.createdAt + approvalLifetime) {
      task.state = 'rejected'
      task.detail = 'Approval expired.'
    }
    if (task.state === 'submitting' && now >= (task.deadline ?? 0)) {
      task.state = 'unknown'
      task.detail =
        'Submission outcome is unknown. Check your Kling account before submitting again.'
    }
    if (
      (task.state === 'pending' || task.state === 'processing') &&
      now >= (task.deadline ?? 0)
    ) {
      task.state = 'timed-out'
      task.detail =
        'Tracking ended. The service may still be processing this generation.'
    }
  }
}

export function claimPoll(session: Session, now = Date.now()) {
  expireTasks(session, now)
  const task = session.tasks
    .filter(
      (item) =>
        (item.state === 'pending' || item.state === 'processing') &&
        item.generationId &&
        now >= (item.nextPoll ?? 0)
    )
    .sort((a, b) => (a.nextPoll ?? 0) - (b.nextPoll ?? 0))[0]
  if (!task) return
  task.pollLease = nonce()
  // Longer than the bounded MCP work for this request.
  task.nextPoll = now + 60_000
  return structuredClone(task)
}

export function queryArgs(task: Task, schema: Record<string, unknown>) {
  const { taskTraceId } = task.args
  return {
    generationId: task.generationId,
    ...(typeof taskTraceId === 'string' && declaresTraceId(schema)
      ? { taskTraceId }
      : {}),
  }
}

export function finishPoll(
  session: Session,
  lease: Task,
  result?: Record<string, unknown>,
  now = Date.now()
) {
  expireTasks(session, now)
  const task = session.tasks.find(
    (item) =>
      item.id === lease.id &&
      item.pollLease === lease.pollLease &&
      (item.state === 'pending' || item.state === 'processing')
  )
  if (!task) return
  delete task.pollLease
  const matches =
    result &&
    (result.generationId === undefined ||
      result.generationId === task.generationId)
  const updated = matches && applyResult(task, result)
  task.failures = updated ? 0 : (task.failures ?? 0) + 1
  task.nextPoll = now + Math.min(30_000, 5000 * 2 ** task.failures)
  if (task.state === 'pending' || task.state === 'processing') {
    task.detail = updated
      ? undefined
      : 'Status temporarily unavailable. Retrying while this page is open.'
  }
}

export function taskList(session: Session) {
  return session.tasks.map((task) => ({
    id: task.id,
    name: task.name,
    state: task.state,
    generationId: task.generationId,
    media: task.media,
    detail: task.detail,
    creditsConsumed: task.creditsConsumed,
    args: task.state === 'approval' ? task.args : undefined,
  }))
}
