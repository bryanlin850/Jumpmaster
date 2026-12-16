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
  assert.match(client.getServerVersion().version, /^1\.6\./)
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
async function shared(client, expected) {
  const response = await success(client, 'status')
  assert.deepEqual(response.state.notices, [])
  for (const key of ['task', 'run_id', 'overlays', 'instruction', 'new_overlay_text']) {
    assert.equal(Object.hasOwn(response, key), false, key)
  }
  const reservation = response.reservation
  assert.equal(reservation.status, expected)
  assert.equal(reservation.owner_connected, expected === 'occupied')
  assert.equal(reservation.possibly_orphaned, expected === 'orphaned')
  assert.ok(Number.isInteger(reservation.occupied_seconds) && reservation.occupied_seconds >= 0)
  return response
}
async function available(client) {
  for (let i = 0; i < 180; i++) {
    const result = await call(client, 'status')
    if (!result.isError) {
      const { reservation, state } = result.structuredContent
      if (!reservation.owner_connected && !reservation.possibly_orphaned && state.activity === 'idle') {
        // Status never clears a stale marker. A normal read has to observe
        // stable idle controls before it is allowed to reclaim the session.
        const read = await call(client, 'read')
        if (!read.isError) return { state, overlays: read.structuredContent.overlays }
        assert.equal(JSON.parse(read.content[0].text).code, 'busy')
      }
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
      await shared(client, 'occupied')
      await blocked(client, 'reset', { action: 'stop_orphan' })
      await blocked(client, 'read')
      await client.ping()
    }))
  } finally {
    await holder.close(true)
  }
  for (const peer of peers) await success(peer, 'status')
  console.log('All four connections saw a live owner. Reads and resets were blocked, and the clients stayed connected.')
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
    await shared(owner, 'occupied')
    await blocked(owner, 'read')
    await blocked(owner, 'stop', { run_id: randomUUID() })
    await blocked(owner, 'run', { instruction: 'Text-only test. Take no action.', wait_seconds: 0 })
    await Promise.all(others.map(async client => {
      await shared(client, 'occupied')
      await blocked(client, 'reset', { action: 'stop_orphan' })
      await blocked(client, 'read', { run_id })
      await blocked(client, 'wait', { run_id, wait_seconds: 1 })
      await blocked(client, 'run', { instruction: 'Text-only test. Take no action.', wait_seconds: 0 })
    }))
    const wait = await success(owner, 'wait', { run_id, wait_seconds: 1 })
    assert.equal(wait.outcome, 'timeout')
    const current = await success(owner, 'status', { run_id })
    if (current.state.activity === 'usage_paused') throw Error('Skydive paused for a usage decision.')
    const observations = await Promise.all(others.map(client => shared(client, 'occupied')))
    assert.ok(observations.every(r => r.reservation.occupied_seconds >= 1))
    console.log('Shared view', observations.map(r => [r.state.activity, r.state.composer, r.reservation.occupied_seconds]))
    if (observations.some(r => r.state.activity === 'unknown')) {
      await sleep(750)
      const next = await Promise.all(others.map(client => shared(client, 'occupied')))
      console.log('Updated view', next.map(r => [r.state.activity, r.state.composer, r.reservation.occupied_seconds]))
    }
    console.log('Only the owning caller could continue after immediate return and timeout.')
    if (process.argv.includes('--disconnect')) {
      await owner.close()
      await sleep(450)
      const orphan = await shared(others[0], 'orphaned')
      assert.equal(orphan.state.activity, 'working')
      await blocked(others[0], 'read')
      console.log('Disconnect did not free a still-working task for a second caller.')
    }
    const settled = await available(others[0])
    assert.equal(settled.state.activity, 'idle')
    if (!process.argv.includes('--disconnect')) {
      const completed = await success(owner, 'wait', { run_id, wait_seconds: 1 })
      assert.ok(completed.new_overlay_text?.some(s => s.includes(code)), 'Missing reply in completed task cache')
    }
    // IDs are snapshot-specific. Read once the overlay animation settles.
    await sleep(850)
    const messages = (await success(others[0], 'read')).overlays.flatMap(o => o.messages)
    const test = messages.filter(m => m.lines.length === 1 && m.lines[0] === code)
    assert.equal(test.length, 1, 'No unique test reply. No dismissal attempted.')
    await success(others[0], 'dismiss', { message_id: test[0].message_id })
    await shared(others[0], 'free')
    console.log('Verified automatic handoff, exact test reply and targeted cleanup.')
  }
} finally {
  await Promise.allSettled(clients.map(client => client.close()))
}
