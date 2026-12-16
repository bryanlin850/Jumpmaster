#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist/native
zip -q -X -FS dist/native/Jumpmaster-Source.zip LICENSE README.md BUILD_PROMPT.md NATIVE.md PREVIEW.md .gitignore \
  package.json package-lock.json manifest.json native/*.swift native/Info.plist native/jumpmaster-mcp native/ClientLogos/* scripts/* src/* tests/*
unzip -tq dist/native/Jumpmaster-Source.zip
