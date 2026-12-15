import assert from 'node:assert/strict'
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js'
import { fileURLToPath } from 'node:url'

const command = process.env.JUMPMASTER_TEST_COMMAND || fileURLToPath(new URL('../dist/jumpmaster-mcp', import.meta.url))
const client = new Client({ name: 'jumpmaster-local-check', version: '1' })
const transport = new StdioClientTransport({ command, args: [] })
async function check(name, args = {}) {
  const result = await client.callTool({ name: 'jumpmaster_' + name, arguments: args })
  console.log(name, result.content[0].text)
  assert.ok(!result.isError)
  return result.structuredContent
}
try {
  await client.connect(transport)
  const { tools } = await client.listTools()
  console.log('Discovered', tools.map(t => t.name).join(', '))
  assert.equal(tools.length, 10)
  const { state } = await check('status')
  assert.equal(state.installed, true)
  if (process.argv.includes('--live')) {
    const code = 'MAPLE ' + Math.floor(2000 + Math.random() * 7000)
    const initial = await check('run', {
      instruction: 'Text-only integration test. Display exactly ' + code + ' as a text reply in Skydive. Take no other action.',
      wait_seconds: 0
    })
    assert.equal(initial.outcome, 'submitted')
    const reply = await check('wait', { run_id: initial.run_id, wait_seconds: 45 })
    assert.ok(reply.outcome === 'idle' || (reply.outcome === 'ended' && reply.task?.state === 'done'))
    assert.ok(reply.new_overlay_text.some(line => line.includes(code)), 'Expected reply code in new OCR output')
  }
} finally {
  await client.close()
}
