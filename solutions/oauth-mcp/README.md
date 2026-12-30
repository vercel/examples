# Next.js OAuth 2.1 Streamable HTTP MCP client

Connect a Kling Global account to an App Router chat. The Vercel AI SDK streams responses and discovers the remote tools over the official MCP SDK's Streamable HTTP transport. The example runs free account and status queries directly and asks the user to confirm each paid generation.

This example uses [Kling's global MCP endpoint](https://kling.ai/mcp/plugin) and its [published tool contract](https://github.com/klingai-dev/chatgpt-plugin/blob/main/plugins/Kling%20AI/skills/kling-ai/references/mcp-contract.md). Actual generation requires an authorized Kling Global account with the appropriate permissions, model access, and credits.

## Run locally

Use Node.js 22.13 or later in the 22.x release line and pnpm 9.13.0. From this directory:

```sh
pnpm install --frozen-lockfile
cp .env.example .env.local
openssl rand -hex 32
```

Set `SESSION_SECRET` in `.env.local` to the generated value and set `AI_GATEWAY_API_KEY` to your Vercel AI Gateway key. Then run:

```sh
pnpm dev
```

Open <http://localhost:3000>, select **Connect Kling**, and consent on Kling's authorization page. Start with “Which models can my account use?” or “How many credits do I have?” To try a paid flow, describe an image or video and review the resulting approval card. Rejecting closes that proposal without submitting it.

| Variable             | Purpose                                                                                                                                                          |
| -------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `APP_BASE_URL`       | Canonical app origin. Defaults to `http://localhost:3000`. Use HTTPS for a hosted instance.                                                                      |
| `MCP_SERVER_URL`     | Trusted Streamable HTTP MCP endpoint. Defaults to `https://kling.ai/mcp/plugin`. Another endpoint needs compatible tool names and response semantics.            |
| `MCP_OAUTH_ORIGINS`  | Optional comma-separated origins for a trusted external issuer or metadata, registration, authorization, and token endpoints. The MCP origin is already trusted. |
| `MCP_CLIENT_ID`      | Optional pre-registered public client ID with token endpoint authentication method `none`. Set it for providers without Dynamic Client Registration.             |
| `SESSION_SECRET`     | Required 32-byte hex key for encrypting server-side SQLite session records. Persist this key across restarts.                                                    |
| `SESSION_DB_PATH`    | Writable SQLite file on persistent disk. Defaults to `.data/sessions.sqlite`.                                                                                    |
| `AI_GATEWAY_API_KEY` | Key for the AI SDK's default provider, Vercel AI Gateway. Local runs need a key.                                                                                 |
| `AI_MODEL`           | Tool-capable AI Gateway model ID. Defaults to `openai/gpt-4.1-mini`.                                                                                             |

The callback is exactly `${APP_BASE_URL}/api/auth/callback`. The app registers that URI using Dynamic Client Registration. The default Kling metadata advertises `generation.create`, `generation.read`, and `account.credit.read`. If using a pre-registered client, configure the same URI and enable Authorization Code with S256 PKCE. Keep the browser origin, `APP_BASE_URL` and callback origin consistent.

## Request flow

```mermaid
sequenceDiagram
    participant Browser
    participant App as Next.js
    participant DB as Encrypted SQLite session
    participant Kling as Kling MCP and OAuth
    participant Gateway as AI Gateway
    Browser->>App: Connect
    App->>Kling: Read MCP challenge and OAuth metadata, register client
    App->>DB: Save state and PKCE verifier
    App-->>Browser: Redirect to authorization
    Browser->>Kling: Sign in and consent
    Browser->>App: Authorization code and state
    App->>DB: Validate and consume OAuth state
    App->>Kling: Exchange code and verifier
    App->>DB: Store tokens in a rotated session
    Browser->>App: Send chat message
    App->>Kling: Initialize Streamable HTTP and discover tools
    App->>Gateway: Stream assistant and tool calls
    App->>DB: Store exact paid tool proposal
    App-->>Browser: Stream response and surface approval card
    Browser->>App: Approve a specific proposal
    App->>DB: Atomically claim the decision
    App->>Kling: Run the validated, stored paid tool once
    App->>DB: Save generation ID
    loop Until terminal status or tracking deadline
        Browser->>App: Request polling tick
        App->>DB: Claim due task lease
        App->>Kling: query_tasks(generationId, taskTraceId)
        App-->>Browser: Task status and returned media
    end
```

### Tools and approval

| When available        | Tools                                                                                                                                                          |
| --------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Run directly          | `who_am_i`, `query_membership_and_credits`, `element_list`, `element_get`, `motion_library_list`, `query_tasks`                                                |
| Confirm before submit | `text_to_image`, `image_to_image`, `text_to_video`, `image_to_video`, `omni_ref_video`, `motion_control`, `element_create`, `element_update`, `element_delete` |

The app intersects its allowlist with the live tool list and compiles each discovered input schema. AI SDK uses the MCP adapter for model tool schemas and invocation. Each bounded chat, approval, or polling request owns its MCP connection and closes it after use.

The model's paid or mutating tool call creates a ten-minute proposal. Its output is an approval identifier, and the app streams that status back to the chat. The React card reads the server-owned proposal and displays the exact JSON payload. The decision endpoint accepts only the proposal identifier and approve/reject decision. A SQLite transaction binds the decision to the session and consumes it once. The server retrieves the live schema again, verifies its fingerprint, and revalidates the saved payload before submission. It never resends a paid call after an ambiguous result.

Kling's documented MCP contract exposes a credit balance and can report `creditsConsumed` after submission. The example displays the reported usage when available. The approval card explains the potential charge or account change and shows when a verified preflight quote is unavailable. Deletion has its own explicit confirmation.

### Polling and media

The app stores the validated `generationId` with the request. It also carries the original `taskTraceId` from the approved submission into `query_tasks` when the discovered schema declares it. The browser drives polling while the page is open. The server claims at most one due generation per tick using a renewable lease, passes the identifier through the discovered `query_tasks` input validator, and waits at least five seconds between successful queries. It backs off up to 30 seconds on temporary failures, and stops at a terminal state or after 30 minutes. Refreshing the same browser session restores pending approvals and tracked tasks. Chat history stays in the open tab and the model receives the latest text turns and recent server-owned task states.

Successful jobs use the returned `works[].url` values. The browser loads HTTPS video URLs with native controls and image URLs as images. A direct link is available if playback fails or the media type is unknown. Kling reports a 24-hour lifetime for signed output URLs. Rejecting a proposal prevents submission. Kling's documented MCP tool set provides no generation cancellation action, so a submitted job can continue after leaving the page or disconnecting.

## Security and deployment

- The browser receives an opaque, HttpOnly, SameSite=Lax cookie. HTTPS enables the Secure flag and `__Host-` prefix. Tokens, client secrets, PKCE state, exact proposed arguments and signed result URLs are encrypted at rest using AES-256-GCM. Database keys are hashes of the browser session identifier.
- Login uses S256, a one-time OAuth state, strict callback parameter validation, and a server-configured redirect URI. Auth and MCP HTTP requests disallow redirects and verify destination origins. Configure only trusted providers. State-changing routes require a same-origin request.
- Expiring credentials are refreshed server-side when supported. An upstream 401 invalidates the cached access token and the next connection attempt can refresh it. Disconnect discards local credentials and tracked work. It leaves provider-side consent and previously submitted jobs in Kling.
- Run the production build with `pnpm build` and `pnpm start` on a Node host with persistent storage. This implementation uses single-host SQLite. A multi-host or ephemeral serverless deployment needs a shared store with atomic updates and expiring leases. For public use, put the example behind app access controls and apply model usage limits.
- Configure reverse-proxy and hosting access logs to redact the authorization callback query string. The Next.js development logging configuration excludes that route. Model requests can include chat text and read-only MCP outputs, while the browser receives the media URLs needed for playback.

## Troubleshooting

| Symptom                                | What to check                                                                                                                                                                                                                                     |
| -------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Authorization cannot start             | Check `MCP_SERVER_URL`, trusted OAuth origins, and S256/DCR support. For a manually registered public client, confirm the callback URI and client ID.                                                                                             |
| Callback fails                         | Confirm the URI matches `APP_BASE_URL` exactly, consent was granted, and the same browser retained the cookie. Start a fresh login.                                                                                                               |
| A tool is missing                      | Kling returns tools and model capabilities per account. Check the connection and ask the assistant what the account supports. Image-reference workflows require references that satisfy the live tool schema. The example has no local upload UI. |
| Chat fails                             | Check the AI Gateway key and tool-calling support for `AI_MODEL`. If Kling credentials are invalid, reconnect.                                                                                                                                    |
| Submission outcome is unknown          | Check the Kling account before creating a new proposal. A lost response may leave the job running or billed.                                                                                                                                      |
| Tracking stops or media is unavailable | Check Kling for the job outcome. Tracking requires a compatible `query_tasks` schema, and signed URLs may expire.                                                                                                                                 |

## Validation

```sh
pnpm format:check
pnpm lint
pnpm type-check
pnpm test
pnpm build
```

Tests mock OAuth and Streamable HTTP MCP responses. They require neither a Kling account nor an AI Gateway key. A live smoke test requires both services. Connect, run a free account query, reject a paid proposal, and approve a fresh one only if you intend to spend credits.
