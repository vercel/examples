import { z } from 'zod'
import { discover, invoke } from '../../../lib/mcp'
import {
  connect,
  json,
  readJson,
  sameOrigin,
  sessionId,
} from '../../../lib/session'
import { store } from '../../../lib/store'
import { decoded, submitted, taskList } from '../../../lib/tasks'
import { decide, schemaHash } from '../../../lib/tools'

export const maxDuration = 90
const decision = z
  .object({
    id: z.string().regex(/^[A-Za-z0-9_-]{43}$/),
    approve: z.boolean(),
  })
  .strict()

export async function POST(request: Request) {
  if (!sameOrigin(request)) return json({ error: 'Invalid origin' }, 403)
  const id = await sessionId()
  if (!id) return json({ error: 'Connect your MCP account first.' }, 401)
  let input: z.infer<typeof decision>
  try {
    input = decision.parse(await readJson(request, 1024))
  } catch {
    return json({ error: 'Invalid decision' }, 400)
  }
  const database = store()
  const task = database.update(
    id,
    (session) => session.credentials && decide(session, input.id, input.approve)
  )
  if (!task) return json({ error: 'This approval is no longer pending.' }, 409)

  if (input.approve) {
    let connection: Awaited<ReturnType<typeof connect>> | undefined
    let attempted = false
    try {
      connection = await connect(id)
      const signal = AbortSignal.timeout(30_000)
      const selected = (await discover(connection.client, signal)).get(
        task.name
      )
      if (
        !selected ||
        schemaHash(selected.definition.inputSchema) !== task.schemaHash ||
        !selected.validate(task.args) ||
        !database.get(id)
      ) {
        throw new Error('Tool changed or session ended')
      }
      attempted = true
      const result = decoded(
        await invoke(connection.client, selected.definition, task.args, signal)
      )
      database.update(id, (session) => submitted(session, task.id, result))
    } catch {
      database.update(id, (session) => {
        const current = session.tasks.find(
          (item) => item.id === task.id && item.state === 'submitting'
        )
        if (!current) return
        current.state = attempted ? 'unknown' : 'failed'
        current.detail = attempted
          ? 'Submission outcome is unknown. Check your Kling account before submitting again.'
          : 'No operation was sent. Check your connection and request a fresh proposal.'
      })
    } finally {
      await connection?.close()
    }
  }

  const session = database.get(id)
  return session
    ? json({ tasks: taskList(session) })
    : json({ error: 'Session ended.' }, 401)
}
