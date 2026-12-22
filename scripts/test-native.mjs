import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { StdioClientTransport } from '@modelcontextprotocol/sdk/client/stdio.js'
import { InMemoryTransport } from '@modelcontextprotocol/sdk/inMemory.js'
import { createServer } from '../src/server.mjs'
import assert from 'node:assert/strict'
import { mkdtempSync, rmSync, readFileSync, existsSync } from 'node:fs'
import { execFileSync } from 'node:child_process'
import { join, dirname } from 'node:path'
import { fileURLToPath } from 'node:url'
import { tmpdir } from 'node:os'

const release = new URL('../dist/native/', import.meta.url)
const scratch = mkdtempSync(join(tmpdir(), 'jumpmaster-verify-'))
const clients = []
const run = (cmd, args) => execFileSync(cmd, args, { cwd: scratch, encoding: 'utf8' })
async function connect(transport) {
  const client = new Client({ name: 'jumpmaster-check', version: '1.7.0' })
  clients.push(client)
  await client.connect(transport)
  return client
}
try {
  const clientCheck = join(scratch, 'client-check')
  run('xcrun', ['swiftc', '-warnings-as-errors',
    ...['../tests/ClientInstallCheck.swift', '../native/ClientInstall.swift', '../native/ClientLogo.swift'].map(
      p => fileURLToPath(new URL(p, import.meta.url))), '-o', clientCheck])
  const check = join(scratch, 'overlay-check')
  run('xcrun', ['swiftc', ...['../tests/OverlayCheck.swift', '../src/Overlay.swift'].map(
    p => fileURLToPath(new URL(p, import.meta.url))), '-o', check])
  console.log(run(check, []).trim())
  const bridgeSources = ['Bridge', 'Session', 'Recovery', 'Composer', 'InputCheck', 'Overlay', 'Dismiss']
    .map(name => fileURLToPath(new URL('../src/' + name + '.swift', import.meta.url)))
  for (const name of ['FocusCheck', 'RecoveryCheck', 'HardeningCheck']) {
    const executable = join(scratch, name)
    const source = fileURLToPath(new URL('../tests/' + name + '.swift', import.meta.url))
    run('xcrun', ['swiftc', '-D', 'JUMPMASTER_NATIVE', '-warnings-as-errors',
      source, ...bridgeSources, '-o', executable])
    console.log(run(executable, []).trim())
  }
  const framingCheck = join(scratch, 'ServerFramingCheck')
  run('xcrun', ['swiftc', '-D', 'JUMPMASTER_NATIVE', '-warnings-as-errors',
    fileURLToPath(new URL('../tests/ServerFramingCheck.swift', import.meta.url)),
    ...bridgeSources,
    ...['Server', 'Pilot', 'TaskMonitor'].map(name => fileURLToPath(new URL('../native/' + name + '.swift', import.meta.url))),
    '-o', framingCheck])
  console.log(run(framingCheck, []).trim())
  const settings = JSON.parse(readFileSync(new URL('mcp.json', release))).mcpServers.jumpmaster
  const app = dirname(dirname(dirname(settings.command)))
  const bundle = join(scratch, 'Jumpmaster.app')
  run('ditto', ['-xk', fileURLToPath(new URL('Jumpmaster-Mac.zip', release)), scratch])
  for (const path of [app, bundle]) run('codesign', ['--verify', '--strict', '--deep', path])
  const logoPath = path => join(path, 'Contents/Resources/ClientLogos')
  console.log(run(clientCheck, [logoPath(app), logoPath(bundle)]).trim())
  const catalogCheck = join(scratch, 'catalog-check')
  run('xcrun', ['swiftc', '-warnings-as-errors',
    ...['../tests/ToolCatalogCheck.swift', '../native/ToolCatalog.swift'].map(
      p => fileURLToPath(new URL(p, import.meta.url))), '-o', catalogCheck])
  const catalog = join(app, 'Contents/Resources/protocol.json')
  assert.deepEqual(readFileSync(catalog), readFileSync(join(bundle, 'Contents/Resources/protocol.json')))
  console.log(run(catalogCheck, [catalog]).trim())
  const extension = fileURLToPath(new URL('Jumpmaster-MCP.mcpb', release))
  assert.deepEqual(readFileSync(extension), readFileSync(join(app, 'Contents/Resources/Jumpmaster-MCP.mcpb')))
  assert.deepEqual(readFileSync(settings.command), readFileSync(join(bundle, 'Contents/MacOS/Jumpmaster')))
  assert.doesNotMatch(run('otool', ['-L', settings.command]), /LocalAuthentication\.framework/,
    'Jumpmaster recovery should only use the confirmation dialog')
  run('unzip', ['-q', extension])
  const manifest = JSON.parse(readFileSync(join(scratch, 'manifest.json')))
  assert.equal(manifest.name, 'jumpmaster-mcp')
  assert.equal(manifest.display_name, 'Jumpmaster MCP')
  assert.equal(manifest.server.entry_point, 'jumpmaster-mcp')
  assert.equal(manifest.server.mcp_config.command, '${__dirname}/jumpmaster-mcp')
  assert.equal(run('plutil', ['-extract', 'CFBundleIdentifier', 'raw', join(app, 'Contents/Info.plist')]).trim(), 'local.jumpmaster.mcp')
  const launcher = join(scratch, manifest.server.entry_point)
  const helper = '/Applications/Claude.app/Contents/Helpers/disclaimer'
  const viaClaude = existsSync(helper)
    ? { command: helper, args: ['--pgroup', '--', launcher] }
    : { command: launcher, args: [] }
  const [a, b] = InMemoryTransport.createLinkedPair()
  await createServer().connect(a)
  const expected = await (await connect(b)).listTools()
  assert.deepEqual(JSON.parse(readFileSync(catalog, 'utf8')).tools, JSON.parse(JSON.stringify(expected.tools)))
  // Keep both clients connected. Tool calls themselves now require exclusive access.
  const result = []
  for (const [index, options] of [settings, viaClaude].entries()) {
    const client = await connect(new StdioClientTransport({ ...options, cwd: '/' }))
    assert.equal(client.getServerVersion().name, manifest.name)
    assert.equal(client.getServerVersion().version, manifest.version)
    await client.ping()
    const list = await client.listTools()
    assert.deepEqual(list.tools.map(tool => tool.name).sort(),
      ['dismiss', 'hide', 'open', 'read', 'reset', 'run', 'status', 'steer', 'stop', 'wait'].map(action => 'jumpmaster_' + action))
    assert.deepEqual(list.tools, JSON.parse(JSON.stringify(expected.tools)))
    const call = (name, args) => client.callTool({ name: 'jumpmaster_' + name, arguments: args })
    const status = await call('status', {})
    assert.ok(!status.isError)
    assert.equal(status.structuredContent.state.installed, true)
    assert.ok(status.structuredContent.reservation)
    assert.deepEqual(status.structuredContent.state.notices, [])
    assert.equal(status.structuredContent.task, undefined)
    assert.equal(Object.hasOwn(status.structuredContent.state, 'draft'), false)
    assert.deepEqual(status.structuredContent, JSON.parse(status.content[0].text))
    for (const [name, args] of [
      ['reset', {}], ['reset', { action: 'force' }], ['reset', { action: 'restart_idle', approved: true }],
      ['open', { verify_input: 1 }], ['open', { verify_input: null }], ['open', { verify_input: 'true' }],
      ['open', { draft: null }], ['open', { draft: 1 }], ['open', { draft: '  ' }],
      ['open', { draft: 'test', verify_input: true }], ['open', { draft: 'x'.repeat(8001) }],
      ['hide', { force: true }], ['dismiss', {}], ['dismiss', { message_id: 'abc' }],
      ['dismiss', { message_id: 'a'.repeat(24), x: 1 }], ['dismiss', { message_id: 123 }],
      ['stop', {}], ['steer', { instruction: 'x' }], ['wait', {}], ['status', { run_id: 2 }],
      ['run', {}], ['run', { instruction: ' ' }], ['steer', { instruction: '\0' }],
      ['run', { instruction: 'x'.repeat(8001) }], ['read', { include_images: 0 }],
      ['wait', { wait_seconds: true }], ['wait', { wait_seconds: 0 }], ['wait', { wait_seconds: 1.5 }],
      ['wait', { wait_seconds: 91 }], ['wait', { run_id: null }], ['status', { extra: 1 }]
    ]) {
      const failure = await call(name, args)
      assert.equal(failure.isError, true)
      assert.equal(JSON.parse(failure.content[0].text).code, 'invalid_arguments')
    }
    const missing = await call('wait', { wait_seconds: 1, run_id: 'deadbeef-b2a3-4f09-8051-2cfd30a297be' })
    assert.equal(JSON.parse(missing.content[0].text).code, 'unknown_run')
    const { accessibility, screenRecording } = status.structuredContent.state
    if (!screenRecording) {
      const denied = await call('read', {})
      assert.equal(JSON.parse(denied.content[0].text).code, 'screen_recording_required')
    }
    console.log(index ? (existsSync(helper) ? 'Claude launcher and MCPB' : 'MCPB') : 'Config',
      list.tools.length, 'tools', { accessibility, screenRecording })
    result.push({ accessibility, screenRecording })
  }
  assert.deepEqual(result[0], result[1])
  const { state } = JSON.parse(run(settings.command, ['--doctor']))
  assert.equal(result[0].accessibility, state.accessibility)
  assert.equal(result[0].screenRecording, state.screenRecording)
  console.log('Verified signatures, matching schemas, two independent connections and input validation.')
} finally {
  await Promise.allSettled(clients.map(client => client.close()))
  rmSync(scratch, { recursive: true, force: true })
}
