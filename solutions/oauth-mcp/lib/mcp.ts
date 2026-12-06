import 'server-only'
import { createMCPClient, type MCPClient, type MCPTransport } from '@ai-sdk/mcp'
import { StreamableHTTPClientTransport } from '@modelcontextprotocol/sdk/client/streamableHttp.js'
import { policy, validator } from './tools.ts'

export async function openMcp(
  endpoint: URL,
  access: string,
  onUnauthorized: () => void,
  fetcher = fetch
) {
  let unauthorized = false
  const transport = new StreamableHTTPClientTransport(endpoint, {
    requestInit: { headers: { Authorization: 'Bearer ' + access } },
    reconnectionOptions: {
      maxRetries: 0,
      initialReconnectionDelay: 1000,
      maxReconnectionDelay: 1000,
      reconnectionDelayGrowFactor: 1,
    },
    fetch: async (input, init) => {
      if (new URL(input).href !== endpoint.href) {
        throw new Error('Unexpected MCP destination')
      }
      const timeout = AbortSignal.timeout(15_000)
      const response = await fetcher(input, {
        ...init,
        redirect: 'error',
        cache: 'no-store',
        signal: init?.signal
          ? AbortSignal.any([init.signal, timeout])
          : timeout,
      })
      if (response.status === 401) {
        unauthorized = true
        onUnauthorized()
      }
      return response
    },
  })

  async function finish(client?: MCPClient) {
    try {
      if (transport.sessionId && !unauthorized)
        await transport.terminateSession()
    } catch {
      // Servers can decline session termination. Always release the local transport.
    } finally {
      await (client ? client.close() : transport.close()).catch(() => undefined)
    }
  }

  try {
    // Both SDKs speak JSON-RPC. The assignment checks transport compatibility.
    const compatible: MCPTransport = transport
    const client = await createMCPClient({ transport: compatible })
    let closing: Promise<void> | undefined
    return { client, close: () => (closing ??= finish(client)) }
  } catch (error) {
    await finish()
    throw error
  }
}

export async function discover(client: MCPClient, signal?: AbortSignal) {
  let cursor: string | undefined
  const seen = new Set<string>()
  const tools = new Map<
    string,
    {
      definition: Awaited<ReturnType<MCPClient['listTools']>>['tools'][number]
      validate: ReturnType<typeof validator>
    }
  >()
  for (let page = 0; page < 10; page++) {
    const result = await client.listTools({
      params: { cursor },
      options: { signal },
    })
    for (const definition of result.tools) {
      if (!policy(definition.name)) continue
      if (tools.has(definition.name)) throw new Error('Duplicate MCP tool')
      try {
        tools.set(definition.name, {
          definition,
          validate: validator(definition.inputSchema),
        })
      } catch {
        // An unsupported schema cannot be used to validate this tool.
      }
    }
    cursor = result.nextCursor
    if (!cursor) return tools
    if (seen.has(cursor)) break
    seen.add(cursor)
  }
  throw new Error('Invalid MCP tool pagination')
}

export async function invoke(
  client: MCPClient,
  definition: Awaited<ReturnType<MCPClient['listTools']>>['tools'][number],
  args: Record<string, unknown>,
  signal?: AbortSignal
) {
  const tool = client.toolsFromDefinitions({ tools: [definition] })[
    definition.name
  ]
  return tool.execute(args, {
    toolCallId: definition.name,
    messages: [],
    abortSignal: signal,
  })
}
