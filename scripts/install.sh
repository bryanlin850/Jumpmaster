#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
dest="$HOME/.local/share/jumpmaster-mcp"
wrapper="$HOME/.local/bin/jumpmaster-mcp-node"
if [[ -e "$wrapper" || -L "$wrapper" ]]; then
    if ! grep -q '^# jumpmaster-mcp-node local launcher$' "$wrapper"; then
        echo "A different executable already exists at $wrapper. The dist build remains usable." >&2
        exit 1
    fi
fi
mkdir -p "$dest" "$HOME/.local/bin"
install -m 755 dist/jumpmaster-mcp dist/jumpmaster-bridge "$dest/"
install -m 644 dist/server.mjs "$dest/"
cat > "$wrapper" <<'LAUNCHER'
#!/bin/sh
# jumpmaster-mcp-node local launcher
export JUMPMASTER_LAUNCHER="$HOME/.local/bin/jumpmaster-mcp-node"
exec "$HOME/.local/share/jumpmaster-mcp/jumpmaster-mcp" "$@"
LAUNCHER
chmod 700 "$wrapper"
"$wrapper" --config > dist/mcp.json
"$wrapper" --doctor
echo "Local MCP command: $wrapper"
