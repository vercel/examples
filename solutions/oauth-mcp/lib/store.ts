import 'server-only'
import {
  createCipheriv,
  createDecipheriv,
  createHash,
  randomBytes,
} from 'node:crypto'
import { mkdirSync, openSync, closeSync, chmodSync } from 'node:fs'
import { dirname } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import type { Credentials, Flow } from './oauth.ts'

export const sessionLifetime = 24 * 60 * 60 * 1000
export const approvalLifetime = 10 * 60 * 1000
export const pollingLifetime = 30 * 60 * 1000
export type Media = { url: string; kind: 'video' | 'image' | 'unknown' }
export type Task = {
  id: string
  name: string
  args: Record<string, unknown>
  schemaHash: string
  state:
    | 'approval'
    | 'rejected'
    | 'submitting'
    | 'unknown'
    | 'pending'
    | 'processing'
    | 'succeeded'
    | 'failed'
    | 'timed-out'
  createdAt: number
  generationId?: string
  deadline?: number
  nextPoll?: number
  pollLease?: string
  failures?: number
  creditsConsumed?: number
  media?: Media[]
  detail?: string
}
export type Session = {
  expires: number
  flow?: Flow
  credentials?: Credentials
  refreshingUntil?: number
  tasks: Task[]
}

function storageId(id: string) {
  return createHash('sha256').update(id).digest('hex')
}

export class SessionStore {
  private db: DatabaseSync
  private key: Buffer

  constructor(path: string, key: Buffer) {
    if (key.length !== 32)
      throw new Error('Set SESSION_SECRET to 64 hex characters')
    this.key = key
    if (path !== ':memory:') {
      mkdirSync(dirname(path), { recursive: true, mode: 0o700 })
      closeSync(openSync(path, 'a', 0o600))
      chmodSync(path, 0o600)
    }
    this.db = new DatabaseSync(path)
    this.db.exec(`
      PRAGMA busy_timeout = 5000;
      CREATE TABLE IF NOT EXISTS sessions (
        id TEXT PRIMARY KEY,
        expires INTEGER NOT NULL,
        payload TEXT NOT NULL
      );
      CREATE INDEX IF NOT EXISTS sessions_expires ON sessions(expires);
    `)
  }

  private seal(id: string, session: Session) {
    const iv = randomBytes(12)
    const cipher = createCipheriv('aes-256-gcm', this.key, iv)
    cipher.setAAD(Buffer.from(id))
    return Buffer.concat([
      iv,
      cipher.update(JSON.stringify(session)),
      cipher.final(),
      cipher.getAuthTag(),
    ]).toString('base64url')
  }

  create(id: string, session: Session) {
    this.db.prepare('DELETE FROM sessions WHERE expires <= ?').run(Date.now())
    this.db
      .prepare('INSERT INTO sessions VALUES (?, ?, ?)')
      .run(storageId(id), session.expires, this.seal(id, session))
  }

  get(id: string): Session | undefined {
    const row = this.db
      .prepare('SELECT payload FROM sessions WHERE id = ? AND expires > ?')
      .get(storageId(id), Date.now())
    if (!row || typeof row.payload !== 'string') return
    const bytes = Buffer.from(row.payload, 'base64url')
    const decipher = createDecipheriv(
      'aes-256-gcm',
      this.key,
      bytes.subarray(0, 12)
    )
    decipher.setAAD(Buffer.from(id))
    decipher.setAuthTag(bytes.subarray(-16))
    return JSON.parse(
      Buffer.concat([
        decipher.update(bytes.subarray(12, -16)),
        decipher.final(),
      ]).toString()
    )
  }

  update<T>(id: string, change: (session: Session) => T): T | undefined {
    this.db.exec('BEGIN IMMEDIATE')
    try {
      const session = this.get(id)
      const before = session && JSON.stringify(session)
      const result = session && change(session)
      if (session && JSON.stringify(session) !== before) {
        this.db
          .prepare('UPDATE sessions SET expires = ?, payload = ? WHERE id = ?')
          .run(session.expires, this.seal(id, session), storageId(id))
      }
      this.db.exec('COMMIT')
      return result
    } catch (error) {
      this.db.exec('ROLLBACK')
      throw error
    }
  }

  delete(id: string) {
    this.db.prepare('DELETE FROM sessions WHERE id = ?').run(storageId(id))
  }

  close() {
    this.db.close()
  }
}

let instance: SessionStore | undefined
export function store() {
  return (instance ??= new SessionStore(
    process.env.SESSION_DB_PATH ?? '.data/sessions.sqlite',
    Buffer.from(process.env.SESSION_SECRET ?? '', 'hex')
  ))
}
