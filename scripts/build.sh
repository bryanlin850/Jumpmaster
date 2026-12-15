#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist
xcrun swiftc -target "$(uname -m)-apple-macosx26.0" -O -warnings-as-errors src/*.swift -o dist/jumpmaster-bridge
./node_modules/.bin/esbuild src/server.mjs --platform=node --target=node22 --bundle --format=esm \
    --banner:js='import {createRequire as _createRequire} from "node:module";const require=_createRequire(import.meta.url);' \
    --legal-comments=linked --outfile=dist/server.mjs
install -m 755 scripts/launcher dist/jumpmaster-mcp
dist/jumpmaster-mcp --config > dist/mcp.json
