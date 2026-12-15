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
  assert.deepEqual(list.map(item => item.name).sort(), ['dismiss','hide','open','read','run','status','steer','stop','wait'].map(s => 'jumpmaster_' + s))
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
    return { overlays: [{ id: 8, lines: ['abc'], png: images ? 'aW1hZ2U=' : undefined }] }
  })
  const result = await client.callTool({ name: 'jumpmaster_read', arguments: { include_images: true } })
  assert.equal(result.content[1].mimeType, 'image/png')
  assert.equal(result.structuredContent.overlays[0].image_index, 0)
  assert.ok(!result.content[0].text.includes('aW1hZ2U='))
  const plain = await client.callTool({ name: 'jumpmaster_read', arguments: {} })
  assert.equal(plain.content.length, 1)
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
