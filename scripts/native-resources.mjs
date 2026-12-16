import { writeFileSync, readFileSync } from 'node:fs'
import { join } from 'node:path'
import { Client } from '@modelcontextprotocol/sdk/client/index.js'
import { InMemoryTransport } from '@modelcontextprotocol/sdk/inMemory.js'
import { SUPPORTED_PROTOCOL_VERSIONS } from '@modelcontextprotocol/sdk/types.js'
import { createServer } from '../src/server.mjs'
import { checkpoint, match } from '../src/task-store.mjs'

const [resources, extension] = process.argv.slice(2)
const [a, b] = InMemoryTransport.createLinkedPair()
const client = new Client({ name: 'export-schemas', version: '1' })
await createServer().connect(a)
await client.connect(b)
const { tools } = await client.listTools()
const schema = { tools, instructions: client.getInstructions(), versions: SUPPORTED_PROTOCOL_VERSIONS }
writeFileSync(join(resources, 'protocol.json'), JSON.stringify(schema, null, 2))
await client.close()
writeFileSync(join(resources, 'checkpoint.sql'), checkpoint)
writeFileSync(join(resources, 'match.sql'), match)
const manifest = JSON.parse(readFileSync('manifest.json'))
manifest.name = 'jumpmaster-mcp'
manifest.display_name = 'Jumpmaster MCP'
manifest.version = '1.7.0'
manifest.long_description += ' Requires Jumpmaster.app in your Applications folder. Disable the previous unofficial connector before connecting this one.'
writeFileSync(join(extension, 'manifest.json'), JSON.stringify(manifest, null, 2))
