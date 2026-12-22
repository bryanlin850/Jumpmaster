import assert from 'node:assert/strict'
import test from 'node:test'
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { InMemoryTransport } from '@modelcontextprotocol/sdk/inMemory.js'
import { createServer } from '../src/server.mjs'
import { problem } from '../src/controller.mjs'

async function connect(t, call) {
  const [a, b] = InMemoryTransport.createLinkedPair()
  const server = createServer(call)
  const client = new Client({ name: 'unit-test', version: '1' })
  await server.connect(a)
  await client.connect(b)
  t.after(() => client.close())
  return client
}

test('handshake, tool list, bounds, invalid input and extra arguments', async t => {
  let calls = 0
  const client = await connect(t, () => { calls++; return {} })
  const list = (await client.listTools()).tools
  assert.deepEqual(list.map(item => item.name).sort(), ['dismiss','hide','open','read','reset','run','status','steer','stop','wait'].map(s => 'jumpmaster_' + s))
  for (const args of [{}, { instruction: ' ' }, { instruction: 'x'.repeat(8001) },
    { instruction: 'abc', wait_seconds: -1 }, { instruction: 'abc', wait_seconds: 91 },
    { instruction: 'abc', command: 'unexpected' }, { instruction: 'a\0b' }]) {
    const result = await client.callTool({ name: 'jumpmaster_run', arguments: args })
    assert.equal(result.isError, true)
  }
  assert.equal(calls, 0)
})

test('overlay images are separate MCP blocks and never embedded in JSON', async t => {
  const client = await connect(t, (action, { images }) => {
    assert.equal(action, 'read')
    return { overlays: [{ id: 8, lines: ['abc'], png: images ? 'aW1hZ2U=' : undefined },
      { id: 9, lines: ['big'], image_omitted_reason: 'exceeds_2mb_limit', image_bytes: 2_500_000 }] }
  })
  const result = await client.callTool({ name: 'jumpmaster_read', arguments: { include_images: true } })
  assert.equal(result.content[1].mimeType, 'image/png')
  assert.equal(result.structuredContent.overlays[0].image_index, 0)
  assert.equal(result.structuredContent.overlays[1].image_omitted_reason, 'exceeds_2mb_limit')
  assert.equal(result.structuredContent.overlays[1].image_bytes, 2_500_000)
  assert.ok(!result.content[0].text.includes('aW1hZ2U='))
  const plain = await client.callTool({ name: 'jumpmaster_read', arguments: {} })
  assert.equal(plain.content.length, 1)
})

test('status aligns task_monitor field shape with native server when disabled', async t => {
  const client = await connect(t, () => ({ state: { composer: 'text', activity: 'idle', screenRecording: false } }))
  const status = await client.callTool({ name: 'jumpmaster_status', arguments: {} })
  assert.equal(status.structuredContent.task_monitor, 'disabled')
})

test('native draft protection is propagated as a tool error', async t => {
  const client = await connect(t, () => { throw problem('draft_present', 'left intact') })
  const result = await client.callTool({ name: 'jumpmaster_open', arguments: {} })
  assert.equal(result.isError, true)
  assert.equal(JSON.parse(result.content[0].text).code, 'draft_present')
})

test('the exact instruction goes to the helper, including newlines and Unicode', async t => {
  const instruction = 'Check the café.\nDisplay “ready” 🎿'
  const client = await connect(t, (action, args) => {
    if (action === 'run') assert.equal(args.instruction, instruction)
    return { state: { composer: 'text', activity: 'idle', screenRecording: false } }
  })
  const result = await client.callTool({ name: 'jumpmaster_run', arguments: { instruction, wait_seconds: 0 } })
  assert.equal(result.structuredContent.submitted, true)
})

test('hide and dismiss are separate, scoped tools with no coordinate input', async t => {
  const calls = []
  const client = await connect(t, (name, args) => {
    calls.push([name, args])
    return { outcome: name === 'hide' ? 'hidden' : 'dismissed' }
  })
  const list = (await client.listTools()).tools
  assert.equal(list.find(t => t.name === 'jumpmaster_dismiss').annotations.destructiveHint, true)
  assert.equal(list.find(t => t.name === 'jumpmaster_hide').annotations.destructiveHint, false)
  const id = '0123456789abcdef01234567'
  const doCall = (name, args) => client.callTool({ name: 'jumpmaster_' + name, arguments: args })
  for (const args of [{}, { message_id: '*' }, { message_id: 42 }, { message_id: id, x: 10 }]) {
    assert.ok((await doCall('dismiss', args)).isError)
  }
  assert.ok((await doCall('hide', { force: true })).isError)
  assert.deepEqual(calls, [])
  assert.equal((await doCall('dismiss', { message_id: id })).structuredContent.outcome, 'dismissed')
  assert.equal((await doCall('hide', {})).structuredContent.outcome, 'hidden')
  assert.deepEqual(calls, [['dismiss', { message_id: id }], ['hide', {}]])
})

const code = result => result.isError && JSON.parse(result.content[0].text).code

test('a pending run excludes other threads on the same MCP connection and only accepts its run_id', async t => {
  const requests = []
  const client = await connect(t, async action => {
    requests.push(action)
    const activity = action === 'stop' || !requests.includes('run') ? 'idle' : 'working'
    return { state: { composer: 'text', activity, screenRecording: false } }
  })
  const call = (name, args = {}) => client.callTool({ name: 'jumpmaster_' + name, arguments: args })
  const run = await call('run', { instruction: 'first', wait_seconds: 0 })
  const { run_id } = run.structuredContent
  const foreign = 'deadbeef-b2a3-4f09-8051-2cfd30a297be'
  for (const [name, args] of [
    ['run', { instruction: 'other', wait_seconds: 0 }], ['open'], ['read'], ['hide'], ['reset', { action: 'stop_orphan' }],
    ['dismiss', { message_id: 'f'.repeat(24) }], ['stop', { run_id: foreign }],
    ['steer', { run_id: foreign, instruction: 'interrupt' }], ['wait', { run_id: foreign }]
  ]) assert.equal(code(await call(name, args)), 'busy', name)
  assert.ok(requests.every(a => a === 'status' || a === 'run'))
  assert.equal(requests.filter(a => a === 'run').length, 1)
  assert.equal((await call('status', { run_id })).structuredContent.state.activity, 'working')
  assert.equal((await call('status')).structuredContent.state.activity, 'working')
  assert.equal(code(await call('status', { run_id: foreign })), 'unknown_run')
  const steer = await call('steer', { run_id, instruction: 'correction', wait_seconds: 0 })
  const next = steer.structuredContent.run_id
  assert.notEqual(next, run_id)
  assert.equal(code(await call('stop', { run_id })), 'busy')
  assert.equal((await call('stop', { run_id: next })).structuredContent.outcome, 'stop_checked')
  assert.equal(code(await call('stop', { run_id: next })), 'unknown_run')
  assert.equal((await call('wait', { run_id: next })).structuredContent.outcome, 'stop_requested')
  assert.equal((await call('status')).structuredContent.state.composer, 'text')
})

test('acquisition precedes the first observation and competing requests are never queued', async t => {
  const started = Promise.withResolvers()
  const ready = Promise.withResolvers()
  const requests = []
  const client = await connect(t, async action => {
    requests.push(action)
    started.resolve()
    await ready.promise
    return { overlays: [] }
  })
  const first = client.callTool({ name: 'jumpmaster_read', arguments: {} })
  await started.promise
  const second = await client.callTool({ name: 'jumpmaster_open', arguments: {} })
  assert.equal(code(second), 'busy')
  ready.resolve()
  assert.deepEqual((await first).structuredContent.overlays, [])
  assert.deepEqual(requests, ['read'])
})

test('early acknowledgment observes to completion, caches the reply and releases while connected', async t => {
  let active = false
  let reads = 0
  const client = await connect(t, async action => {
    if (action === 'run') active = true
    if (action === 'read') return { overlays: [{ lines: [++reads === 1 ? 'old' : 'answer'] }] }
    return { state: { composer: 'text', activity: active ? 'working' : 'idle', screenRecording: true } }
  })
  const run = await client.callTool({ name: 'jumpmaster_run', arguments: { instruction: 'first', wait_seconds: 0 } })
  const { run_id } = run.structuredContent
  active = false
  for (let i = 0; i < 40 && reads < 2; i++) await new Promise(resolve => setTimeout(resolve, 50))
  assert.equal(reads, 2)
  const status = await client.callTool({ name: 'jumpmaster_status', arguments: {} })
  assert.equal(status.structuredContent.state.activity, 'idle')
  const cached = await client.callTool({ name: 'jumpmaster_wait', arguments: { run_id } })
  assert.deepEqual(cached.structuredContent.new_overlay_text, ['answer'])
  assert.equal(reads, 2)
})

test('a usage pause keeps a run reserved and never triggers Continue', async t => {
  let phase = 'idle'
  const requests = []
  const client = await connect(t, async action => {
    requests.push(action)
    if (action === 'run') phase = 'usage_paused'
    return { state: { composer: 'text', activity: phase, screenRecording: false } }
  })
  const call = (name, args = {}) => client.callTool({ name: 'jumpmaster_' + name, arguments: args })
  const result = await call('run', { instruction: 'pause' })
  const { run_id, outcome } = result.structuredContent
  assert.equal(outcome, 'usage_paused')
  assert.equal((await call('status')).structuredContent.state.activity, 'usage_paused')
  assert.equal(code(await call('hide')), 'busy')
  assert.equal((await call('wait', { run_id })).structuredContent.outcome, 'usage_paused')
  phase = 'idle'
  assert.equal((await call('wait', { run_id })).structuredContent.outcome, 'idle')
  assert.ok(requests.every(a => a === 'status' || a === 'run'))
  assert.equal((await call('status')).structuredContent.state.activity, 'idle')
})

test('shared status can run during a foreground call and reset cannot bypass the owner', async t => {
  const started = Promise.withResolvers(), complete = Promise.withResolvers()
  const client = await connect(t, async name => {
    if (name === 'status') return { state: { activity: 'working' }, reservation: { owner_connected: true } }
    if (name === 'read') {
      started.resolve()
      await complete.promise
      return { overlays: [] }
    }
    assert.fail('A competing write reached the helper.')
  })
  const call = (name, args = {}) => client.callTool({ name: 'jumpmaster_' + name, arguments: args })
  const first = call('read')
  await started.promise
  try {
    assert.equal((await call('status')).structuredContent.reservation.owner_connected, true)
    assert.equal(code(await call('reset', { action: 'restart_idle' })), 'busy')
    assert.equal(code(await call('open')), 'busy')
  } finally { complete.resolve() }
  await first
})

test('reset has two explicit actions, no agent approval or force parameter', async t => {
  const requests = []
  const client = await connect(t, async (name, args) => {
    requests.push([name, args])
    throw problem('approval_required', 'cancelled')
  })
  const reset = args => client.callTool({ name: 'jumpmaster_reset', arguments: args })
  for (const args of [{}, { action: 'quit' }, { action: 'restart_idle', approved: true },
    { action: 'stop_orphan', force: true }, { action: 'stop_orphan', run_id: 'override' }]) {
    assert.equal((await reset(args)).isError, true)
  }
  assert.deepEqual(requests, [])
  for (const action of ['restart_idle', 'stop_orphan']) assert.equal(code(await reset({ action })), 'approval_required')
  assert.equal(requests.length, 2)
})

test('open verifies keyboard input only on request and never dispatches a task', async t => {
  const calls = []
  const client = await connect(t, (name, args) => {
    calls.push([name, args])
    return args.verify_input ? { outcome: 'input_verified' } : { state: { composer: 'text' } }
  })
  const open = args => client.callTool({ name: 'jumpmaster_open', arguments: args })
  for (const verify_input of [null, 1, 'yes']) assert.ok((await open({ verify_input })).isError)
  assert.equal((await open({})).structuredContent.state.composer, 'text')
  assert.equal((await open({ verify_input: true })).structuredContent.outcome, 'input_verified')
  assert.deepEqual(calls, [['open', {}], ['open', { verify_input: true }]])
})

test('a failed focus check releases the reservation without a retry or reset', async t => {
  const calls = []
  const client = await connect(t, (name, args) => {
    calls.push(name)
    if (args.verify_input) throw problem('focus', 'No instruction entered.')
    return { state: { composer: 'text' } }
  })
  const open = args => client.callTool({ name: 'jumpmaster_open', arguments: args })
  assert.equal(code(await open({ verify_input: true })), 'focus')
  assert.equal((await open({})).structuredContent.state.composer, 'text')
  assert.deepEqual(calls, ['open', 'open'])
})

test('manual draft handoff cannot start, monitor or claim a task', async t => {
  const calls = []
  const client = await connect(t, (name, args) => {
    calls.push([name, args])
    return { outcome: 'draft_ready', submitted: false }
  })
  const open = args => client.callTool({ name: 'jumpmaster_open', arguments: args })
  const draft = 'First line\nReview café 🪂'
  for (const bad of [null, 1, ' ', 'abc\0', 'x'.repeat(8001)]) assert.ok((await open({ draft: bad })).isError)
  assert.ok((await open({ draft, verify_input: true })).isError)
  assert.deepEqual((await open({ draft })).structuredContent, { outcome: 'draft_ready', submitted: false })
  assert.deepEqual(calls, [['open', { draft }]])
})
