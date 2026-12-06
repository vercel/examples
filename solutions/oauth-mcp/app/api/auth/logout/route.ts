import {
  json,
  redirectHome,
  sameOrigin,
  sessionId,
  setSession,
} from '../../../../lib/session'
import { store } from '../../../../lib/store'

export async function POST(request: Request) {
  if (!sameOrigin(request)) return json({ error: 'Invalid origin' }, 403)
  const id = await sessionId()
  if (id) store().delete(id)
  return setSession(redirectHome(), '', 0)
}
