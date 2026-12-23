#!/usr/bin/env bash
# Exercises install/aside-setup.sh with a stub aside CLI and a fake ~/.aside tree.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
command -v jq >/dev/null || { echo 'SKIP: jq not installed'; exit 0; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp/home PATH="$tmp/bin:$PATH"
unset dry ASIDE_HOME AGENT_RELAY_MCP_URL
mkdir -p "$tmp/bin" "$HOME/.local/bin" "$HOME/.aside/u/1" "$HOME/.aside/u/2"
cat > "$HOME/.local/bin/aside" <<'SH'
#!/bin/bash
echo "aside $*" >> "$HOME/aside.log"
case "$1" in
  --version) echo '2.26.0' ;;
  account) echo 'Signed in' ;;
esac
SH
printf '#!/bin/bash\nexit 1\n' > "$tmp/bin/pgrep"
chmod +x "$HOME/.local/bin/aside" "$tmp/bin/pgrep"
echo '{"theme":"dark","mcp":{"servers":{"other":{"transport":"stdio","command":"x","enabled":true}},"toolInventoryMigrationVersion":3}}' > "$HOME/.aside/u/1/settings.json"
echo '{}' > "$HOME/.aside/u/2/settings.json"

out=$(bash "$root/install/aside-setup.sh")
bash "$root/install/aside-setup.sh" > "$tmp/second"
url=https://agentrelay.com/cloud/api/v1/mcp/shared-sessions
for n in 1 2; do
  jq -e --arg url "$url" '.mcp.servers["agent-relay"] == {transport: "streamable-http", url: $url, auth: {type: "auto"}, enabled: true}' \
    "$HOME/.aside/u/$n/settings.json" >/dev/null
done
jq -e '.theme == "dark" and .mcp.servers.other.command == "x" and .mcp.toolInventoryMigrationVersion == 3' "$HOME/.aside/u/1/settings.json" >/dev/null
grep -q "already configured" "$tmp/second"
[[ $(ls "$HOME/.aside/u/1" | grep -c 'settings.json.bak-') == 1 ]]
grep -q 'aside skills install' "$HOME/aside.log"
grep -q 'aside CLI: 2.26.0' <<< "$out"
for step in 'sign in with Google' 'Claude, ChatGPT or Grok' 'Aside Pro' 'click Connect' "$url"; do
  grep -Fq "$step" <<< "$out" || { echo "FAIL: checklist missing '$step'"; exit 1; }
done

# Before Aside's first sign-in there is no settings file: the script says so and still succeeds.
rm -rf "$HOME/.aside/u"
out=$(bash "$root/install/aside-setup.sh")
grep -q 'No Aside account settings yet' <<< "$out"
out=$(bash "$root/install/aside-setup.sh" --checklist)
grep -q 'aside account status' <<< "$out"
if bash "$root/install/aside-setup.sh" --bogus >/dev/null 2>&1; then echo 'FAIL: accepted --bogus'; exit 1; fi
echo 'Aside setup tests passed'
