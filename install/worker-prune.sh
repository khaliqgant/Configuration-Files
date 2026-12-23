#!/usr/bin/env bash
# Audits an existing worker Mac for coordinator-only UI apps, their Login Items and
# their per-user LaunchAgents, and optionally removes them.
#
#   bash install/worker-prune.sh            dry run (default): list what would go
#   bash install/worker-prune.sh --apply    remove; needs the worker profile
#
# Candidates come from Brewfile.coordinator (cask app-bundle comments and App Store names).
# LaunchAgents in ~/Library/LaunchAgents match a candidate app's vendor bundle-id prefix.
# Removal is reversible: Homebrew casks are uninstalled (reinstall with apps.sh), other
# apps go to the Trash, LaunchAgent plists are booted out and moved to
# ~/.local/state/configuration-files/worker-prune/<time>/.
#
# Keep list (case-insensitive substring match against app name, cask, bundle id, Login
# Item name or LaunchAgent label), combined from:
#   - the built-in defaults below (machine workloads and worker tools)
#   - WORKER_KEEP="Xcode, codexgate" in the environment or ~/.config/machine-profile.env
#   - a host allowlist file, one pattern per line (# comments allowed):
#     ~/.config/worker-keep.txt or $WORKER_KEEP_FILE
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=lib/profile.sh
source "$root/install/lib/profile.sh"

apps_dir=${WORKER_PRUNE_APPS_DIR:-/Applications}
agents_dir=$HOME/Library/LaunchAgents
trash=${WORKER_PRUNE_TRASH:-$HOME/.Trash}
backup=$HOME/.local/state/configuration-files/worker-prune/$(date +%Y%m%d-%H%M%S)
keep_file=${WORKER_KEEP_FILE:-$HOME/.config/worker-keep.txt}
default_keep="xcode agentrelay agent-relay aside tailscale 1password docker openclaw miya codexgate codex khaliqgant homebrew ai-hist"
# Vendors whose bundle-id prefix is shared with worker tools; never match LaunchAgents by them.
shared_vendors=" com.apple com.openai com.anthropic com.github "

apply=0
case "${1:-}" in
  ''|--dry-run) ;;
  --apply) apply=1 ;;
  *) echo "Usage: bash install/worker-prune.sh [--dry-run|--apply]" >&2; exit 2 ;;
esac
profile=$(resolve_profile "") || exit 2
if [[ $apply -eq 1 && "$profile" != worker ]]; then
  echo "Refusing --apply: this Mac's profile is '$profile'. Set MACHINE_PROFILE=worker in $machine_profile_env first." >&2
  exit 1
fi

lower() { printf '%s' "$*" | tr '[:upper:]' '[:lower:]'; }

keep_patterns=()
add_keep() {
  local p
  for p in $(printf '%s' "$1" | tr ',' ' '); do keep_patterns+=("$(lower "$p")"); done
}
add_keep "$default_keep"
add_keep "${WORKER_KEEP:-$(profile_env_value WORKER_KEEP)}"
if [[ -r "$keep_file" ]]; then
  while IFS= read -r line; do
    line=${line%%#*}
    line=$(printf '%s' "$line" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    [[ -z "$line" ]] || keep_patterns+=("$(lower "$line")")
  done < "$keep_file"
fi

# kept_by TEXT... -> prints the first keep pattern found in any TEXT; fails if none.
kept_by() {
  local text p
  text=$(lower "$*")
  for p in "${keep_patterns[@]}"; do
    [[ "$text" == *"$p"* ]] && { echo "$p"; return 0; }
  done
  return 1
}

bundle_id() { defaults read "$1/Contents/Info" CFBundleIdentifier 2>/dev/null || true; }

# Coordinator apps as "token|App Name.app" from Brewfile.coordinator.
coordinator_apps() {
  sed -n "s/^cask '\([^']*\)'.* # \(.*\.app\)\$/\1|\2/p" "$root/Brewfile.coordinator"
  sed -n "s/^mas '\([^']*\)'.*/mas|\1.app/p" "$root/Brewfile.coordinator"
}

mode=dry-run
[[ $apply -eq 0 ]] || mode=apply
echo "worker-prune ($mode, profile $profile). Keep: ${keep_patterns[*]}"
found=0
vendors=' '
app_names=()

echo ""
echo "Apps in $apps_dir"
while IFS='|' read -r token app; do
  [[ -n "$app" ]] || continue
  app_names+=("${app%.app}")
  path="$apps_dir/$app"
  [[ -d "$path" ]] || continue
  bid=$(bundle_id "$path")
  if pattern=$(kept_by "$app" "$token" "$bid"); then
    echo "  keep    $app (matches '$pattern')"
    continue
  fi
  found=$((found + 1))
  vendor=$(printf '%s' "$bid" | cut -d. -f1-2)
  [[ -z "$vendor" || "$shared_vendors" == *" $vendor "* ]] || vendors="$vendors$vendor "
  echo "  remove  $app (${token}${bid:+, $bid})"
  [[ $apply -eq 1 ]] || continue
  [[ -z "$bid" ]] || osascript -e "quit app id \"$bid\"" >/dev/null 2>&1 || true
  if [[ "$token" != mas ]] && command -v brew >/dev/null && brew list --cask "$token" >/dev/null 2>&1; then
    brew uninstall --cask "$token"
  else
    mkdir -p "$trash"
    mv "$path" "$trash/$app.$(date +%s)"
  fi
done < <(coordinator_apps)

echo ""
echo "LaunchAgents in $agents_dir"
if [[ -d "$agents_dir" ]]; then
  for plist in "$agents_dir"/*.plist; do
    [[ -e "$plist" ]] || continue
    label=$(basename "$plist" .plist)
    vendor=$(printf '%s' "$label" | cut -d. -f1-2)
    [[ "$vendors" == *" $vendor "* ]] || continue
    if pattern=$(kept_by "$label"); then
      echo "  keep    $label (matches '$pattern')"
      continue
    fi
    found=$((found + 1))
    echo "  remove  $label"
    [[ $apply -eq 1 ]] || continue
    launchctl bootout "gui/$(id -u)/$label" >/dev/null 2>&1 || true
    mkdir -p "$backup"
    mv "$plist" "$backup/"
  done
fi

echo ""
echo "Login Items"
login_items=$(osascript -e 'tell application "System Events" to get the name of every login item' 2>/dev/null || true)
if [[ -z "$login_items" ]]; then
  echo "  (none listed; System Events may need Automation permission for this terminal)"
else
  while IFS= read -r item; do
    item=$(printf '%s' "$item" | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
    [[ -n "$item" ]] || continue
    match=0
    for name in "${app_names[@]}"; do
      [[ "$(lower "$item")" == "$(lower "$name")" ]] && match=1
    done
    [[ $match -eq 1 ]] || continue
    if pattern=$(kept_by "$item"); then
      echo "  keep    $item (matches '$pattern')"
      continue
    fi
    found=$((found + 1))
    echo "  remove  $item"
    [[ $apply -eq 1 ]] || continue
    osascript -e "tell application \"System Events\" to delete login item \"$item\"" >/dev/null ||
      echo "  WARN: could not remove Login Item $item" >&2
  done < <(printf '%s\n' "$login_items" | tr ',' '\n')
fi

echo ""
if [[ $apply -eq 1 ]]; then
  echo "Removed $found item(s). LaunchAgent backups: $backup"
else
  echo "$found item(s) would be removed. Add patterns to WORKER_KEEP or $keep_file to keep them,"
  echo "then run: bash install/worker-prune.sh --apply"
fi
