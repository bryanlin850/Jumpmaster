#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# Zip Unix mode bits so both the launcher and the Swift executable remain runnable.
cp manifest.json dist/
cp node_modules/@modelcontextprotocol/sdk/LICENSE dist/LICENSE-mcp-sdk
cp node_modules/zod/LICENSE dist/LICENSE-zod
(
    cd dist
    zip -q -X -FS jumpmaster-mcp.mcpb manifest.json jumpmaster-mcp jumpmaster-bridge server.mjs LICENSE-*
    unzip -tq jumpmaster-mcp.mcpb
)
