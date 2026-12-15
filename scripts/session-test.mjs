import assert from 'node:assert/strict'
import { randomInt, randomUUID } from 'node:crypto'
import { existsSync } from 'node:fs'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'
import { fileURLToPath } from 'node:url'
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js'
import { Helper } from '../src/session.mjs'

const path = p => fileURLToPath(new URL('../' + p, import.meta.url))
const claude = '/Applications/Claude.app/Contents/Helpers/disclaimer'
const extension = join(homedir(), 'Library/Application Support/Claude/Claude Extensions/local.mcpb.jumpmaster-local-build.jumpmaster-mcp/jumpmaster-mcp')
const native = { command: path('native/jumpmaster-mcp'), args: [] }
const launch = existsSync(claude) && existsSync(extension)
  ? { command: claude, args: ['--pgroup', '--', extension] } : native
const clients = []
async function connect(options) {
  const client = new Client({ name: 'jumpmaster-session-test', version: '1' })
  clients.push(client)
  await client.connect(new StdioClientTransport({ ...options, cwd: '/' }))
  assert.match(client.getServerVersion().version, /^1\.4\./)
  return client
}
const call = (client, action, args = {}) => client.callTool({ name: 'jumpmaster_' + action, arguments: args })
async function success(client, action, args) {
  const result = await call(client, action, args)
  assert.ok(!result.isError, result.isError && result.content[0].text)
  return result.structuredContent
}
async function blocked(client, action, args) {
  const result = await call(client, action, args)
  assert.equal(result.isError, true, action + ' unexpectedly accepted')
  assert.equal(JSON.parse(result.content[0].text).code, 'busy', action)
}
async function available(client) {
  for (let i = 0; i < 180; i++) {
    const result = await call(client, 'status')
    if (!result.isError) {
      if (result.structuredContent.state.activity !== 'unknown') return result.structuredContent.state
      await sleep(300)
      continue
    }
    assert.equal(JSON.parse(result.content[0].text).code, 'busy')
    await sleep(300)
  }
  assert.fail('Session did not become available')
}

try {
  const peers = await Promise.all([launch, native, { command: path('dist/jumpmaster-mcp'), args: [] },
    { command: path('dist/preview/jumpmaster-mcp'), args: [] }].map(connect))
  const holder = new Helper(path('dist/jumpmaster-bridge'))
  await holder.acquire()
  try {
    await Promise.all(peers.map(async client => {
      await blocked(client, 'status')
      await blocked(client, 'read')
      await client.ping()
    }))
  } finally {
    await holder.close(true)
  }
  for (const peer of peers) await success(peer, 'status')
  console.log('All four connections refused competing access, stayed connected and recovered.')
  if (process.argv.includes('--live')) {
    const owner = peers[Number(process.env.JUMPMASTER_TEST_OWNER ?? 0)]
    const others = peers.filter(client => client !== owner)
    const waitForFocus = process.argv.includes('--await-focus')
    for (let i = 0; ; i++) {
      const { state } = await success(owner, 'status')
      assert.ok(state.screenRecording && !state.hasDraft && !state.locked && state.accessibility)
      if (state.activity === 'idle' && (state.focused || !waitForFocus)) break
      if (!['idle', 'unknown'].includes(state.activity)) throw Error('Skydive is in use.')
      if (i >= (waitForFocus ? 240 : 8)) throw Error('No idle text composer detected.')
      await sleep(350)
    }
    const code = 'MAPLE ' + randomInt(2000, 9000)
    const { run_id } = await success(owner, 'run', {
      instruction: 'Text-only test. Wait quietly for 9 seconds, then add a separate Skydive text reply saying exactly ' +
        code + '. Keep all other drawings intact. Do not interact with apps or take any other action.', wait_seconds: 0
    })
    assert.ok(run_id)
    await blocked(owner, 'read')
    await blocked(owner, 'stop', { run_id: randomUUID() })
    await blocked(owner, 'run', { instruction: 'Text-only test. Take no action.', wait_seconds: 0 })
    await Promise.all(others.map(async client => {
      await blocked(client, 'status')
      await blocked(client, 'read', { run_id })
      await blocked(client, 'wait', { run_id, wait_seconds: 1 })
      await blocked(client, 'run', { instruction: 'Text-only test. Take no action.', wait_seconds: 0 })
    }))
    const wait = await success(owner, 'wait', { run_id, wait_seconds: 1 })
    assert.equal(wait.outcome, 'timeout')
    const current = await success(owner, 'status', { run_id })
    if (current.state.activity === 'usage_paused') throw Error('Skydive paused for a usage decision.')
    await Promise.all(others.map(client => blocked(client, 'status')))
    console.log('Only the owning caller could continue after immediate return and timeout.')
    if (process.argv.includes('--disconnect')) {
      await owner.close()
      await sleep(450)
      await blocked(others[0], 'status')
      console.log('Disconnect did not free a still-working task for a second caller.')
    }
    const settled = await available(others[0])
    assert.equal(settled.activity, 'idle')
    if (!process.argv.includes('--disconnect')) {
      const completed = await success(owner, 'wait', { run_id, wait_seconds: 1 })
      assert.ok(completed.new_overlay_text?.some(s => s.includes(code)), 'Missing reply in completed task cache')
    }
    const messages = (await success(others[0], 'read')).overlays.flatMap(o => o.messages)
    const test = messages.filter(m => m.lines.length === 1 && m.lines[0] === code)
    assert.equal(test.length, 1, 'No unique test reply. No dismissal attempted.')
    await success(others[0], 'dismiss', { message_id: test[0].message_id })
    console.log('Verified automatic handoff, exact test reply and targeted cleanup.')
  }
} finally {
  await Promise.allSettled(clients.map(client => client.close()))
}
