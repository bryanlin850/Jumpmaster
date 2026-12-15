#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out=dist/preview
mkdir -p "$out"
# Compile independently so a preview build never replaces the stable helper.
xcrun swiftc -target "$(uname -m)-apple-macosx26.0" -O -warnings-as-errors src/*.swift -o "$out/jumpmaster-bridge"
./node_modules/.bin/esbuild src/server.mjs --platform=node --target=node22 --bundle --format=esm \
    --define:process.env.JUMPMASTER_TASK_MONITOR='"1"' \
    --banner:js='import {createRequire as _createRequire} from "node:module";const require=_createRequire(import.meta.url);' \
    --legal-comments=linked --outfile="$out/server.mjs"
install -m 755 scripts/launcher "$out/jumpmaster-mcp"
"$out/jumpmaster-mcp" --config > "$out/mcp.json"
"$out/jumpmaster-mcp" --doctor
node --input-type=module <<'JS'
import { readFileSync, writeFileSync } from 'node:fs'
const manifest = JSON.parse(readFileSync('manifest.json'))
manifest.name = 'jumpmaster-mcp-preview'
manifest.display_name = 'Jumpmaster MCP (Task Monitor Preview)'
manifest.version = '1.5.0-preview.1'
manifest.long_description += ' Experimental read-only access to local Skydive task metadata for matching submissions. Disable the standard extension before testing this one.'
writeFileSync('dist/preview/manifest.json', JSON.stringify(manifest, null, 2))
JS
cp node_modules/@modelcontextprotocol/sdk/LICENSE "$out/LICENSE-mcp-sdk"
cp node_modules/zod/LICENSE "$out/LICENSE-zod"
(
  cd "$out"
  zip -q -X -FS jumpmaster-mcp-preview.mcpb manifest.json jumpmaster-mcp jumpmaster-bridge server.mjs LICENSE-*
  unzip -tq jumpmaster-mcp-preview.mcpb
)
