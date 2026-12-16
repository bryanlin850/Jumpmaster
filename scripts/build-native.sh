#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
out="$PWD/dist/native"
mkdir -p "$out"
stage="$(mktemp -d "${TMPDIR:-/tmp}/jumpmaster-build.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
app="$stage/Jumpmaster.app"
bin="$app/Contents/MacOS"
resources="$app/Contents/Resources"
mkdir -p "$bin" "$resources" "$stage/extension" "$stage/AppIcon.iconset"
cp native/Info.plist "$app/Contents/"
mkdir -p "$resources/ClientLogos"
cp native/ClientLogos/*.png native/ClientLogos/*.md native/ClientLogos/*.txt "$resources/ClientLogos/"
plutil -lint "$app/Contents/Info.plist"
node scripts/native-resources.mjs "$resources" "$stage/extension"
install -m 755 native/jumpmaster-mcp "$stage/extension/jumpmaster-mcp"
(
    cd "$stage/extension"
    zip -q -X "$resources/Jumpmaster-MCP.mcpb" manifest.json jumpmaster-mcp
    unzip -tq "$resources/Jumpmaster-MCP.mcpb"
)
xcrun swift scripts/MakeIcon.swift "$stage/AppIcon.iconset"
iconutil -c icns "$stage/AppIcon.iconset" -o "$resources/AppIcon.icns"
xcrun swiftc -target arm64-apple-macosx26.0 -D JUMPMASTER_NATIVE -O -warnings-as-errors src/*.swift native/*.swift -o "$bin/Jumpmaster"
codesign --force --options runtime --timestamp=none --sign "${SIGN_IDENTITY:--}" "$app"
codesign --verify --strict --deep --verbose=2 "$app"
ditto -c -k --keepParent --norsrc "$app" "$stage/Jumpmaster-Mac.zip"
cp "$resources/Jumpmaster-MCP.mcpb" "$out/"
mv "$stage/Jumpmaster-Mac.zip" "$out/"
if [[ "${1:-}" == --install ]]; then
    mkdir -p "$HOME/Applications" "$HOME/.local/bin"
    launcher="$HOME/.local/bin/jumpmaster-mcp"
    if [[ -e "$launcher" || -L "$launcher" ]]; then
        if [[ -L "$launcher" || ! -f "$launcher" ]] || ! grep -qx '# jumpmaster-mcp native launcher' "$launcher"; then
            echo "Existing command at $launcher was left untouched." >&2
            exit 1
        fi
    fi
    destination="$HOME/Applications/Jumpmaster.app"
    if [[ -e "$destination" ]]; then
        [[ ! -L "$destination" && "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$destination/Contents/Info.plist")" == local.jumpmaster.mcp ]] || {
            echo "A different app already exists at $destination" >&2; exit 1
        }
        [[ ! -e "$stage/old.app" ]]
        mv "$destination" "$stage/old.app"
    fi
    if ! mv "$app" "$destination"; then
        if [[ -d "$stage/old.app" ]]; then mv "$stage/old.app" "$destination"; fi
        exit 1
    fi
    install -m 700 native/jumpmaster-mcp "$launcher"
    "$launcher" --config > "$out/mcp.json"
    echo "Installed $destination"
fi
