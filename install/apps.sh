#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
dry=${dry:-}
case "${1:-}" in
  --casks-only|--check|--list|--plan|'') mode=${1:-} ;;
  *) echo "Usage: bash install/apps.sh [--casks-only|--check|--list|--plan]" >&2; exit 2 ;;
esac
for prefix in /opt/homebrew /usr/local; do
  if [[ -x "$prefix/bin/brew" ]]; then eval "$("$prefix/bin/brew" shellenv)"; break; fi
done
if ! command -v brew >/dev/null; then
  if [[ -n "$dry" ]]; then echo "Install Homebrew"; echo "brew bundle install --no-upgrade --file=$root/Brewfile"; exit 0
  elif [[ "$mode" == --check || "$mode" == --list || "$mode" == --plan ]]; then echo 'Homebrew required' >&2; exit 1
  else
    installer=$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)
    /bin/bash -c "$installer"
    exec bash "$0" "$@"
  fi
fi
export HOMEBREW_CASK_OPTS="--appdir=/Applications"
file="$root/Brewfile"
if [[ "$mode" == --casks-only ]]; then
  file=$(mktemp)
  trap 'rm -f "$file"' EXIT
  grep '^cask ' "$root/Brewfile" > "$file"
fi
if [[ "$mode" == --list ]]; then exec brew bundle list --file="$file" --all; fi
# Do not overwrite an existing vendor/MDM installation or misreport it as managed.
installed=$(brew list --cask)
skip=${HOMEBREW_BUNDLE_CASK_SKIP:-}
while IFS="'" read -r kind token note; do
  [[ "$kind" == 'cask ' ]] || continue
  if grep -Fxq "${token##*/}" <<< "$installed"; then
    [[ "$mode" != --plan ]] || echo "managed $token"
  elif [[ "$token" == azure-cli && -x "$(brew --prefix)/bin/az" ]]; then
    echo "external azure-cli (existing az)"
    skip="$skip $token"
  elif [[ "$note" == ' # '* && -d "/Applications/${note# *# }" ]]; then
    echo "external $token (${note# *# })"
    skip="$skip $token"
  else
    [[ "$mode" != --plan ]] || echo "missing $token"
  fi
done < "$file"
export HOMEBREW_BUNDLE_CASK_SKIP="$skip"
case "$mode" in
  --plan) exit 0 ;;
  --check) exec brew bundle check --no-upgrade --verbose --file="$file" ;;
esac
$dry brew bundle install --no-upgrade --file="$file"
