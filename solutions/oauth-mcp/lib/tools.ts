import 'server-only'
import { createHash, randomBytes } from 'node:crypto'
import Ajv, { type AnySchema } from 'ajv'
import Ajv2019 from 'ajv/dist/2019.js'
import Ajv2020 from 'ajv/dist/2020.js'
import addFormats from 'ajv-formats'
import { nonce } from './oauth.ts'
import { approvalLifetime, type Session, type Task } from './store.ts'

const free = new Set([
  'who_am_i',
  'query_membership_and_credits',
  'element_list',
  'element_get',
  'motion_library_list',
  'query_tasks',
])
const paid = new Set([
  'text_to_image',
  'image_to_image',
  'text_to_video',
  'image_to_video',
  'omni_ref_video',
  'motion_control',
  'element_create',
  'element_update',
  'element_delete',
])

export function policy(name: string) {
  if (free.has(name)) return 'free'
  if (paid.has(name)) return 'paid'
}

export function record(value: unknown): Record<string, unknown> | undefined {
  return value && typeof value === 'object' && !Array.isArray(value)
    ? (value as Record<string, unknown>)
    : undefined
}

export function declaresTraceId(schema: Record<string, unknown>) {
  return Object.hasOwn(record(schema.properties) ?? {}, 'taskTraceId')
}

export function withTaskTraceId(
  input: unknown,
  schema: Record<string, unknown>
) {
  const args = record(input)
  if (!args || args.taskTraceId !== undefined || !declaresTraceId(schema))
    return input
  // UUIDv7 stores a 48-bit timestamp, version, and variant ahead of random bits.
  const bytes = randomBytes(16)
  bytes.writeUIntBE(Date.now(), 0, 6)
  bytes[6] = (bytes[6] & 0x0f) | 0x70
  bytes[8] = (bytes[8] & 0x3f) | 0x80
  const hex = bytes.toString('hex')
  const taskTraceId = [
    hex.slice(0, 8),
    hex.slice(8, 12),
    hex.slice(12, 16),
    hex.slice(16, 20),
    hex.slice(20),
  ].join('-')
  return { ...args, taskTraceId }
}

export function validator(schema: Record<string, unknown>) {
  if (
    schema.type !== 'object' ||
    schema.$async === true ||
    JSON.stringify(schema).length > 100_000
  ) {
    throw new Error('Unsupported tool schema')
  }
  const options = { strict: false, ownProperties: true }
  const dialect = schema.$schema
  const ajv =
    dialect === 'https://json-schema.org/draft/2020-12/schema'
      ? new Ajv2020(options)
      : dialect === 'https://json-schema.org/draft/2019-09/schema'
      ? new Ajv2019(options)
      : new Ajv(options)
  addFormats(ajv, { mode: 'fast' })
  const validate = ajv.compile(schema as AnySchema)
  return (input: unknown): input is Record<string, unknown> =>
    !!record(input) &&
    JSON.stringify(input).length <= 24_000 &&
    validate(input) === true
}

export function schemaHash(schema: Record<string, unknown>) {
  return createHash('sha256')
    .update(
      JSON.stringify(schema, (_, value: unknown) => {
        const object = record(value)
        return object
          ? Object.fromEntries(
              Object.keys(object)
                .sort()
                .map((key) => [key, object[key]])
            )
          : value
      })
    )
    .digest('hex')
}

export function proposal(
  session: Session,
  name: string,
  args: Record<string, unknown>,
  hash: string,
  now = Date.now()
) {
  if (!session.credentials || policy(name) !== 'paid')
    throw new Error('Invalid proposal')
  if (session.tasks.length >= 50) throw new Error('Session task limit reached')
  const task: Task = {
    id: nonce(),
    name,
    args: structuredClone(args),
    schemaHash: hash,
    state: 'approval',
    createdAt: now,
  }
  session.tasks.push(task)
  return task.id
}

export function decide(
  session: Session,
  id: string,
  approve: boolean,
  now = Date.now()
) {
  const task = session.tasks.find((item) => item.id === id)
  if (!task || task.state !== 'approval' || policy(task.name) !== 'paid') return
  if (now >= task.createdAt + approvalLifetime) {
    task.state = 'rejected'
    task.detail = 'Approval expired.'
    return
  }
  task.state = approve ? 'submitting' : 'rejected'
  if (approve) task.deadline = now + 120_000
  return structuredClone(task)
}
