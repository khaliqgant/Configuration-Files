#!/usr/bin/env bash
# Installs and verifies the Aside CLI, installs the aside-browser skill into the local
# coding agents, adds the hosted Agent Relay MCP server to Aside, and prints the one-time
# sign-ins that only a person can do.
# Run by bash install/run.sh --profile=worker (step aside). Safe to re-run.
#   bash install/aside-setup.sh              full setup, then the checklist
#   bash install/aside-setup.sh --checklist  only print the remaining checklist
set -euo pipefail
umask 077
dry=${dry:-}
aside_home=${ASIDE_HOME:-$HOME/.aside}
mcp_name=agent-relay
mcp_url=${AGENT_RELAY_MCP_URL:-https://agentrelay.com/cloud/api/v1/mcp/shared-sessions}
cli_installer=https://releases.aside.com/install.sh

checklist() {
  cat <<EOF

Aside: remaining one-time steps on this Mac (Screen Sharing is fine)
  [ ] 1. Open Aside and sign in with Google. Verify: aside account status
  [ ] 2. In Aside Settings, link a model provider: a Claude, ChatGPT or Grok account,
         or an Aside Pro plan.
  [ ] 3. Settings > Developers > Skill & MCP: on the '$mcp_name' server
         ($mcp_url) click Connect and approve the Agent Relay sign-in in the browser.
         If Aside turned the server off while it was unauthenticated, turn it back on.
  [ ] 4. Optional (Pro or Max): Settings > Developers > Allow remote sessions on this
         machine, so remote agents can use this Mac with: aside host use <device>
Re-run bash install/aside-setup.sh after step 1 if the MCP server was not added yet.
EOF
}

case "${1:-}" in
  '') ;;
  --checklist) checklist; exit 0 ;;
  *) echo "Usage: bash install/aside-setup.sh [--checklist]" >&2; exit 2 ;;
esac

if [[ -n "$dry" ]]; then
  echo "Install the aside CLI from $cli_installer if missing, then aside --version"
  echo "aside skills install"
  echo "Add MCP server '$mcp_name' ($mcp_url, auth auto) to $aside_home/u/*/settings.json"
  checklist
  exit 0
fi

export PATH="$HOME/.local/bin:$PATH"
if ! command -v aside >/dev/null; then
  echo "Installing the Aside CLI"
  bash -c "curl -fsSL $cli_installer | bash"
  hash -r
fi
command -v aside >/dev/null || { echo "aside CLI not found after install (expected in ~/.local/bin)." >&2; exit 1; }
echo "aside CLI: $(aside --version 2>/dev/null | head -1)"

echo "Installing the aside-browser skill into detected coding agents"
aside skills install || echo "  WARN: aside skills install failed; re-run it after signing in to Aside." >&2

# Aside keeps MCP servers per local account in ~/.aside/u/<n>/settings.json and reads
# them when the app starts, so quit the app while editing and reopen it afterwards.
shopt -s nullglob
settings_files=("$aside_home"/u/*/settings.json)
if [[ ${#settings_files[@]} -eq 0 ]]; then
  echo "No Aside account settings yet: open Aside and sign in (checklist step 1), then re-run this script."
else
  command -v jq >/dev/null || { echo "jq is required (Brewfile.base installs it)." >&2; exit 1; }
  reopen=0
  if pgrep -x Aside >/dev/null 2>&1; then
    osascript -e 'quit app "Aside"' >/dev/null 2>&1 || true
    for _ in $(seq 1 20); do pgrep -x Aside >/dev/null 2>&1 || break; sleep 0.5; done
    reopen=1
  fi
  for settings in "${settings_files[@]}"; do
    if jq -e --arg name "$mcp_name" --arg url "$mcp_url" \
      '.mcp.servers[$name] | .url == $url and .auth.type == "auto" and .transport == "streamable-http"' \
      "$settings" >/dev/null 2>&1; then
      echo "Aside MCP server '$mcp_name' already configured in $settings"
      continue
    fi
    cp -p "$settings" "$settings.bak-$(date +%Y%m%d%H%M%S)"
    tmp=$(mktemp "$settings.XXXXXX")
    jq --arg name "$mcp_name" --arg url "$mcp_url" \
      '.mcp.servers[$name] = ((.mcp.servers[$name] // {}) + {transport: "streamable-http", url: $url, auth: {type: "auto"}, enabled: true})' \
      "$settings" > "$tmp"
    chmod 600 "$tmp"
    mv "$tmp" "$settings"
    echo "Added Aside MCP server '$mcp_name' to $settings"
  done
  [[ $reopen -eq 0 ]] || open -a Aside || true
fi

aside account status 2>/dev/null | head -3 || true
checklist
