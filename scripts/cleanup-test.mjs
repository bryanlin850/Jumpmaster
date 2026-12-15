import assert from 'node:assert/strict'
import { randomInt } from 'node:crypto'
import { setTimeout as sleep } from 'node:timers/promises'
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js'
import { fileURLToPath } from 'node:url'

const cli = process.env.JUMPMASTER_TEST_COMMAND || fileURLToPath(new URL('../native/jumpmaster-mcp', import.meta.url))
const options = process.env.JUMPMASTER_TEST_CLAUDE === '1'
  ? { command: '/Applications/Claude.app/Contents/Helpers/disclaimer', args: ['--pgroup', '--', cli] }
  : { command: cli, args: [] }
const client = new Client({ name: 'jumpmaster-cleanup-test', version: '1' })
const tool = (action, args = {}) => client.callTool({ name: 'jumpmaster_' + action, arguments: args })
async function call(action, args) {
  const reply = await tool(action, args)
  assert.ok(!reply.isError, reply.isError ? reply.content[0].text : '')
  return reply.structuredContent
}
async function read() {
  return (await call('read')).overlays.flatMap(o => o.messages)
}
const lines = items => items.flatMap(m => m.lines).sort()
const same = (a, b) => JSON.stringify(lines(a)) === JSON.stringify(lines(b))
try {
  await client.connect(new StdioClientTransport({ ...options, cwd: '/' }))
  assert.equal((await client.listTools()).tools.length, 10)
  const { state } = await call('status')
  assert.ok(state.screenRecording && state.accessibility && !state.locked && !state.hasDraft)
  assert.equal(state.activity, 'idle')
  const before = await read()
  const text = 'MAPLE ' + randomInt(2000, 9000)
  assert.ok(!lines(before).includes(text))
  const result = await call('run', {
    instruction: 'Text-only test. Add a separate on-screen reply that says exactly ' + text +
      '. Leave all other drawings intact. Do nothing else.', wait_seconds: 40
  })
  assert.ok(['idle', 'ended'].includes(result.outcome))
  const visible = await read()
  const matches = visible.filter(m => m.lines.length === 1 && m.lines[0] === text)
  assert.equal(matches.length, 1, 'No unique standalone test reply. Nothing will be dismissed.')
  const [selected] = matches
  const others = visible.filter(m => m !== selected)
  assert.ok(same(before, others), 'Other text changed. Nothing will be dismissed.')
  const args = { message_id: selected.message_id }
  console.log('Matched the unique new reply alongside', others.length, 'existing messages.')
  const result2 = await call('dismiss', args)
  assert.equal(result2.outcome, 'dismissed')
  assert.ok(same(others, await read()))
  const stale = await tool('dismiss', args)
  assert.equal(stale.isError, true)
  assert.equal(JSON.parse(stale.content[0].text).code, 'stale_message')
  console.log('Selected reply dismissed, others retained, stale ID refused.')
  assert.equal((await call('hide')).outcome, 'hidden')
  await sleep(550)
  assert.equal((await read()).length, 0)
  assert.equal((await call('hide')).outcome, 'already_hidden')
  assert.equal((await call('open')).state.composer, 'text')
  await sleep(650)
  assert.ok(same(others, await read()))
  console.log('Hide was repeatable. Only the other replies returned on reopen.')
} finally {
  await client.close()
}
