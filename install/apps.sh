#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
dry=${dry:-}
# shellcheck source=lib/profile.sh
source "$root/install/lib/profile.sh"
usage() { echo "Usage: bash install/apps.sh [--profile=worker|coordinator] [--casks-only|--check|--list|--plan]" >&2; exit 2; }
mode=''
profile_arg=''
for arg in "$@"; do
  case "$arg" in
    --casks-only|--check|--list|--plan) [[ -z "$mode" ]] || usage; mode=$arg ;;
    --profile=*) profile_arg=${arg#--profile=}; [[ -n "$profile_arg" ]] || usage ;;
    *) usage ;;
  esac
done
profile=$(resolve_profile "$profile_arg") || exit 2
read -r -a brewfiles <<< "$(brewfiles_for "$profile")"
for prefix in /opt/homebrew /usr/local; do
  if [[ -x "$prefix/bin/brew" ]]; then eval "$("$prefix/bin/brew" shellenv)"; break; fi
done
if ! command -v brew >/dev/null; then
  if [[ -n "$dry" ]]; then
    echo "Install Homebrew"
    echo "brew bundle install --no-upgrade --file=<$profile profile: ${brewfiles[*]}>"
    exit 0
  elif [[ "$mode" == --check || "$mode" == --list || "$mode" == --plan ]]; then echo 'Homebrew required' >&2; exit 1
  else
    installer=$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)
    /bin/bash -c "$installer"
    exec bash "$0" "$@"
  fi
fi
export HOMEBREW_CASK_OPTS="--appdir=/Applications"
# A profile is Brewfile.base followed by Brewfile.<profile>, combined into one temporary
# Brewfile so taps declared in base apply to profile entries.
file=$(mktemp "${TMPDIR:-/tmp}/Brewfile.$profile.XXXXXX")
trap 'rm -f "$file"' EXIT
for name in "${brewfiles[@]}"; do
  if [[ "$mode" == --casks-only ]]; then
    grep '^cask ' "$root/$name" >> "$file" || true
  else
    cat "$root/$name" >> "$file"
  fi
done
echo "Profile $profile: ${brewfiles[*]}" >&2
if [[ "$mode" == --list ]]; then brew bundle list --file="$file" --all; exit; fi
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
  --check) brew bundle check --no-upgrade --verbose --file="$file"; exit ;;
esac
$dry brew bundle install --no-upgrade --file="$file"
