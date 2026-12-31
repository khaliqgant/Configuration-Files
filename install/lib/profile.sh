# shellcheck shell=bash
# Machine profile helpers, sourced by install/run.sh, install/apps.sh, install/check.sh
# and install/worker-prune.sh / install/worker-jobs.sh. Worker jobs accept nonsecret
# WORKER_EXTERNAL_VOLUME, WORKER_VOLUME_UUID and WORKER_RELAY_TOKEN_REF settings.
# The latter is only an op:// reference; credentials are never stored here.
#
# Profiles:
#   coordinator  the interactive desktop Mac (default; base + coordinator packages)
#   worker       a headless agent Mac mini (base + worker packages, no UI-only steps)
#
# Resolution order: --profile=NAME, then $MACHINE_PROFILE, then MACHINE_PROFILE= in
# ~/.config/machine-profile.env (override the path with $MACHINE_PROFILE_ENV), then
# coordinator. The env file is parsed, never sourced.

machine_profile_env=${MACHINE_PROFILE_ENV:-$HOME/.config/machine-profile.env}

# Prints the last KEY=value from the machine profile env file, without quotes.
profile_env_value() {
    [[ -r "$machine_profile_env" ]] || return 0
    sed -n "s/^[[:space:]]*\(export[[:space:]][[:space:]]*\)\{0,1\}$1=//p" "$machine_profile_env" |
        tail -1 | sed -e 's/[[:space:]]*$//' -e "s/^[\"']//" -e "s/[\"']\$//"
}

# resolve_profile [EXPLICIT] -> prints worker or coordinator; returns 2 if unknown.
resolve_profile() {
    local profile=${1:-${MACHINE_PROFILE:-}}
    [[ -n "$profile" ]] || profile=$(profile_env_value MACHINE_PROFILE)
    profile=${profile:-coordinator}
    case "$profile" in
        worker|coordinator) echo "$profile" ;;
        *) echo "Unknown profile '$profile'. Use --profile=worker or --profile=coordinator." >&2; return 2 ;;
    esac
}

# brewfiles_for PROFILE -> the Brewfiles that make up a profile, in install order.
brewfiles_for() {
    echo "Brewfile.base Brewfile.$1"
}
