#!/usr/bin/env bash
# Opt-in self-hosted GitHub Actions runners on a worker Mac mini. Every job runs in a
# fresh, disposable Tart guest (never on the Mac itself); see bin/fleet-runner-job.
#
#   bash install/worker-runner.sh install [--force-runner]   tart, runner tarballs, storage, wrapper
#   bash install/worker-runner.sh set-op-token                runner-only 1Password service-account token -> Keychain
#   bash install/worker-runner.sh verify-op-token             check that token reads only the "Fleet Runners" vault
#   bash install/worker-runner.sh add-slot SLOT --repo OWNER/NAME [--os macos|linux]
#        [--image OCI_IMAGE] [--cpu N] [--memory-mb N] [--op-ref op://...] [--force-runner]
#   bash install/worker-runner.sh prepare SLOT                pull the slot's guest image (external drive)
#   bash install/worker-runner.sh enable SLOT [--force-runner] start the LaunchAgent (registers runners!)
#   bash install/worker-runner.sh disable SLOT                stop the LaunchAgent, keep config
#   bash install/worker-runner.sh uninstall SLOT              disable and remove the slot
#   bash install/worker-runner.sh status [--check]            slots, LaunchAgents, storage
#
# install is run by: bash install/run.sh --profile=worker --runner. Nothing here registers
# a runner until `enable`, and nothing ever changes a repository's CI_*_RUNNER variables.
#
# Settings (environment or ~/.config/machine-profile.env, parsed, never sourced):
#   WORKER_EXTERNAL_VOLUME=/Volumes/T7   required; all images, clones, work and caches go here
#   WORKER_RUNNER_DENY_HOSTS="finn-mini" hosts that skip runners (default: finn-mini, iOS work)
#   WORKER_RUNNER_FORCE=1                same as --force-runner: ignore the deny list
set -euo pipefail
root_dir=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=lib/profile.sh
source "$root_dir/install/lib/profile.sh"
dry=${dry:-}
config_dir=${FLEET_RUNNER_CONFIG_DIR:-$HOME/.config/fleet-runner}
agents_dir=$HOME/Library/LaunchAgents
bin=$HOME/.local/bin/fleet-runner-job
label_prefix=com.khaliqgant.fleet-runner
RUNNER_VERSION=2.339.0
RUNNER_SHA_OSX=${FLEET_RUNNER_SHA_OSX:-663c02b9a236af59c56083952e19e0e8a92db6118f6dd6bb57f65bb40085d1a0}
RUNNER_SHA_LINUX=${FLEET_RUNNER_SHA_LINUX:-e129f0ffb318df105d5bfe077981e1e064fda500be5e9f115574f490d0e21429}
# Repo-admin runner credentials live in their own vault, read by a runner-only service
# account. The shared Worker Nodes account (worker-tokens.sh) must never see them.
runner_vault=${FLEET_RUNNER_VAULT:-Fleet Runners}
worker_vault=${WORKER_TOKENS_VAULT:-Worker Nodes}
default_op_ref="op://$runner_vault/Fleet Runner GitHub/credential"
softnet=${FLEET_RUNNER_SOFTNET:-/Library/PrivilegedHelperTools/fleet-runner/softnet}

usage() { sed -n '5,14p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
# file_value FILE KEY -> last KEY=value in FILE, unquoted (never sourced).
file_value() {
  [[ -r "$1" ]] || return 0
  sed -n "s/^$2=//p" "$1" | tail -1 | sed -e "s/^[\"']//" -e "s/[\"']\$//"
}
setting() { local v=${!1:-}; [[ -n "$v" ]] || v=$(profile_env_value "$1"); printf '%s' "$v"; }
host_name() {
  local h=${FLEET_RUNNER_HOSTNAME:-}
  [[ -n "$h" ]] || h=$(scutil --get LocalHostName 2>/dev/null || hostname -s)
  printf '%s' "$h" | tr '[:upper:]' '[:lower:]'
}
volume=$(setting WORKER_EXTERNAL_VOLUME); volume=${volume%/}
root=$volume/fleet-runner

force=0
[[ "$(setting WORKER_RUNNER_FORCE)" != 1 ]] || force=1

# host_allowed -> 0 if this host may run runners; prints why not otherwise.
host_allowed() {
  local host deny d
  host=$(host_name)
  deny=$(setting WORKER_RUNNER_DENY_HOSTS)
  deny=${deny:-finn-mini}
  for d in $(printf '%s' "$deny" | tr ',' ' ' | tr '[:upper:]' '[:lower:]'); do
    if [[ "$host" == "$d" ]]; then
      if [[ $force -eq 1 ]]; then echo "Host $host is on the runner deny list; continuing because of --force-runner/WORKER_RUNNER_FORCE=1."; return 0; fi
      echo "Host $host is on the runner deny list (WORKER_RUNNER_DENY_HOSTS=$deny). Skipping runner setup; pass --force-runner or set WORKER_RUNNER_FORCE=1 to override."
      return 1
    fi
  done
}

device_of() { df -P "$1" 2>/dev/null | awk 'NR==2{print $1}'; }
# volume_ok: WORKER_EXTERNAL_VOLUME is a mounted volume that is not the internal disk.
volume_ok() {
  if [[ -z "$volume" ]]; then
    echo "Set WORKER_EXTERNAL_VOLUME=/Volumes/<external drive> in $machine_profile_env first; runner data never goes on the internal disk." >&2
    return 1
  fi
  [[ -d "$volume" ]] || { echo "$volume is not mounted." >&2; return 1; }
  local dev
  dev=$(device_of "$volume")
  if [[ -z "$dev" || "$dev" == "$(device_of /)" || "$dev" == "$(device_of /System/Volumes/Data)" ]]; then
    echo "$volume is on the internal disk; choose a mounted external drive." >&2
    return 1
  fi
}

slot_ok() { [[ "$1" =~ ^[a-z0-9][a-z0-9-]{0,39}$ ]] || { echo "Slot names are lowercase letters, digits and dashes (e.g. sf-mini-relay)." >&2; exit 2; }; }
plist_for() { echo "$agents_dir/$label_prefix.$1.plist"; }

# Existing infra fleet daemons (AgentWorkforce/infra runners/macos-fleet) on this Mac.
legacy_daemons() { ls /Library/LaunchDaemons/com.agentworkforce.fleet-runner.*.plist 2>/dev/null || true; }

fetch_runner() { # OS SHA
  local file=$root/runner/actions-runner-$1-arm64-$RUNNER_VERSION.tar.gz
  if [[ -f "$file" ]] && [[ "$(shasum -a 256 "$file" | awk '{print $1}')" == "$2" ]]; then return 0; fi
  curl -fsSL -o "$file.part" "https://github.com/actions/runner/releases/download/v$RUNNER_VERSION/actions-runner-$1-arm64-$RUNNER_VERSION.tar.gz"
  if [[ "$(shasum -a 256 "$file.part" | awk '{print $1}')" != "$2" ]]; then rm -f "$file.part"; echo "Runner tarball digest mismatch ($1)." >&2; exit 1; fi
  mv "$file.part" "$file"
  chmod 644 "$file"
}

cmd_install() {
  if [[ -n "$dry" ]]; then
    host_allowed || return 0
    echo "Install tart (brew install cirruslabs/cli/tart) and Softnet (cirruslabs/cli/softnet)"
    echo "Create ${root:-<WORKER_EXTERNAL_VOLUME>/fleet-runner}/{tart-home,tmp,runner,state,slots} on the external drive (internal disk refused)"
    echo "Download actions-runner $RUNNER_VERSION (osx-arm64, linux-arm64; sha256-pinned) to the external drive"
    echo "install -m 0755 bin/fleet-runner-job $bin"
    echo "No runner is registered until: bash install/worker-runner.sh enable SLOT"
    return 0
  fi
  host_allowed || return 0
  volume_ok || exit 1
  [[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] || { echo "Runners need an Apple-silicon Mac." >&2; exit 1; }
  command -v brew >/dev/null || { echo "Homebrew required (bash install/apps.sh --profile=worker)." >&2; exit 1; }
  command -v tart >/dev/null || brew install cirruslabs/cli/tart
  command -v softnet >/dev/null || [[ -x "$(brew --prefix)/bin/softnet" ]] || brew install cirruslabs/cli/softnet
  (umask 077; mkdir -p "$root/tart-home" "$root/tmp" "$root/runner" "$root/state" "$root/slots")
  chmod 700 "$root"
  tmutil addexclusion -p "$root" >/dev/null 2>&1 || true
  fetch_runner osx "$RUNNER_SHA_OSX"
  fetch_runner linux "$RUNNER_SHA_LINUX"
  mkdir -p "$(dirname "$bin")" "$config_dir"
  chmod 700 "$config_dir"
  install -m 0755 "$root_dir/bin/fleet-runner-job" "$bin"
  echo "Runner tooling installed. Storage: $root ($(df -Pk "$root" | awk 'NR==2{print int($4/1048576)}') GiB free)"
  if ! [[ -u "$softnet" ]]; then
    cat <<EOF
One-time owner step: guests need Softnet for egress isolation (root-owned setuid helper):
  sudo install -d -o root -g wheel -m 755 $(dirname "$softnet")
  sudo install -o root -g staff -m 4750 "\$(brew --prefix)/bin/softnet" $softnet
EOF
  fi
  local legacy
  legacy=$(legacy_daemons)
  [[ -z "$legacy" ]] || echo "Note: infra fleet daemons already run here: $legacy. Retire them before enabling a slot for the same labels."
  cat <<EOF
Next (each is explicit; nothing registers until enable):
  bash install/worker-runner.sh set-op-token      # runner-only service account ('$runner_vault')
  bash install/worker-runner.sh add-slot <host>-<repo> --repo OWNER/NAME --os macos|linux
  bash install/worker-runner.sh prepare <slot>
  bash install/worker-runner.sh enable <slot>
Pointing a repository's CI_*_RUNNER variable at the slot label is always a separate owner step.
EOF
}

cmd_set_op_token() {
  [[ -t 0 ]] || { echo "Run set-op-token in a terminal; Keychain prompts for the token without echo." >&2; exit 1; }
  echo "Paste the RUNNER-ONLY 1Password service-account token (vault '$runner_vault') at both prompts."
  echo "Never use the shared '$worker_vault' token here."
  # With -w last, security prompts on the terminal, keeping the token off the command line.
  security add-generic-password -U -s fleet-runner-op -a "$USER" -l 'fleet-runner 1Password service account (Fleet Runners)' -w
  if ! cmd_verify_op_token; then
    security delete-generic-password -s fleet-runner-op -a "$USER" >/dev/null 2>&1 || true
    echo "Removed the token from the Keychain." >&2
    exit 1
  fi
  echo "Stored in the login Keychain (service fleet-runner-op). fleet-runner-job reads it at job time."
}

# cmd_verify_op_token: the stored token must be a service account that can read the runner
# vault. Access to the shared worker vault (or any other vault) is reported as over-broad.
cmd_verify_op_token() {
  local token vaults
  token=$(security find-generic-password -s fleet-runner-op -a "$USER" -w 2>/dev/null) ||
    { echo "No runner token in the Keychain (bash install/worker-runner.sh set-op-token)." >&2; return 1; }
  if [[ "$token" != ops_* ]]; then
    token=''
    echo "The stored token is not a 1Password service-account token (ops_...)." >&2
    return 1
  fi
  vaults=$(
    for v in $(compgen -v OP_SESSION_) OP_ACCOUNT OP_CONNECT_HOST OP_CONNECT_TOKEN; do unset "$v"; done
    OP_SERVICE_ACCOUNT_TOKEN=$token op vault list --format json | jq -r '.[].name'
  ) || { token=''; echo "op could not list vaults with the stored token." >&2; return 1; }
  token=''
  if ! grep -Fxq "$runner_vault" <<< "$vaults"; then
    echo "The stored token cannot read the '$runner_vault' vault; it is not the runner-only service account." >&2
    return 1
  fi
  if grep -Fxq "$worker_vault" <<< "$vaults"; then
    echo "The stored token can read the shared '$worker_vault' vault. Use a service account limited to '$runner_vault'." >&2
    return 1
  fi
  local others
  others=$(grep -Fxv "$runner_vault" <<< "$vaults" | paste -sd, - || true)
  [[ -z "$others" ]] || echo "WARNING: the runner token can also read: $others (least privilege: only '$runner_vault')."
  echo "Runner token OK: reads '$runner_vault', not '$worker_vault'."
}

cmd_add_slot() {
  local slot=${1:-}; [[ -n "$slot" ]] || usage; shift
  slot_ok "$slot"
  local repo='' os=macos image='' cpu=4 memory='' op_ref=$default_op_ref
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --repo) repo=${2:-}; shift 2 ;;
      --os) os=${2:-}; shift 2 ;;
      --image) image=${2:-}; shift 2 ;;
      --cpu) cpu=${2:-}; shift 2 ;;
      --memory-mb) memory=${2:-}; shift 2 ;;
      --op-ref) op_ref=${2:-}; shift 2 ;;
      --force-runner) force=1; shift ;;
      *) usage ;;
    esac
  done
  host_allowed || exit 1
  [[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || { echo "--repo OWNER/NAME is required." >&2; exit 2; }
  case "$os" in
    macos) image=${image:-ghcr.io/cirruslabs/macos-sequoia-xcode:16.4}; memory=${memory:-8192} ;;
    linux) image=${image:-ghcr.io/cirruslabs/ubuntu:24.04}; memory=${memory:-6144} ;;
    *) echo "--os must be macos or linux." >&2; exit 2 ;;
  esac
  [[ "$cpu" =~ ^[0-9]+$ && "$memory" =~ ^[0-9]+$ ]] || { echo "--cpu and --memory-mb must be integers." >&2; exit 2; }
  [[ "$op_ref" == op://* ]] || { echo "--op-ref must be an op:// reference." >&2; exit 2; }
  if [[ "$op_ref" == "op://$worker_vault/"* ]]; then
    echo "--op-ref must not point at the shared '$worker_vault' vault; repo-admin credentials belong in '$runner_vault'." >&2
    exit 2
  fi
  local os_label=macOS; [[ "$os" == macos ]] || os_label=Linux
  if [[ -n "$dry" ]]; then echo "Write $config_dir/$slot.env ($repo, $os, labels self-hosted,$os_label,ARM64,$slot)"; return 0; fi
  (umask 077; mkdir -p "$config_dir")
  umask 077
  cat > "$config_dir/$slot.env" <<EOF
# fleet-runner slot $slot. No secrets here: OP_REF names the 1Password item (runner-only
# vault) holding a GitHub credential that may create runners on REPO (read at job time,
# with the runner-only service account; never stored).
REPO=$repo
GUEST_OS=$os
IMAGE=$image
CPU=$cpu
MEMORY_MB=$memory
OP_REF="$op_ref"
JOB_MAX_MINUTES=360
EOF
  echo "Slot $slot: $repo, $os guest $image, labels self-hosted,$os_label,ARM64,$slot"
  echo "Config: $config_dir/$slot.env. Next: bash install/worker-runner.sh prepare $slot"
}

cmd_prepare() {
  local slot=${1:-}; [[ -n "$slot" ]] || usage
  slot_ok "$slot"
  volume_ok || exit 1
  local image
  image=$(file_value "$config_dir/$slot.env" IMAGE)
  [[ -n "$image" ]] || { echo "No slot $slot (add-slot first)." >&2; exit 1; }
  if [[ -n "$dry" ]]; then echo "TART_HOME=$root/tart-home tart pull $image"; return 0; fi
  TART_HOME=$root/tart-home TMPDIR=$root/tmp tart pull "$image"
  "$bin" --check "$slot"
}

cmd_enable() {
  local slot=${1:-}; [[ -n "$slot" ]] || usage; shift
  slot_ok "$slot"
  [[ "${1:-}" != --force-runner ]] || force=1
  host_allowed || exit 1
  [[ -r "$config_dir/$slot.env" ]] || { echo "No slot $slot (add-slot first)." >&2; exit 1; }
  volume_ok || exit 1
  local legacy
  legacy=$(legacy_daemons)
  if [[ -n "$legacy" && $force -ne 1 ]]; then
    echo "Infra fleet daemons already run on this Mac ($legacy). Retire them first, or pass --force-runner." >&2
    exit 1
  fi
  local plist label
  plist=$(plist_for "$slot")
  label=$label_prefix.$slot
  if [[ -n "$dry" ]]; then echo "Write $plist and launchctl bootstrap gui/\$UID $plist"; return 0; fi
  [[ -x "$bin" ]] || { echo "Run bash install/worker-runner.sh install first." >&2; exit 1; }
  "$bin" --check "$slot"
  mkdir -p "$agents_dir" "$HOME/Library/Logs"
  cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key>
    <string>$label</string>
    <key>ProgramArguments</key>
    <array>
        <string>/bin/bash</string>
        <string>$bin</string>
        <string>$slot</string>
    </array>
    <key>RunAtLoad</key>
    <true/>
    <key>KeepAlive</key>
    <true/>
    <key>ThrottleInterval</key>
    <integer>60</integer>
    <key>ProcessType</key>
    <string>Background</string>
    <key>StandardOutPath</key>
    <string>$HOME/Library/Logs/fleet-runner.$slot.log</string>
    <key>StandardErrorPath</key>
    <string>$HOME/Library/Logs/fleet-runner.$slot.log</string>
</dict>
</plist>
EOF
  chmod 644 "$plist"
  ! command -v plutil >/dev/null || plutil -lint "$plist" >/dev/null
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$plist"
  echo "Enabled $label: each job runs in a fresh Tart guest and registers an ephemeral runner."
  echo "Log: ~/Library/Logs/fleet-runner.$slot.log. Repo CI_*_RUNNER variables are unchanged (owner step)."
}

cmd_disable() {
  local slot=${1:-}; [[ -n "$slot" ]] || usage
  slot_ok "$slot"
  local label=$label_prefix.$slot
  if [[ -n "$dry" ]]; then echo "launchctl bootout gui/\$UID/$label"; return 0; fi
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  rm -f "$(plist_for "$slot")"
  echo "Disabled $label (the job in progress, if any, has its guest deleted). Config kept: $config_dir/$slot.env"
}

cmd_uninstall() {
  local slot=${1:-}; [[ -n "$slot" ]] || usage
  slot_ok "$slot"
  cmd_disable "$slot"
  [[ -z "$dry" ]] || { echo "rm $config_dir/$slot.env and $root/slots/$slot"; return 0; }
  rm -f "$config_dir/$slot.env"
  [[ -z "$volume" || ! -d "$root/slots/$slot" ]] || rm -rf "$root/slots/$slot"
  [[ ! -x "$bin" ]] || "$bin" --cleanup >/dev/null 2>&1 || true
  echo "Uninstalled slot $slot. Guest images stay in $root/tart-home until pruned (tart prune)."
}

cmd_status() {
  local check=0 problems=0 slot label state
  [[ "${1:-}" != --check ]] || check=1
  shopt -s nullglob
  local slots=("$config_dir"/*.env)
  if [[ ${#slots[@]} -eq 0 ]]; then echo "No runner slots configured."; return 0; fi
  if volume_ok 2>/dev/null; then
    echo "Storage: $root ($(df -Pk "$volume" | awk 'NR==2{print int($4/1048576)}') GiB free)"
  else
    echo "Storage: external drive ${volume:-<unset>} unavailable"; problems=$((problems + 1))
  fi
  command -v tart >/dev/null && echo "tart: $(tart --version 2>/dev/null | head -1)" || { echo "tart: missing"; problems=$((problems + 1)); }
  [[ -u "$softnet" ]] && echo "Softnet: $softnet" || echo "Softnet: missing (guests refuse to start without it)"
  for f in "${slots[@]}"; do
    slot=$(basename "$f" .env)
    label=$label_prefix.$slot
    state=$(cat "$root/state/$slot.state" 2>/dev/null || echo 'no jobs yet')
    if launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1; then
      echo "  $slot: enabled ($label), $state"
    elif [[ -f "$(plist_for "$slot")" ]]; then
      echo "  $slot: plist present but not loaded ($label)"; problems=$((problems + 1))
    else
      echo "  $slot: disabled, $state"
    fi
  done
  [[ $check -eq 0 || $problems -eq 0 ]]
}

[[ $# -ge 1 ]] || usage
command=$1; shift
args=()
for a in "$@"; do
  if [[ "$a" == --force-runner ]]; then force=1; else args+=("$a"); fi
done
set -- ${args[@]+"${args[@]}"}
case "$command" in
  install) [[ $# -eq 0 ]] || usage; cmd_install ;;
  set-op-token) cmd_set_op_token ;;
  verify-op-token) cmd_verify_op_token ;;
  add-slot) cmd_add_slot "$@" ;;
  prepare) cmd_prepare "$@" ;;
  enable) cmd_enable "$@" ;;
  disable) cmd_disable "$@" ;;
  uninstall) cmd_uninstall "$@" ;;
  status) cmd_status "$@" ;;
  *) usage ;;
esac
