#!/usr/bin/env bash
# Stage the worker jobs; enablement is a separate operator step. No secrets here.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
source "$root/install/lib/profile.sh"
[[ $(resolve_profile "") == worker ]] || { echo 'Requires the worker profile' >&2; exit 1; }
if [[ -n ${dry:-} || ${1:-} == --dry-run ]]; then
    echo 'Stage weekly worker-cache-cleanup and five-minute worker-shell-watchdog (no enablement).'
    echo 'Requires WORKER_VOLUME_UUID and WORKER_RELAY_TOKEN_REF (op:// reference only).'
    exit 0
fi
[[ $# == 0 ]] || { echo 'Usage: bash install/worker-jobs.sh [--dry-run]' >&2; exit 2; }
[[ $(uname -s) == Darwin ]] || { echo 'macOS only' >&2; exit 1; }
volume=${WORKER_EXTERNAL_VOLUME:-$(profile_env_value WORKER_EXTERNAL_VOLUME)}
volume=${volume:-/Volumes/T7}
uuid=${WORKER_VOLUME_UUID:-$(profile_env_value WORKER_VOLUME_UUID)}
token_ref=${WORKER_RELAY_TOKEN_REF:-$(profile_env_value WORKER_RELAY_TOKEN_REF)}
if [[ -z $uuid || $token_ref != op://* ]]; then
    echo 'Worker jobs not staged: set nonsecret WORKER_VOLUME_UUID and WORKER_RELAY_TOKEN_REF. See launchd/README.md.'
    exit 0
fi
endpoint=${WORKER_RELAY_ENDPOINT:-https://armadillo.agentrelay.com/v1/dm}
case $endpoint in
    https://armadillo.agentrelay.com/v1/dm|https://cast.agentrelay.com/v1/dm) ;;
    *) echo 'Unsupported Relay endpoint' >&2; exit 1 ;;
esac
# Resolve an actual Homebrew binary, not a mise shim that can start a shell.
python=
for candidate in /opt/homebrew/bin/python3.13 /usr/local/bin/python3.13; do
    [[ ! -x $candidate ]] || { python=$candidate; break; }
done
[[ -n $python ]] || { echo 'Install Homebrew python@3.13 first' >&2; exit 1; }
op=$(command -v op) || { echo 'Install 1Password CLI first' >&2; exit 1; }
base=$HOME/.local/lib/worker-jobs
stage=$HOME/.local/state/configuration-files/worker-jobs/staged
mkdir -p "$base" "$stage" "$HOME/Library/Logs"
chmod 700 "$stage" "$(dirname "$stage")"
for name in worker_common worker_cleanup worker_watchdog; do
    install -m 0644 "$root/launchd/$name.py" "$base/$name.py"
done
"$python" "$root/launchd/worker_jobs.py" --home "$HOME" --python "$python" \
    --volume "$volume" --volume-uuid "$uuid" --op "$op" --token-ref "$token_ref" \
    --endpoint "$endpoint" --output "$stage"
echo "Staged plists in $stage. Nothing enabled; existing cleanup unchanged. Review policy choices in launchd/worker-jobs.md before enabling the additional cleanup."
