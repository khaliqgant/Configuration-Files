#!/usr/bin/env bash
# Exercises install/worker-prune.sh against a fake /Applications, LaunchAgents and
# stub defaults, osascript, launchctl and brew commands.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp/home PATH="$tmp/bin:$PATH"
export WORKER_PRUNE_APPS_DIR=$tmp/Applications MACHINE_PROFILE_ENV=$HOME/.config/machine-profile.env
unset MACHINE_PROFILE WORKER_KEEP WORKER_KEEP_FILE
mkdir -p "$tmp/bin" "$HOME/.config" "$HOME/Library/LaunchAgents" "$WORKER_PRUNE_APPS_DIR"

app() { mkdir -p "$WORKER_PRUNE_APPS_DIR/$1/Contents"; echo "$2" > "$WORKER_PRUNE_APPS_DIR/$1/Contents/bundle-id"; }
app 'Slack.app' com.tinyspeck.slackmacgap
app 'Spotify.app' com.spotify.client
app 'Google Chrome.app' com.google.Chrome
app 'ChatGPT.app' com.openai.chat
app 'Docker.app' com.docker.docker
app 'Xcode.app' com.apple.dt.Xcode
app 'Aside.app' com.aside.app
for label in com.spotify.webhelper com.google.keystone.agent com.openai.codexgate com.khaliqgant.aw-disk-cleanup com.tinyspeck.slackmacgap.helper; do
  touch "$HOME/Library/LaunchAgents/$label.plist"
done

cat > "$tmp/bin/defaults" <<'SH'
#!/bin/bash
[[ "$1" == read && -f "${2%/Info}/bundle-id" ]] && cat "${2%/Info}/bundle-id"
SH
cat > "$tmp/bin/osascript" <<'SH'
#!/bin/bash
case "$2" in
  *'get the name of every login item'*) echo 'Spotify, Slack, Tailscale, Docker' ;;
  *) echo "osascript $2" >> "$HOME/actions.log" ;;
esac
SH
cat > "$tmp/bin/launchctl" <<'SH'
#!/bin/bash
echo "launchctl $*" >> "$HOME/actions.log"
SH
cat > "$tmp/bin/brew" <<'SH'
#!/bin/bash
case "$1 $2 $3" in
  "list --cask slack") exit 0 ;;
  "list --cask "*) exit 1 ;;
  "uninstall --cask "*) echo "brew uninstall $3" >> "$HOME/actions.log"; rm -rf "$WORKER_PRUNE_APPS_DIR/Slack.app" ;;
esac
SH
chmod +x "$tmp/bin/"*

# Per-host keep list: the env file keeps Spotify, the host allowlist keeps Chrome.
printf 'MACHINE_PROFILE=worker\nWORKER_KEEP="Spotify, codexgate"\n' > "$MACHINE_PROFILE_ENV"
printf '# this host runs browser tests\nGoogle Chrome\n' > "$HOME/.config/worker-keep.txt"

out=$(bash "$root/install/worker-prune.sh")
grep -q 'remove  Slack.app' <<< "$out"
grep -q 'remove  ChatGPT.app' <<< "$out"
grep -q 'remove  com.tinyspeck.slackmacgap.helper' <<< "$out"
grep -q 'remove  Slack$' <<< "$out"
grep -q "keep    Spotify.app (matches 'spotify')" <<< "$out"
grep -q "keep    Google Chrome.app (matches 'google chrome')" <<< "$out"
grep -q "keep    Docker.app (matches 'docker')" <<< "$out"
if grep -Eq 'remove  .*(Xcode|Aside|codexgate|aw-disk-cleanup|keystone|Tailscale|Docker|Spotify)' <<< "$out"; then
  echo "FAIL: dry run would remove a kept or worker item"; echo "$out"; exit 1
fi
[[ ! -e "$HOME/actions.log" ]] || { echo "FAIL: dry run changed something"; exit 1; }
[[ -d "$WORKER_PRUNE_APPS_DIR/Slack.app" ]]

bash "$root/install/worker-prune.sh" --apply >/dev/null
[[ ! -e "$WORKER_PRUNE_APPS_DIR/Slack.app" ]]
grep -q 'brew uninstall slack' "$HOME/actions.log"
[[ ! -e "$WORKER_PRUNE_APPS_DIR/ChatGPT.app" ]]
ls "$HOME/.Trash" | grep -q '^ChatGPT.app\.'
[[ ! -e "$HOME/Library/LaunchAgents/com.tinyspeck.slackmacgap.helper.plist" ]]
ls "$HOME/.local/state/configuration-files/worker-prune/"*/com.tinyspeck.slackmacgap.helper.plist >/dev/null
grep -q 'launchctl bootout gui/.*/com.tinyspeck.slackmacgap.helper' "$HOME/actions.log"
grep -q 'delete login item "Slack"' "$HOME/actions.log"
for kept in Xcode.app Aside.app Spotify.app 'Google Chrome.app' Docker.app; do
  [[ -d "$WORKER_PRUNE_APPS_DIR/$kept" ]] || { echo "FAIL: removed $kept"; exit 1; }
done
for kept in com.openai.codexgate com.khaliqgant.aw-disk-cleanup com.spotify.webhelper com.google.keystone.agent; do
  [[ -e "$HOME/Library/LaunchAgents/$kept.plist" ]] || { echo "FAIL: removed $kept"; exit 1; }
done

# --apply refuses on a coordinator.
if MACHINE_PROFILE=coordinator bash "$root/install/worker-prune.sh" --apply >/dev/null 2>&1; then
  echo "FAIL: --apply ran on a coordinator"; exit 1
fi
if bash "$root/install/worker-prune.sh" --yes >/dev/null 2>&1; then echo "FAIL: accepted --yes"; exit 1; fi
echo 'Worker prune tests passed'
