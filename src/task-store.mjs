// Optional, read-only support for Skydive 26.1213.1002518. Keep this isolated:
// monitoring is an enhancement, never a reason to retry an action.
import { createRequire } from 'node:module'
import { homedir } from 'node:os'
import { join } from 'node:path'
import { readdirSync, lstatSync } from 'node:fs'

const requireHere = createRequire(import.meta.url)
const root = join(homedir(), 'Library/Application Support/com.openai.sky.dive/Tasks')
const optional = fn => {
  try { return fn() } catch { return null }
}

function statKey(info) {
  return [info.dev, info.ino].join('-')
}

function regularSidecars(file) {
  for (const suffix of ['-wal', '-shm']) {
    try {
      if (!lstatSync(file + suffix).isFile()) return false
    } catch (error) {
      if (error?.code !== 'ENOENT') return false
    }
  }
  return true
}

function database(folder) {
  // Never guess which profile to use, and never follow a profile symlink.
  if (!lstatSync(folder).isDirectory()) return null
  const profiles = readdirSync(folder, { withFileTypes: true }).filter(d => d.isDirectory() || d.isSymbolicLink())
  if (profiles.length !== 1 || !profiles[0].isDirectory()) return null
  const dir = join(folder, profiles[0].name)
  const dirStat = lstatSync(dir)
  if (!dirStat.isDirectory()) return null
  const file = join(dir, 'primary.sqlite3')
  const stat = lstatSync(file)
  if (!stat.isFile() || !regularSidecars(file)) return null
  return { file, dir, key: statKey(stat), dirKey: statKey(dirStat) }
}

function sameSource(source) {
  const dirStat = lstatSync(source.dir)
  const fileStat = lstatSync(source.file)
  return dirStat.isDirectory() && fileStat.isFile() &&
    statKey(dirStat) === source.dirKey && statKey(fileStat) === source.key &&
    regularSidecars(source.file)
}

function query(source, sql, ...args) {
  if (!sameSource(source)) return null
  const { DatabaseSync } = requireHere('node:sqlite')
  const db = new DatabaseSync(source.file, { readOnly: true, allowExtension: false })
  try {
    if (!sameSource(source)) return null
    db.exec('PRAGMA query_only=ON; PRAGMA trusted_schema=OFF; PRAGMA busy_timeout=40; PRAGMA temp_store=MEMORY')
    const rows = db.prepare(sql).all(...args)
    return sameSource(source) ? rows : null
  } finally {
    db.close()
  }
}

export const checkpoint = `
  SELECT COALESCE(MAX(id),0) AS last_id FROM (SELECT id,record FROM tasks ORDER BY id DESC LIMIT 1)
`

// The JSON is stored as a BLOB on this build. SELECT never returns request text,
// titles, history items, or arbitrary reason strings to JavaScript.
export const match = `
  WITH recent AS (
    SELECT id, CAST(record AS TEXT) AS data FROM tasks WHERE id > ?
  )
  SELECT id, json_extract(data,'$.submission_id') AS submission,
    CASE WHEN json_extract(data,'$.state')='done' THEN 'done'
         WHEN json_type(data,'$.state')='text' THEN 'pending' END AS phase,
    CASE WHEN json_extract(data,'$.reason')='paused' THEN 'paused'
         WHEN json_extract(data,'$.reason')='success' THEN NULL
         WHEN json_extract(data,'$.reason') IS NOT NULL THEN 'other' END AS reason,
    EXISTS (SELECT 1 FROM tasks t WHERE t.id > recent.id) AS newer
  FROM recent
  WHERE json_extract(data,'$.source')='typed'
    AND json_extract(data,'$.created') BETWEEN ? AND ?
    AND json_extract(data,'$.request')=?
  ORDER BY id LIMIT 2
`

export class TaskStore {
  constructor(folder = root, clock = Date.now) {
    this.folder = folder
    this.clock = clock
  }

  checkpoint() {
    return optional(() => {
      const source = database(this.folder)
      if (!source) return null
      const rows = query(source, checkpoint)
      if (!rows?.length) return null
      const [{ last_id: last }] = rows
      if (!Number.isSafeInteger(last) || last < 0) return null
      return { key: source.key, last, started: this.clock() }
    })
  }

  // Snapshot just before dispatch, scope lookup to this short submission window,
  // then pin the exact row and submission ID. No public task lookup by ID.
  track(mark, instruction) {
    if (!mark) return null
    const start = mark.started / 1000 - 1
    const end = this.clock() / 1000 + 1
    let pinned
    return () => optional(() => {
      const current = database(this.folder)
      if (!current || current.key !== mark.key) return null
      const rows = query(current, match, mark.last, start, end, instruction)
      if (!rows || rows.length !== 1) return null
      const row = rows[0]
      if (!Number.isSafeInteger(row.id) || !row.phase ||
          typeof row.submission !== 'string' || !row.submission) return null
      if (pinned && (pinned.id !== row.id || pinned.submission !== row.submission)) return null
      pinned = row
      return { source: 'local_task_store', id: row.id, state: row.phase,
        ...(row.reason && { reason: row.reason }), ...(row.newer && { newer_task: true }) }
    })
  }
}
