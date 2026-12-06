import Chat from './chat'

export default async function Page({
  searchParams,
}: {
  searchParams: Promise<{ connection?: string }>
}) {
  const { connection } = await searchParams
  const error =
    connection === 'failed'
      ? 'Authorization was declined, expired, or invalid. Connect again to retry.'
      : connection === 'unavailable'
      ? 'Could not start authorization. Check the MCP and OAuth configuration.'
      : undefined
  return <Chat connectionError={error} />
}
