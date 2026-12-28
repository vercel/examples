import { timingSafeEqual } from 'node:crypto'
import { isDeepStrictEqual as same } from 'node:util'
import { Jobs } from '@primitivesystemsdev/sdk'

// A fixed control for the operator's 10,000-month TypeScript forecast.
// No request parameters, local files, polling loop or shared mutable state.
function forecast() {
  let seed = 2026
  let stockouts = 0
  let totalShortfall = 0
  for (let month = 0; month < 10000; month++) {
    let demand = 0
    for (let day = 0; day < 30; day++) {
      seed = (seed * 48271) % 2147483647
      demand += Math.floor((seed * 21) / 2147483647)
    }
    if (demand > 350) stockouts++
    totalShortfall += Math.max(demand - 350, 0)
  }
  return { trials: 10000, stockouts, totalShortfall }
}

const expected = forecast()

function reply(status: number, body: object) {
  return Response.json(body, {
    status,
    headers: { 'Cache-Control': 'private, no-store' },
  })
}

export default {
  async fetch(request: Request) {
    if (request.method !== 'GET') return reply(405, { status: 'unsupported' })
    if (new URL(request.url).search)
      return reply(400, { status: 'no parameters' })

    const auth = request.headers.get('authorization')
    if (auth === null)
      return reply(200, { source: 'local control', result: expected })

    // Only one operator. Never accept a run ID, project key or origin from the caller.
    const token = process.env.FORECAST_OWNER_TOKEN
    const apiKey = process.env.FORECAST_READ_KEY
    const record = process.env.FORECAST_RECEIPT
    if (
      !token ||
      !apiKey ||
      !record ||
      token === apiKey ||
      !/^[a-f0-9]{64}$/.test(token) ||
      !/^Bearer [a-f0-9]{64}$/.test(auth) ||
      !timingSafeEqual(Buffer.from(auth.slice(7)), Buffer.from(token))
    ) {
      return reply(404, { status: 'missing' })
    }

    try {
      const { workspaceId, projectId, versionId, runId } = JSON.parse(record)
      if (
        ![workspaceId, projectId, versionId, runId].every(
          (id) => typeof id === 'string'
        ) ||
        !/^ws_[a-f0-9]{32}$/.test(workspaceId) ||
        !/^prj_[a-f0-9]{32}$/.test(projectId) ||
        !/^ver_[a-f0-9]{32}$/.test(versionId) ||
        !/^run_[a-f0-9]{32}$/.test(runId)
      )
        throw Error()
      const jobs = new Jobs({
        baseUrl: 'https://primitivesystems.dev',
        apiKey,
        retries: 0,
        timeoutMs: 3000,
      })
      const me = await jobs.me()
      if (
        me.workspaceId !== workspaceId ||
        me.projectId !== projectId ||
        me.environment !== 'development' ||
        me.backend !== 'aws' ||
        !same(me.scopes, ['read']) ||
        !(me.expiresAt === null || Date.parse(me.expiresAt) > Date.now())
      )
        throw Error()

      const { run, verify } = await jobs.runs.snapshot(runId)
      if (
        run.id !== runId ||
        run.job !== 'measure' ||
        run.versionId !== versionId ||
        run.lineage !== null
      )
        throw Error()
      if (
        ['queued', 'starting', 'running', 'retry_wait'].includes(run.status)
      ) {
        return reply(202, { status: 'pending' })
      }
      if (
        run.status !== 'succeeded' ||
        run.error !== null ||
        run.artifacts.length ||
        run.attempts.length !== 1 ||
        !run.attempts[0].launched ||
        run.attempts[0].status !== 'succeeded' ||
        !same(run.output, expected)
      )
        throw Error()
      const evidence = await verify()
      if (
        !evidence.platformVerified ||
        evidence.backend !== me.backend ||
        !same(evidence.attempts, run.attempts) ||
        !(Date.parse(run.contentExpiresAt ?? '') > Date.now())
      )
        throw Error()

      // Only return the fixed local values. Never pass through a service response.
      return reply(200, { source: 'verified run', result: expected })
    } catch {
      return reply(502, { status: 'unconfirmed' })
    }
  },
}
