import assert from 'node:assert/strict'
import { test } from 'node:test'
import { openMcp, discover, invoke } from '../lib/mcp.ts'
import { SessionStore, type Session } from '../lib/store.ts'
import {
  decide,
  policy,
  proposal,
  record,
  schemaHash,
  validator,
  withTaskTraceId,
} from '../lib/tools.ts'
import {
  claimPoll,
  decoded,
  finishPoll,
  queryArgs,
  submitted,
} from '../lib/tasks.ts'

function session(): Session {
  return {
    expires: Date.now() + 600_000,
    credentials: {
      access: 'mock-access',
      resource: 'https://kling.ai/mcp/plugin',
      issuer: 'https://kling.ai/auth',
      tokenEndpoint: 'https://kling.ai/auth/token',
      redirectUri: 'http://localhost:3000/api/auth/callback',
      client: { id: 'test', method: 'none' },
    },
    tasks: [],
  }
}

test('official MCP transport discovers tools and only sends the stored paid input once', async (context) => {
  const calls: { name: string; arguments: Record<string, unknown> }[] = []
  let closed = false
  const connection = await openMcp(
    new URL('https://kling.ai/mcp/plugin'),
    'mock-access',
    () => {
      assert.fail('Unexpected unauthorized response')
    },
    async (_input, init) => {
      const headers = new Headers(init?.headers)
      assert.equal(headers.get('authorization'), 'Bearer mock-access')
      if (init?.method === 'DELETE') {
        closed = true
        return new Response(null, { status: 204 })
      }
      const message = JSON.parse(String(init?.body))
      if (message.method === 'notifications/initialized')
        return new Response(null, { status: 202 })
      let result
      if (message.method === 'initialize') {
        result = {
          protocolVersion: '2025-11-25',
          capabilities: { tools: {} },
          serverInfo: { name: 'test', version: '1' },
        }
      } else if (message.method === 'tools/list') {
        result = {
          tools: [
            {
              name: 'who_am_i',
              inputSchema: { type: 'object', additionalProperties: false },
            },
            {
              name: 'text_to_video',
              inputSchema: {
                type: 'object',
                properties: { prompt: { type: 'string' } },
                required: ['prompt'],
                additionalProperties: false,
              },
            },
            { name: 'hidden_tool', inputSchema: { type: 'object' } },
          ],
        }
      } else if (message.method === 'tools/call') {
        calls.push(message.params)
        result = {
          content: [],
          structuredContent: { generationId: 'job-1', status: 'pending' },
        }
      } else {
        throw new Error('Unexpected MCP request')
      }
      return Response.json(
        { jsonrpc: '2.0', id: message.id, result },
        {
          headers: { 'mcp-session-id': 'test-session' },
        }
      )
    }
  )
  const db = new SessionStore(':memory:', Buffer.alloc(32, 7))
  context.after(() => db.close())
  try {
    db.create('owner', session())
    db.create('other', session())
    const tools = await discover(connection.client)
    assert.deepEqual([...tools.keys()], ['who_am_i', 'text_to_video'])
    const free = tools.get('who_am_i')!
    assert.equal(policy(free.definition.name), 'free')
    assert.equal(free.validate({}), true)
    await invoke(connection.client, free.definition, {})
    assert.deepEqual(
      calls.map((call) => call.name),
      ['who_am_i']
    )

    const paid = tools.get('text_to_video')!
    const args = { prompt: 'original' }
    assert.equal(paid.validate(args), true)
    assert.equal(paid.validate({ prompt: 4 }), false)
    const hash = schemaHash(paid.definition.inputSchema)
    const id = db.update('owner', (value) =>
      proposal(value, paid.definition.name, args, hash)
    )!
    const rejected = db.update('owner', (value) =>
      proposal(value, paid.definition.name, args, hash)
    )!
    assert.equal(calls.length, 1)
    args.prompt = 'changed'
    assert.equal(
      db.update('other', (value) => decide(value, id, true)),
      undefined
    )
    assert.equal(
      db.update('owner', (value) => decide(value, rejected, false))?.state,
      'rejected'
    )
    assert.equal(
      db.update('owner', (value) => decide(value, rejected, true)),
      undefined
    )
    const approved = db.update('owner', (value) => decide(value, id, true))!
    assert.equal(
      db.update('owner', (value) => decide(value, id, true)),
      undefined
    )
    assert.equal(approved.schemaHash, hash)
    const result = await invoke(
      connection.client,
      paid.definition,
      approved.args
    )
    db.update('owner', (value) => submitted(value, id, decoded(result)))
    assert.equal(db.get('owner')?.tasks[0].generationId, 'job-1')
    assert.deepEqual(calls[1].arguments, { prompt: 'original' })
    assert.equal(calls.length, 2)
  } finally {
    await connection.close()
  }
  assert.equal(closed, true)
})

test('polling handles success and failure, retries transient errors, and excludes duplicates and terminal tasks', () => {
  const value = session()
  const start = 1_000
  const ids = ['one', 'two'].map((id) => {
    const task = proposal(value, 'text_to_video', {}, 'hash', start)
    assert.ok(decide(value, task, true, start))
    submitted(value, task, { generationId: id, status: 'pending' }, start)
    return task
  })
  assert.equal(claimPoll(value, 3999), undefined)
  const first = claimPoll(value, 4000)!
  const second = claimPoll(value, 4000)!
  assert.equal(first.id, ids[0])
  assert.equal(second.id, ids[1])
  assert.equal(claimPoll(value, 4000), undefined)
  finishPoll(value, second, { status: 'failed' }, 4100)
  assert.equal(value.tasks[1].state, 'failed')
  finishPoll(value, first, undefined, 4100)
  assert.equal(claimPoll(value, 14_099), undefined)
  const retry = claimPoll(value, 14_100)!
  finishPoll(value, first, { status: 'failed' }, 14_150)
  assert.equal(value.tasks[0].state, 'pending')
  finishPoll(
    value,
    retry,
    {
      status: 'succeed',
      works: [
        { url: 'https://media.example/file.mp4' },
        { url: 'javascript:alert(1)' },
      ],
    },
    14_200
  )
  assert.equal(value.tasks[0].state, 'succeeded')
  assert.deepEqual(value.tasks[0].media, [
    { url: 'https://media.example/file.mp4', kind: 'video' },
  ])
  assert.equal(claimPoll(value, 100_000), undefined)
})

test('preserves the approved trace ID for polling and supports earlier schemas without it', () => {
  const trace = {
    type: 'string',
    pattern:
      '^[a-f0-9]{8}-[a-f0-9]{4}-7[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
  }
  const generationSchema = {
    type: 'object',
    properties: { taskTraceId: trace },
    required: ['taskTraceId'],
    additionalProperties: false,
  }
  const args = record(withTaskTraceId({}, generationSchema))!
  assert.equal(validator(generationSchema)(args), true)
  assert.equal(withTaskTraceId(args, generationSchema), args)
  assert.notDeepEqual(withTaskTraceId({}, generationSchema), args)
  const value = session()
  const id = proposal(
    value,
    'text_to_video',
    args,
    schemaHash(generationSchema),
    1000
  )
  assert.deepEqual(decide(value, id, true, 1000)?.args, args)
  submitted(
    value,
    id,
    { generationId: 'test-image', status: 'submitted' },
    1000
  )
  const lease = claimPoll(value, 4000)!
  const oldSchema = {
    type: 'object',
    properties: { generationId: { type: 'string' } },
    required: ['generationId'],
    additionalProperties: false,
  }
  const liveSchema = {
    ...oldSchema,
    properties: { ...oldSchema.properties, taskTraceId: trace },
    required: [...oldSchema.required, 'taskTraceId'],
  }
  assert.deepEqual(queryArgs(lease, liveSchema), {
    generationId: 'test-image',
    ...args,
  })
  assert.equal(validator(liveSchema)(queryArgs(lease, liveSchema)), true)
  assert.deepEqual(queryArgs(lease, oldSchema), { generationId: 'test-image' })
  assert.equal(validator(oldSchema)(queryArgs(lease, oldSchema)), true)
})

test('gates Element mutations and records a synchronous success without polling', () => {
  for (const name of ['element_get', 'motion_library_list'])
    assert.equal(policy(name), 'free')
  const value = session()
  for (const name of ['element_create', 'element_update', 'element_delete']) {
    assert.equal(policy(name), 'paid')
    const id = proposal(value, name, { id: 'element-1' }, 'hash', 1000)
    assert.equal(value.tasks.at(-1)?.state, 'approval')
    assert.equal(decide(value, id, true, 1000)?.state, 'submitting')
    submitted(value, id, { success: true }, 1000)
    assert.equal(value.tasks.at(-1)?.state, 'succeeded')
  }
  assert.equal(claimPoll(value, 4000), undefined)
})
