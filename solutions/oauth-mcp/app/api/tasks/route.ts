import { discover, invoke } from '../../../lib/mcp'
import { connect, json, sameOrigin, sessionId } from '../../../lib/session'
import { store } from '../../../lib/store'
import {
  claimPoll,
  decoded,
  expireTasks,
  finishPoll,
  queryArgs,
  taskList,
} from '../../../lib/tasks'

export const maxDuration = 75

export async function POST(request: Request) {
  if (!sameOrigin(request)) return json({ error: 'Invalid origin' }, 403)
  const id = await sessionId()
  if (!id) return json({ tasks: [] })
  const database = store()
  const lease = database.update(id, (session) => {
    if (session.credentials) return claimPoll(session)
    expireTasks(session)
  })
  if (lease) {
    let connection: Awaited<ReturnType<typeof connect>> | undefined
    let output: Record<string, unknown> | undefined
    try {
      connection = await connect(id)
      const signal = AbortSignal.timeout(30_000)
      const query = (await discover(connection.client, signal)).get(
        'query_tasks'
      )
      if (!query) throw new Error('query_tasks is unavailable')
      const args = queryArgs(lease, query.definition.inputSchema)
      if (!query.validate(args))
        throw new Error('Unsupported query_tasks schema')
      output = decoded(
        await invoke(connection.client, query.definition, args, signal)
      )
    } catch {
      // A read-only query can be retried after the backoff.
    } finally {
      database.update(id, (session) => finishPoll(session, lease, output))
      await connection?.close()
    }
  }
  const session = database.get(id)
  return session
    ? json({ tasks: taskList(session) })
    : json({ error: 'Session ended.' }, 401)
}
