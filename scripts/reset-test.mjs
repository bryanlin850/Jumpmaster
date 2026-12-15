import assert from 'node:assert/strict'
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js'
import { fileURLToPath } from 'node:url'

// Only the explicit --restart flag can bring up a real approval dialog.
// This test never supplies approval, enters credentials or presses a button.
const command = process.env.JUMPMASTER_TEST_COMMAND || fileURLToPath(new URL('../native/jumpmaster-mcp', import.meta.url))
const client = new Client({ name: 'jumpmaster-reset-check', version: '1' })
const call = (action, args = {}) => client.callTool({ name: 'jumpmaster_' + action, arguments: args })
const code = result => result.isError && JSON.parse(result.content[0].text).code
try {
  await client.connect(new StdioClientTransport({ command, args: [], cwd: '/' }))
  const status = (await call('status')).structuredContent
  assert.equal(status.reservation.status, 'free')
  assert.equal(status.state.activity, 'idle')
  assert.ok(!status.state.locked && !status.state.hasDraft && status.state.composer === 'text')
  const missing = await call('reset', { action: 'stop_orphan' })
  assert.equal(code(missing), 'no_orphan')
  const invalid = await call('reset', { action: 'restart_idle', approved: true })
  assert.equal(invalid.isError, true)
  console.log('Refused a nonexistent orphan and an approval parameter.')
  if (process.argv.includes('--restart')) {
    const before = await call('read')
    assert.equal(before.structuredContent?.overlays.length, 0, 'Preserve existing overlays.')
    const result = await call('reset', { action: 'restart_idle' })
    if (result.isError) {
      assert.equal(code(result), 'approval_required', result.content[0].text)
      console.log('No approval received. No restart performed.')
    } else {
      assert.equal(result.structuredContent.outcome, 'restarted')
      console.log('The approved restart completed.')
    }
    const after = (await call('status')).structuredContent
    assert.equal(after.reservation.status, 'free')
    assert.ok(after.state.running && !after.state.hasDraft)
  }
} finally {
  await client.close()
}
