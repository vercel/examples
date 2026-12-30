import { callbackCode, exchangeCode, nonce } from '../../../../lib/oauth'
import { redirectHome, sessionId, setSession } from '../../../../lib/session'
import { store, sessionLifetime } from '../../../../lib/store'

export async function GET(request: Request) {
  try {
    const id = await sessionId()
    if (!id) return redirectHome('failed')
    const params = new URL(request.url).searchParams
    const database = store()
    const claim = database.update(id, (session) => {
      if (!session.flow) throw new Error('No pending authorization')
      const code = callbackCode(params, session.flow)
      const flow = session.flow
      session.flow = undefined
      return { flow, code }
    })
    if (!claim) return redirectHome('failed')

    const credentials = await exchangeCode(claim.flow, claim.code)
    // A concurrent disconnect or replacement login invalidates this callback.
    const rotated = database.update(id, (session) => {
      session.expires = 0
      return true
    })
    if (!rotated) return redirectHome('failed')
    database.delete(id)
    const newId = nonce()
    database.create(newId, {
      credentials,
      tasks: [],
      expires: Date.now() + sessionLifetime,
    })
    return setSession(redirectHome(), newId)
  } catch {
    return redirectHome('failed')
  }
}
