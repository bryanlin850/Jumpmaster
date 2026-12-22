import test from 'node:test'
import assert from 'node:assert/strict'
import { DatabaseSync } from 'node:sqlite'
import { join } from 'node:path'
import { tmpdir } from 'node:os'
import { mkdtempSync, mkdirSync, rmSync, readFileSync, symlinkSync, unlinkSync } from 'node:fs'
import { Controller, problem } from '../src/controller.mjs'
import { TaskStore } from '../src/task-store.mjs'

const instruction = 'Display “O\'Reilly”\nCheck input 🔎'
const input = { instruction, wait_seconds: 3 }
const idle = { composer: 'text', activity: 'idle', screenRecording: true }

function fixture(t) {
  const dir = mkdtempSync(join(tmpdir(), 'jumpmaster-fixture-'))
  const file = join(dir, 'profile', 'primary.sqlite3')
  mkdirSync(join(dir, 'profile'))
  const writer = new DatabaseSync(file)
  writer.exec('CREATE TABLE tasks (id INTEGER PRIMARY KEY, record BLOB NOT NULL)')
  const add = (id, patch = {}) => {
    const record = { source: 'typed', created: 100.2, submission_id: 'opaque-' + id,
      request: instruction, state: 'done', title: 'ignored', ...patch }
    writer.prepare('INSERT OR REPLACE INTO tasks(id, record) VALUES (?, ?)').run(id, Buffer.from(JSON.stringify(record)))
  }
  t.after(() => { try { writer.close() } catch {}; rmSync(dir, { recursive: true, force: true }) })
  const store = new TaskStore(dir, () => 100000)
  return { dir, file, writer, store, add }
}

test('matches only a new typed request inside the dispatch window and leaves the file unchanged', t => {
  const { store, add, file } = fixture(t)
  add(1)
  const mark = store.checkpoint()
  add(2, { source: 'spoken_summary' })
  add(3, { request: 'unrelated request' })
  add(4, { created: 103 })
  const read = store.track(mark, instruction)
  assert.equal(read(), null)
  add(5)
  const bytes = readFileSync(file)
  assert.deepEqual(read(), { id: 5, source: 'local_task_store', state: 'done' })
  assert.deepEqual(readFileSync(file), bytes)
  assert.equal(store.track(store.checkpoint(), instruction)(), null)
})

test('ambiguous matches and changed submission IDs are discarded', t => {
  const { store, add } = fixture(t)
  const read = store.track(store.checkpoint(), instruction)
  add(1, { state: 'active' })
  assert.equal(read().state, 'pending')
  add(1, { submission_id: 'another' })
  assert.equal(read(), null)
  add(2)
  assert.equal(read(), null)
})

test('store fails closed on broken JSON, an unavailable schema or a second account', t => {
  const { store, writer, dir } = fixture(t)
  const read = store.track(store.checkpoint(), instruction)
  writer.exec("INSERT INTO tasks VALUES (1, x'FF')")
  assert.equal(read(), null)
  writer.exec('DROP TABLE tasks')
  assert.equal(store.checkpoint(), null)
  writer.exec('CREATE TABLE tasks(id INTEGER PRIMARY KEY, record BLOB NOT NULL)')
  mkdirSync(join(dir, 'second-profile'))
  assert.equal(store.checkpoint(), null)
  assert.equal(read(), null)
})

function client(t, dispatch, onDelay = () => {}) {
  const f = fixture(t)
  let time = 0, reads = 0
  const calls = []
  const ctl = new Controller(async name => {
    calls.push(name)
    if (name === 'read') return { overlays: [{ lines: reads++ ? ['previous', 'reply'] : ['previous'] }] }
    if (name === 'run') {
      dispatch(f)
      return { state: { ...idle, activity: 'working' } }
    }
    return { state: idle }
  }, { store: f.store, now: () => time, delay: async ms => { time += ms; onDelay(f, time) } })
  return { ctl, calls }
}

test('matched task transitions are followed without UI polling', async t => {
  const { ctl, calls } = client(t, f => f.add(1, { state: 'active' }), (f, time) => {
    if (time === 700) f.add(1)
  })
  const r = await ctl.submit('run', input)
  assert.equal(r.outcome, 'ended')
  assert.equal(r.task.id, 1)
  assert.deepEqual(r.new_overlay_text, ['reply'])
  assert.deepEqual(calls, ['status', 'read', 'run', 'read'])
  assert.equal((await ctl.status()).task.state, 'done')
})

test('unconfirmed dispatch can be recovered without replay', async t => {
  const { ctl, calls } = client(t, f => { f.add(1); throw problem('unconfirmed', 'too fast') })
  const r = await ctl.submit('run', input)
  assert.equal(r.receipt, 'local_task_store')
  assert.equal(calls.filter(x => x === 'run').length, 1)
})

test('unconfirmed dispatch without a matching record stays unconfirmed', async t => {
  const { ctl } = client(t, f => { f.add(1, { request: 'other' }); throw problem('unconfirmed', 'missing') })
  await assert.rejects(ctl.submit('run', input), { code: 'unconfirmed' })
})

test('no row falls back to the UI after a normal submission', async t => {
  const { ctl } = client(t, () => {})
  const result = await ctl.submit('run', input)
  assert.equal(result.outcome, 'idle')
  assert.deepEqual(result.new_overlay_text, ['reply'])
})

test('an explicit success reason permits overlay comparison', async t => {
  const { ctl } = client(t, f => f.add(1, { reason: 'success' }))
  const r = await ctl.submit('run', input)
  assert.equal(r.outcome, 'ended')
  assert.deepEqual(r.new_overlay_text, ['reply'])
})

test('paused rows are distinguished from ordinary done rows', async t => {
  const { ctl, calls } = client(t, f => f.add(1, { reason: 'paused' }))
  const r = await ctl.submit('run', input)
  assert.equal(r.outcome, 'paused')
  assert.ok(!r.new_overlay_text)
  assert.deepEqual(calls, ['status', 'read', 'run'])
})

test('later tasks suppress overlay attribution', async t => {
  const { ctl } = client(t, f => { f.add(1); f.add(2, { request: 'private content' }) })
  const r = await ctl.submit('run', input)
  assert.equal(r.task.newer_task, true)
  assert.ok(!r.new_overlay_text)
  assert.ok(!JSON.stringify(r).includes('private content'))
})

test('store fails closed on symlinked WAL sidecars and reads active WAL commits', t => {
  const { store, writer, file, add } = fixture(t)
  writer.exec('PRAGMA journal_mode=WAL')
  add(1)
  const mark = store.checkpoint()
  assert.ok(mark)
  const read = store.track(mark, instruction)
  add(2)
  assert.equal(read().id, 2)
  const target = join(file, '..', 'outside.wal')
  const wal = file + '-wal'
  writer.close()
  try { unlinkSync(wal) } catch {}
  symlinkSync(target, wal)
  assert.equal(store.checkpoint(), null)
  assert.equal(read(), null)
})

test('pending rows prevent a premature idle report', async t => {
  const { ctl, calls } = client(t, f => f.add(1, { state: 'active' }))
  const r = await ctl.submit('run', input)
  assert.equal(r.outcome, 'timeout')
  assert.equal(r.task.state, 'pending')
  assert.deepEqual(calls, ['status', 'read', 'run', 'status'])
})
