import { json, sessionId } from '../../../lib/session'
import { store } from '../../../lib/store'
import { resourceUrl } from '../../../lib/oauth'

export async function GET() {
  const id = await sessionId()
  const credentials = id ? store().get(id)?.credentials : undefined
  return json({
    connected:
      !!credentials &&
      new URL(credentials.resource).href === resourceUrl().href &&
      (!!credentials.refresh ||
        credentials.expiresAt === undefined ||
        credentials.expiresAt > Date.now()),
  })
}
