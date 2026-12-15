import assert from 'node:assert/strict'
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js'
import { fileURLToPath } from 'node:url'
import { setTimeout as sleep } from 'node:timers/promises'
import { randomUUID } from 'node:crypto'

// Only stop a task while the monitor identifies this test's own pending request.
const command = process.env.JUMPMASTER_TEST_COMMAND || fileURLToPath(new URL('../dist/preview/jumpmaster-mcp', import.meta.url))
const client = new Client({ name: 'jumpmaster-interruption-check', version: '1' })
async function check(name, args = {}) {
  const result = await client.callTool({ name: 'jumpmaster_' + name, arguments: args })
  assert.ok(!result.isError, result.content[0].text)
  return result.structuredContent
}
try {
  await client.connect(new StdioClientTransport({ command, args: [] }))
  const initial = await check('status')
  assert.equal(initial.task_monitor, 'available')
  assert.equal(initial.state.activity, 'idle')
  assert.equal(initial.state.hasDraft, false)
  const start = await check('run', {
    instruction: 'Text-only interruption test ' + randomUUID().slice(0, 8) +
      '. Wait 12 seconds without interacting with any app, then display FINISHED in Skydive. Do nothing else.',
    wait_seconds: 0
  })
  const waiting = await check('wait', { run_id: start.run_id, wait_seconds: 1 })
  assert.equal(waiting.outcome, 'timeout')
  const { state, task } = await check('status', { run_id: start.run_id })
  assert.ok(task && task.id === waiting.task?.id && !task.newer_task && task.state === 'pending')
  assert.ok(!state.hasDraft && state.activity === 'working')
  const response = await check('stop', { run_id: start.run_id })
  assert.equal(response.outcome, 'stop_checked')
  assert.equal((await check('wait', { run_id: start.run_id, wait_seconds: 1 })).outcome, 'stop_requested')
  let final = await check('status', { run_id: start.run_id })
  for (let i = 0; i < 15 && final.task?.state !== 'done'; i++) {
    await sleep(200)
    final = await check('status', { run_id: start.run_id })
  }
  console.log('After stop', final.state.activity, final.task)
  assert.ok(final.state.activity !== 'working' && final.task?.id === task.id && final.task.state === 'done')
} finally {
  await client.close()
}
