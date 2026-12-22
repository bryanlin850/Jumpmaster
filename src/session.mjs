import { setTimeout as sleep } from 'node:timers/promises'
import { spawn } from 'node:child_process'
import { createInterface } from 'node:readline'
import { Controller, problem } from './controller.mjs'

const busy = () => problem('busy', 'Skydive is reserved by another operation. Nothing was queued. Only the original caller may continue a pending task with its run_id.')
const missing = () => problem('unknown_run', 'Use the run_id of your own latest task on this connection.')

// One helper owns both the OS lock and all UI calls, even when the client
// stops waiting. Losing the pipe cannot leave a second, unlocked writer.
export class Helper {
  constructor(path, args = ['--session']) {
    this.child = spawn(path, args, { stdio: ['pipe', 'pipe', 'ignore'] })
    this.closed = new Promise(resolve => this.child.once('close', resolve))
    this.lines = createInterface({ input: this.child.stdout })[Symbol.asyncIterator]()
    this.child.on('error', () => {})
    this.child.stdin.on('error', () => {})
  }

  async next(ms = 20000) {
    const timer = setTimeout(() => this.child.kill('SIGKILL'), ms)
    try {
      const line = await this.lines.next()
      if (line.done) throw problem('native_failed', 'Lost the Jumpmaster helper. Check Skydive before retrying.')
      const result = JSON.parse(line.value)
      if (result.error) throw problem(result.error.code, result.error.message)
      return result
    } finally {
      clearTimeout(timer)
    }
  }

  static async once(path, args, signal) {
    signal?.throwIfAborted()
    const child = new Helper(path, args)
    const cancel = () => child.child.stdin.end()
    signal?.addEventListener('abort', cancel, { once: true })
    try {
      return await child.next(args[0] === '--reset' ? 58000 : 10000)
    } finally {
      signal?.removeEventListener('abort', cancel)
      await child.close(false)
    }
  }

  async acquire() {
    if ((await this.next()).outcome !== 'acquired') throw problem('lock', 'Missing session acknowledgment.')
  }

  async call(action, data) {
    this.child.stdin.write(JSON.stringify({ action, ...data }) + '\n')
    return this.next()
  }

  async close(clean) {
    this.child.stdin.end(clean ? 'finish\n' : '')
    await this.closed
  }
}

export class Session {
  constructor(factory, store, observer) {
    this.observer = observer
    this.store = store
    this.disconnect = new AbortController()
    this.factory = factory
    this.ctl = new Controller((...args) => this.call(...args), { store })
  }

  call(action, data) {
    if (!this.helper || this.closed) throw problem('disconnected', 'MCP client disconnected.')
    return this.helper.call(action, data)
  }

  get pending() {
    const run = this.ctl.last
    return run && !run.done && !run.stopped ? run : null
  }

  async release(clean) {
    const helper = this.helper
    this.helper = null
    await helper?.close(clean)
  }

  async close() {
    this.closed = true
    this.disconnect.abort()
    this.monitor?.abort()
    await this.release(false)
  }

  watch() {
    const monitor = this.monitor = new AbortController()
    monitor.finished = (async () => {
      try {
        while (this.pending && !monitor.signal.aborted) {
          const result = await this.ctl.follow(this.pending, 60, monitor.signal)
          if (result.outcome === 'usage_paused') await sleep(1000, undefined, { signal: monitor.signal })
          if (result.outcome === 'unknown') throw problem('unknown', 'Lost activity tracking.')
        }
        if (!monitor.signal.aborted) await this.release(true)
      } catch {
        if (!monitor.signal.aborted) {
          // A failed helper must not be replaced and used to observe an
          // unrelated run. A future owner checks the crash marker instead.
          this.ctl.last = null
          await this.release(false)
        }
      }
    })()
  }

  async status(id, signal) {
    if (id && this.ctl.last?.id !== id) throw missing()
    const status = await this.observer('status', {}, signal)
    if (!this.store) return { ...status, task_monitor: 'disabled' }
    const task = id && this.ctl.last?.id === id ? this.ctl.last?.track?.() : null
    return { ...status, task_monitor: this.store.checkpoint() ? 'available' : 'ui_fallback', ...(task && { task }) }
  }

  async perform(action, args, operation, signal) {
    if (this.closed) throw busy()
    const scope = signal ? AbortSignal.any([signal, this.disconnect.signal]) : this.disconnect.signal
    if (action === 'status') return this.status(args.run_id, scope)
    if (action === 'reset') {
      if (this.pending || this.occupied) throw busy()
      return this.observer('reset', args, scope)
    }
    if (this.occupied || this.closed) throw busy()
    if (this.pending && args.run_id !== this.pending.id) throw busy()
    this.occupied = true
    let clean = false
    try {
      if (this.monitor) {
        this.monitor.abort()
        await this.monitor.finished
        this.monitor = null
      }
      if (!this.helper) {
        this.helper = this.factory()
        await this.helper.acquire()
      }
      if (args.run_id && this.ctl.last?.id !== args.run_id) throw missing()
      if (['steer', 'stop'].includes(action) && !this.pending) throw missing()
      if (action === 'wait' && !args.run_id) throw missing()
      const result = await operation()
      clean = true
      return result
    } finally {
      try {
        if (this.pending && !this.closed) this.watch()
        else await this.release(clean)
      } finally {
        this.occupied = false
      }
    }
  }
}
