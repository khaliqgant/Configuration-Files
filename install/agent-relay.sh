#!/usr/bin/env bash
# Installs Agent Relay Desktop (checksum-verified release DMG) and the agent-relay CLI on
# a worker Mac, installs the setting-up-agent-relay-desktop skill for Claude Code and
# Codex, and starts the device sign-in when install/worker-tokens.sh restored a workspace.
# Run by bash install/run.sh --profile=worker (step agent-relay). Safe to re-run.
set -euo pipefail
umask 022
dry=${dry:-}
release=${AGENT_RELAY_RELEASE_URL:-https://github.com/AgentWorkforce/relay-desktop-releases/releases/latest/download}
app="/Applications/Agent Relay.app"
workspace_file=$HOME/.config/worker-tokens/relay-workspace
skill=setting-up-agent-relay-desktop

if [[ -n "$dry" ]]; then
  echo "Install $app from $release (SHA-256 and bundle id verified)"
  echo "npm install -g agent-relay"
  echo "npx prpm install @agent-relay/$skill --as claude --global -y"
  echo "Start Agent Relay device sign-in for the workspace in $workspace_file"
  exit 0
fi
[[ "$(uname -s)" == Darwin ]] || { echo "Agent Relay Desktop install is macOS-only here." >&2; exit 1; }

if [[ -d "$app" ]]; then
  echo "Agent Relay Desktop already installed, skipping download"
else
  case "$(uname -m)" in
    arm64) arch=arm64 ;;
    x86_64) arch=x64 ;;
    *) echo "Unsupported Mac architecture: $(uname -m)" >&2; exit 2 ;;
  esac
  tmp=$(mktemp -d)
  chmod 700 "$tmp"
  mount_point=''
  trap '[[ -z "$mount_point" ]] || hdiutil detach "$mount_point" >/dev/null 2>&1 || true; rm -rf "$tmp"' EXIT
  curl -fL "$release/AgentRelay-macOS-$arch.dmg" -o "$tmp/AgentRelay.dmg"
  curl -fL "$release/AgentRelay-macOS-$arch.dmg.sha256" -o "$tmp/AgentRelay.dmg.sha256"
  if ! (cd "$tmp" && sed "s#AgentRelay-macOS-$arch.dmg#AgentRelay.dmg#" AgentRelay.dmg.sha256 | shasum -a 256 --check -); then
    echo "Agent Relay checksum verification failed; refusing installation." >&2
    exit 1
  fi
  mount_point=$(hdiutil attach -nobrowse -readonly "$tmp/AgentRelay.dmg" | awk '/\/Volumes\// {sub(/^.*\/Volumes\//,"/Volumes/"); print; exit}')
  bundle_id=$(defaults read "$mount_point/Agent Relay.app/Contents/Info" CFBundleIdentifier 2>/dev/null || true)
  if [[ "$bundle_id" != com.agentrelay.desktop ]]; then
    echo "Downloaded app has unexpected bundle id '$bundle_id'; refusing installation." >&2
    exit 1
  fi
  ditto "$mount_point/Agent Relay.app" "$app"
fi
open -a "Agent Relay" || echo "  WARN: could not open Agent Relay" >&2

# The CLI is used for GitHub subscriptions and other integration commands.
export PATH="$HOME/.local/share/mise/shims:$PATH"
if command -v agent-relay >/dev/null && [[ "$(command -v agent-relay)" != /usr/bin/agent-relay ]]; then
  echo "agent-relay CLI already installed, skipping"
elif command -v npm >/dev/null; then
  npm install -g agent-relay
else
  echo "  WARN: npm not found; install Node with mise, then run: npm install -g agent-relay" >&2
fi

# The skill lets a Claude Code or Codex session on this Mac finish Relay setup itself.
if command -v npx >/dev/null; then
  npx prpm install "@agent-relay/$skill" --as claude --global -y || echo "  WARN: skill install failed" >&2
  if [[ -f "$HOME/.claude/skills/$skill/SKILL.md" ]]; then
    mkdir -p "$HOME/.codex/skills/$skill"
    install -m 0644 "$HOME/.claude/skills/$skill/SKILL.md" "$HOME/.codex/skills/$skill/SKILL.md"
  fi
fi

# Device sign-in. The approval itself is one click by a human on any phone or browser.
pointer=$HOME/.agentworkforce/desktop/relay-socket
socket=''
for _ in $(seq 1 30); do
  [[ -r "$pointer" ]] && socket=$(sed -n '1p' "$pointer")
  [[ -n "$socket" && -S "$socket" ]] && break
  socket=''
  sleep 1
done
if [[ -z "$socket" ]]; then
  echo "Agent Relay is installed but its socket is not up yet. Open the app, then re-run: bash install/agent-relay.sh"
  exit 0
fi
status=$(curl -fsS --unix-socket "$socket" http://relay/setup/status | jq -r '.data.sign_in // "unknown"' || echo unknown)
if [[ "$status" == signed_in ]]; then
  echo "Agent Relay is signed in."
elif [[ -s "$workspace_file" ]]; then
  payload=$(jq -nc --arg workspace "$(cat "$workspace_file")" '{workspace:$workspace}')
  if ! curl -fsS --unix-socket "$socket" -H 'Content-Type: application/json' -d "$payload" http://relay/setup/sign-in |
    jq -r '.data | if .status == "signed_in" then "Agent Relay signed in to workspace \(.workspace | if type == "object" then (.name // .id) else . end)."
      else "Approve this Mac in Agent Relay: \(.verification_url_complete // "\(.verification_url) code \(.user_code)")" end'; then
    echo "  WARN: Agent Relay sign-in request failed; finish sign-in with the $skill skill." >&2
  fi
else
  echo "No Agent Relay workspace restored (relay-workspace field). Finish sign-in with the $skill skill."
fi
