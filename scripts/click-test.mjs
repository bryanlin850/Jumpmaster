import assert from 'node:assert/strict'
import { spawn, execFileSync } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { once } from 'node:events'
import { fileURLToPath } from 'node:url'
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js'

const temp = mkdtempSync(join(tmpdir(), 'jumpmaster-click-'))
const windowProgram = join(temp, 'JumpmasterTest')
const command = process.env.JUMPMASTER_TEST_COMMAND || fileURLToPath(new URL('../dist/jumpmaster-mcp', import.meta.url))
const client = new Client({ name: 'jumpmaster-click-test', version: '1' })
let fixture
try {
  execFileSync('xcrun', ['swiftc', fileURLToPath(new URL('../tests/ClickWindow.swift', import.meta.url)), '-o', windowProgram])
  await client.connect(new StdioClientTransport({ command, args: [] }))
  fixture = spawn(windowProgram, [], { stdio: ['ignore', 'pipe', 'inherit'] })
  let log = ''
  fixture.stdout.on('data', data => { log += data })
  await once(fixture.stdout, 'data', { signal: AbortSignal.timeout(8000) })
  const result = await client.callTool({ name: 'jumpmaster_run', arguments: {
    instruction: 'In the small local window titled Jumpmaster Test, click Verify connection once. Read the numeric code that appears. Display just ANSWER and the new code as a Skydive text reply. Do nothing else. If the window is absent, reply MISSING.',
    wait_seconds: 40
  } })
  console.log(result.content[0].text)
  const code = log.match(/Received button click, code: (\d+)/)?.[1]
  assert.ok(!result.isError, 'Skydive tool returned an error')
  assert.ok(code, 'The test button was not clicked')
  assert.ok(result.structuredContent.new_overlay_text?.some(line => line.includes(code)), 'The visible reply did not contain the new code')
  console.log('Verified click and returned code', code)
} finally {
  if (fixture && fixture.exitCode === null) fixture.kill()
  await client.close()
  rmSync(temp, { recursive: true, force: true })
}
