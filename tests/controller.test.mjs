import assert from 'node:assert/strict'
import test from 'node:test'
import { Controller, newLines, problem } from '../src/controller.mjs'

const idle = { composer: 'text', activity: 'idle', screenRecording: true }
const busy = { ...idle, activity: 'working' }
const input = { instruction: 'check', wait_seconds: 3 }
const observation = (...lines) => ({ overlays: [{ id: 12, lines }] })

function fake(handlers = {}) {
  let time = 0
  const calls = []
  const ctrl = new Controller(async (name, data) => {
    calls.push(name)
    if (handlers[name]) return handlers[name](data)
    if (name === 'read') return observation('old')
    if (name === 'status' || name === 'open' || name === 'stop') return { state: idle }
    return { state: busy }
  }, { now: () => time, delay: async ms => { time += ms } })
  return { ctrl, calls }
}

test('old and repeated lines are discounted across windows', () => {
  const before = [{ lines: ['old', 'repeat'] }, { lines: ['old2'] }]
  const after = [{ lines: ['old2', 'repeat', 'new'] }, { lines: ['old', 'repeat'] }]
  assert.deepEqual(newLines(before, after), ['new', 'repeat'])
})

test('open first and wait through a transient idle state', async () => {
  const states = [{ composer: 'hidden' }, idle, busy, idle, idle, idle]
  let count = 0
  const { ctrl, calls } = fake({
    status: () => ({ state: states.shift() ?? idle }),
    read: () => count++ ? observation('new', 'old') : observation('old')
  })
  const result = await ctrl.submit('run', input)
  assert.equal(result.outcome, 'idle')
  assert.deepEqual(result.new_overlay_text, ['new'])
  assert.deepEqual(calls.slice(0, 4), ['status', 'open', 'read', 'run'])
  assert.equal(calls.filter(name => name === 'status').length, 6)
  assert.deepEqual(await ctrl.wait({ run_id: result.run_id, wait_seconds: 2 }), result)
  assert.equal(count, 2)
})

test('a busy session rejects a normal run, and can be steered', async () => {
  const { ctrl, calls } = fake({ status: () => ({ state: busy }) })
  await assert.rejects(ctrl.submit('run', input), { code: 'busy' })
  assert.deepEqual(calls, ['status'])
  assert.equal((await ctrl.submit('steer', { ...input, wait_seconds: 0 })).outcome, 'submitted')
  assert.equal((await ctrl.wait({ wait_seconds: 1 })).outcome, 'timeout')
  assert.ok(!calls.includes('stop'))
  await ctrl.stop()
  assert.equal((await ctrl.wait({ wait_seconds: 2 })).outcome, 'stop_requested')
})

test('an uncertain submission is never automatically retried', async () => {
  const { ctrl, calls } = fake({ run: () => { throw problem('unconfirmed', 'missing acknowledgment') } })
  await assert.rejects(ctrl.submit('run', input), { code: 'unconfirmed' })
  assert.equal(calls.filter(name => name === 'run').length, 1)
  await assert.rejects(ctrl.wait({ wait_seconds: 1 }), { code: 'unknown_run' })
})

test('no baseline means no stale text is presented as a new reply', async () => {
  const { ctrl, calls } = fake({ read: () => { throw problem('denied', 'read unavailable') } })
  const result = await ctrl.submit('run', input)
  assert.equal(result.warning, 'read unavailable')
  assert.deepEqual(result.new_overlay_text, [])
  assert.equal(calls.filter(name => name === 'read').length, 1)
})

test('no Screen Recording permission still permits submitting instructions', async () => {
  const { ctrl, calls } = fake({ status: () => ({ state: { ...idle, screenRecording: false } }) })
  const result = await ctrl.submit('run', input)
  assert.equal(result.submitted, true)
  assert.match(result.warning, /Screen Recording/)
  assert.ok(!calls.includes('read'))
})

test('submission is serialized, cancellation before dispatch is respected', async () => {
  const { ctrl, calls } = fake()
  const abort = new AbortController()
  const first = ctrl.submit('run', input, abort.signal)
  const second = ctrl.submit('run', input)
  abort.abort()
  await assert.rejects(second, { code: 'busy' })
  await assert.rejects(first, { name: 'AbortError' })
  assert.ok(!calls.includes('run'))
})

test('steering invalidates the earlier run id', async () => {
  const { ctrl } = fake()
  const a = await ctrl.submit('run', { ...input, wait_seconds: 0 })
  const b = await ctrl.submit('steer', { ...input, wait_seconds: 0 })
  assert.notEqual(a.run_id, b.run_id)
  await assert.rejects(ctrl.wait({ run_id: a.run_id, wait_seconds: 1 }), { code: 'unknown_run' })
})

test('stop during preparation prevents the later dispatch', async () => {
  const { ctrl, calls } = fake()
  const pending = ctrl.submit('run', input)
  const stopped = ctrl.stop()
  await assert.rejects(pending, { code: 'cancelled' })
  await stopped
  assert.deepEqual(calls, ['status', 'stop'])
})

test('stop during native submission waits for the write lock', async () => {
  const dispatch = Promise.withResolvers()
  const accepted = Promise.withResolvers()
  const { ctrl, calls } = fake({ run: () => {
    dispatch.resolve()
    return accepted.promise
  } })
  const pending = ctrl.submit('run', { ...input, wait_seconds: 0 })
  await dispatch.promise
  const stopped = ctrl.stop()
  assert.ok(!calls.includes('stop'))
  accepted.resolve({ state: busy })
  await Promise.all([pending, stopped])
  assert.equal(calls.at(-1), 'stop')
  assert.equal((await ctrl.wait({ wait_seconds: 1 })).outcome, 'stop_requested')
})

test('cleanup cannot race a submission or a wait for reply OCR', async () => {
  const { ctrl, calls } = fake()
  const submission = ctrl.submit('run', { ...input, wait_seconds: 0 })
  await assert.rejects(ctrl.cleanup('hide'), { code: 'busy' })
  await submission
  const pending = ctrl.wait({ wait_seconds: 3 })
  await assert.rejects(ctrl.cleanup('dismiss'), { code: 'busy' })
  await pending
  assert.ok(!calls.includes('hide') && !calls.includes('dismiss') && !calls.includes('stop'))
  await ctrl.cleanup('hide')
  assert.equal(calls.at(-1), 'hide')
})

test('failed dismissal never falls back to hide or stop and releases the guard', async () => {
  const { ctrl, calls } = fake({ dismiss: () => { throw problem('stale_message', 'stale') } })
  await assert.rejects(ctrl.cleanup('dismiss'), { code: 'stale_message' })
  assert.deepEqual(calls, ['dismiss'])
  await ctrl.cleanup('hide')
  assert.deepEqual(calls, ['dismiss', 'hide'])
})

test('status reports task_monitor as disabled when no store is configured', async () => {
  const { ctrl } = fake()
  assert.equal((await ctrl.status()).task_monitor, 'disabled')
})
