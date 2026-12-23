#!/usr/bin/env bash
# Restores a worker Mac's tokens from 1Password. Nothing secret lives in this repository.
#
# Sign-in: export OP_SERVICE_ACCOUNT_TOKEN (a read-only service account scoped to the
# Worker Nodes vault, with no access to the runner vault "Fleet Runners") before
# running, or have an account that `op signin` can use.
#
# Reads the item "Worker Node Bootstrap" in the vault "Worker Nodes" (override with
# WORKER_TOKENS_VAULT / WORKER_TOKENS_ITEM, in the environment or in
# ~/.config/machine-profile.env). Every field is optional:
#   github-token     gh auth login --with-token, then gh auth setup-git (HTTPS git)
#   ssh-private-key  OpenSSH private key -> ~/.ssh/worker_ed25519, used for github.com
#   relay-workspace  Agent Relay workspace UUID used by install/agent-relay.sh to enroll
# plus the optional document "Worker Node env" (WORKER_TOKENS_ENV_DOCUMENT) holding
# `export NAME=value` lines for API keys -> ~/.config/worker-tokens/env.zsh, sourced from
# ~/.secrets.zsh. Every written file is mode 600 in a mode 700 directory.
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=lib/profile.sh
source "$root/install/lib/profile.sh"
home=${WORKER_TOKENS_HOME:-$HOME}
dir=$home/.config/worker-tokens
vault=${WORKER_TOKENS_VAULT:-$(profile_env_value WORKER_TOKENS_VAULT)}
vault=${vault:-Worker Nodes}
item=${WORKER_TOKENS_ITEM:-$(profile_env_value WORKER_TOKENS_ITEM)}
item=${item:-Worker Node Bootstrap}
env_doc=${WORKER_TOKENS_ENV_DOCUMENT:-$(profile_env_value WORKER_TOKENS_ENV_DOCUMENT)}
env_doc=${env_doc:-Worker Node env}
# Repo-admin runner credentials live in a separate vault with its own service account
# (install/worker-runner.sh); the shared worker restore must never read from it.
if [[ "$vault" == "${FLEET_RUNNER_VAULT:-Fleet Runners}" ]]; then
  echo "worker-tokens.sh must not read the runner vault '$vault'; it holds repo-admin credentials." >&2
  exit 2
fi

case "${1:-}" in
  '') ;;
  *) echo "Usage: bash install/worker-tokens.sh" >&2; exit 2 ;;
esac
if [[ -n ${dry:-} ]]; then
  echo "Restore worker tokens from 1Password vault '$vault', item '$item' (gh auth, SSH key, Agent Relay workspace)"
  echo "Restore API keys from document '$env_doc' into $dir/env.zsh"
  exit 0
fi
command -v op >/dev/null || { echo "1Password CLI (op) not found. Run bash install/apps.sh --profile=worker first." >&2; exit 1; }

if [[ -n ${OP_SERVICE_ACCOUNT_TOKEN:-} ]]; then
  echo "Using the 1Password service account from OP_SERVICE_ACCOUNT_TOKEN"
elif ! op whoami >/dev/null 2>&1; then
  echo "Signing in to 1Password (set OP_SERVICE_ACCOUNT_TOKEN to skip this prompt)"
  eval "$(op signin)"
fi
# Fails loudly when the vault, item or sign-in is wrong.
op item get "$item" --vault "$vault" --format json >/dev/null

mkdir -p "$dir"
chmod 700 "$dir"
stage=$(mktemp -d "$dir/restore.XXXXXX")
trap 'rm -rf "$stage"' EXIT
restored=()

# read_field FIELD FILE -> writes the field to FILE; returns 1 if the field is absent.
read_field() {
  op read "op://$vault/$item/$1" > "$2" 2>/dev/null && [[ -s "$2" ]] && chmod 600 "$2"
}

if read_field github-token "$stage/github-token"; then
  command -v gh >/dev/null || { echo "gh not found. Run bash install/apps.sh --profile=worker first." >&2; exit 1; }
  gh auth login --hostname github.com --git-protocol https --with-token < "$stage/github-token"
  gh auth setup-git --hostname github.com
  restored+=("GitHub CLI and git credentials")
fi

if read_field ssh-private-key "$stage/worker_ed25519"; then
  mkdir -p "$home/.ssh"
  chmod 700 "$home/.ssh"
  ssh-keygen -y -f "$stage/worker_ed25519" > "$stage/worker_ed25519.pub"
  mv "$stage/worker_ed25519" "$stage/worker_ed25519.pub" "$home/.ssh/"
  chmod 600 "$home/.ssh/worker_ed25519"
  chmod 644 "$home/.ssh/worker_ed25519.pub"
  touch "$home/.ssh/config"
  chmod 600 "$home/.ssh/config"
  if ! grep -Eq '^[[:space:]]*Host([[:space:]].*)?[[:space:]]github\.com([[:space:]]|$)' "$home/.ssh/config"; then
    printf '\nHost github.com\n    IdentityFile ~/.ssh/worker_ed25519\n    IdentitiesOnly yes\n' >> "$home/.ssh/config"
  fi
  # Pin GitHub's host keys from its authenticated API instead of trusting a first scan.
  if command -v gh >/dev/null && gh auth status --hostname github.com >/dev/null 2>&1 &&
    ! grep -q '^github\.com ' "$home/.ssh/known_hosts" 2>/dev/null; then
    gh api meta --jq '.ssh_keys[]' | sed 's/^/github.com /' >> "$home/.ssh/known_hosts"
  fi
  restored+=("SSH key ~/.ssh/worker_ed25519 for github.com")
fi

if read_field relay-workspace "$stage/relay-workspace"; then
  if ! grep -Eqx '[0-9A-Za-z-]+' "$stage/relay-workspace"; then
    echo "relay-workspace must be a single workspace id" >&2; exit 1
  fi
  mv "$stage/relay-workspace" "$dir/relay-workspace"
  restored+=("Agent Relay workspace for enrollment")
fi

if op document get "$env_doc" --vault "$vault" --out-file "$stage/env.zsh" >/dev/null 2>&1 && [[ -s "$stage/env.zsh" ]]; then
  if grep -Evq '^[[:space:]]*(#.*)?$|^(export[[:space:]]+)?[A-Za-z_][A-Za-z0-9_]*=' "$stage/env.zsh"; then
    echo "Document '$env_doc' must contain only NAME=value lines and comments" >&2; exit 1
  fi
  chmod 600 "$stage/env.zsh"
  mv "$stage/env.zsh" "$dir/env.zsh"
  line='[[ -f ~/.config/worker-tokens/env.zsh ]] && source ~/.config/worker-tokens/env.zsh'
  touch "$home/.secrets.zsh"
  chmod 600 "$home/.secrets.zsh"
  grep -Fqx "$line" "$home/.secrets.zsh" || echo "$line" >> "$home/.secrets.zsh"
  restored+=("API keys in ~/.config/worker-tokens/env.zsh")
fi

if [[ ${#restored[@]} -eq 0 ]]; then
  echo "Item '$item' has none of the expected fields (github-token, ssh-private-key, relay-workspace)." >&2
  exit 1
fi
echo "Restored from 1Password vault '$vault':"
printf '  - %s\n' "${restored[@]}"
