#!/usr/bin/env bash

set -e
cd "$(dirname "$0")/.."

if [[ $EUID -eq 0 ]]; then
    echo "Error: do not run this script with sudo. Run as your normal user: bash install/run.sh"
    exit 1
fi

# shellcheck source=lib/profile.sh
source install/lib/profile.sh

dry=""
from=""
profile_arg=""
runner=0
force_runner=""
for arg in "$@"; do
    case "$arg" in
        --dry-run) dry="echo" ;;
        --runner) runner=1 ;;
        --force-runner) runner=1; force_runner="--force-runner" ;;
        --from=*)  from="${arg#--from=}" ;;
        --profile=*) profile_arg="${arg#--profile=}"; [[ -n "$profile_arg" ]] || { echo "Empty --profile" >&2; exit 2; } ;;
        *) echo "Unknown argument: $arg" >&2; exit 2 ;;
    esac
done
profile=$(resolve_profile "$profile_arg") || exit 2
if [[ $runner -eq 1 && "$profile" != worker ]]; then
    echo "--runner is only for --profile=worker" >&2
    exit 2
fi

# export dry and the profile for the other scripts
export dry=$dry
export MACHINE_PROFILE=$profile

# Steps in order — used by --from to skip ahead.
# The coordinator is the interactive desktop Mac. A worker is a headless agent Mac mini:
# it skips the UI-only steps (fonts, terminal, mackup, app-setup), uses headless macOS
# defaults, restores worker tokens before cloning repositories, and adds Agent Relay,
# Aside and the disk cleanup LaunchAgent. Additional worker jobs are staged only.
if [[ "$profile" == worker ]]; then
    steps=(apps worker-defaults workspace worker-tokens shell vim mise repos npms pip gem cli-tools disk-cleanup worker-jobs agent-relay aside)
    # Opt-in: self-hosted GitHub Actions runners in disposable Tart guests.
    [[ $runner -eq 0 ]] || steps+=(runner)
else
    steps=(apps fonts terminal macos-defaults mackup shell vim mise repos npms pip gem cli-tools app-setup)
fi
echo "Machine profile: $profile"

# skip=1 until we reach the requested step
if [[ -n "$from" ]]; then
    skip=1
    valid=0
    for s in "${steps[@]}"; do [[ "$s" == "$from" ]] && valid=1; done
    if [[ $valid -eq 0 ]]; then
        echo "Unknown step '$from' for the $profile profile. Valid steps: ${steps[*]}"
        exit 1
    fi
else
    skip=0
fi

# Helper: returns true if we should run this step in this profile
should_run() {
    local step="$1" known=0 s
    for s in "${steps[@]}"; do [[ "$s" == "$step" ]] && known=1; done
    [[ $known -eq 1 ]] || return 1
    if [[ $skip -eq 1 ]]; then
        [[ "$step" == "$from" ]] && skip=0
        [[ $skip -eq 1 ]] && return 1
    fi
    return 0
}

# Remember a worker profile so later apps.sh/check.sh/worker-prune.sh runs default to it.
if [[ "$profile" == worker && -z "$(profile_env_value MACHINE_PROFILE)" ]]; then
    echo "Recording MACHINE_PROFILE=worker in $machine_profile_env"
    if [[ -n "$dry" ]]; then
        echo "echo MACHINE_PROFILE=worker >> $machine_profile_env"
    else
        mkdir -p "$(dirname "$machine_profile_env")"
        echo 'MACHINE_PROFILE=worker' >> "$machine_profile_env"
    fi
fi

# Create ~/Dropbox symlink to the actual Dropbox path
# Update DROPBOX_PATH below to match your Dropbox folder location
DROPBOX_PATH="$HOME/Ingliq Dropbox"
if [ ! -e ~/Dropbox ] && [ ! -L ~/Dropbox ] && [ -d "$DROPBOX_PATH" ]; then
    echo "Creating ~/Dropbox symlink"
    $dry ln -sf "$DROPBOX_PATH" ~/Dropbox
elif [ -L ~/Dropbox ]; then
    echo "$HOME/Dropbox symlink already exists, skipping"
fi

# Ask for sudo password upfront and keep alive
if [[ -z "$dry" ]]; then
    echo "Some steps require sudo. Enter your password now:"
    sudo -v
    # Keep sudo alive in the background
    while kill -0 "$$" 2>/dev/null; do sudo -n true; sleep 60; done 2>/dev/null &
    keepalive=$!
    trap 'kill "$keepalive" 2>/dev/null || true' EXIT
fi

if should_run apps; then
    echo "downloading homebrew and cask apps ($profile profile)"
    bash install/apps.sh "--profile=$profile"
fi

# Ensure Homebrew-installed tools (e.g. mackup) are on PATH
# /opt/homebrew = Apple Silicon, /usr/local = Intel
if [[ -x /opt/homebrew/bin/brew ]]; then
    eval "$(/opt/homebrew/bin/brew shellenv)"
elif [[ -x /usr/local/bin/brew ]]; then
    eval "$(/usr/local/bin/brew shellenv)"
fi

if should_run fonts; then
    echo "copying iterm fonts"
    $dry sudo cp -R iterm/fonts/source-code-pro-1.017R/* /Library/Fonts/
fi

if should_run terminal; then
    echo "copying over terminal setting"
    $dry open ./terminal/profiles/dev.terminal
    $dry defaults write com.apple.terminal "Default Window Settings" "dev"
fi

cd install

if should_run macos-defaults; then
    echo "setting macOS defaults"
    bash macos-defaults.sh
fi

if should_run worker-defaults; then
    echo "setting headless worker macOS defaults"
    bash worker-macos-defaults.sh
fi

if should_run workspace; then
    echo "setting up the external-drive workspace and worker-node rules"
    bash worker-workspace.sh
fi

if should_run worker-tokens; then
    echo "restoring worker tokens from 1Password"
    bash worker-tokens.sh
fi

if should_run mackup && [[ -d "$HOME/Dropbox/Mackup" || -n "$dry" ]]; then
    $dry mackup restore
fi

if should_run shell; then
    echo "downloading cli and vim items"
    bash shell.sh
fi

if should_run vim; then
    echo "setting vim settings"
    bash vim.sh
fi

if should_run mise; then
    echo "setting up languages via mise"
    bash mise-setup.sh
    export PATH="$HOME/.local/share/mise/shims:$PATH"
fi

if should_run repos; then
    echo "cloning my repos"
    bash repos.sh
fi

if should_run npms; then
    echo "setting up npm global packages"
    bash npms.sh
fi

if should_run pip; then
    echo "installing pips"
    bash pip.sh
fi

if should_run gem; then
    echo "installing gems"
    bash gem.sh
fi

if should_run cli-tools; then
    echo "installing CLI tools (claude, amp)"
    bash cli-tools.sh
fi

if should_run app-setup; then
    echo "setup installed apps"
    bash app_setup.sh
fi

if should_run disk-cleanup; then
    echo "installing the aw-disk-cleanup LaunchAgent"
    if [[ -n "$dry" ]]; then
        echo "bash ../launchd/install-aw-disk-cleanup.sh"
    else
        bash ../launchd/install-aw-disk-cleanup.sh
    fi
fi

if should_run worker-jobs; then
    echo "staging additional worker cleanup and shell watchdog jobs"
    bash worker-jobs.sh
fi

if should_run agent-relay; then
    echo "installing Agent Relay Desktop and CLI"
    bash agent-relay.sh
fi

if should_run aside; then
    echo "setting up Aside"
    bash aside-setup.sh
fi

if should_run runner; then
    echo "installing opt-in self-hosted runner tooling (Tart guests)"
    bash worker-runner.sh install $force_runner
fi

if [[ "$profile" == worker ]]; then
    echo ""
    echo "Worker bootstrap finished. Remaining one-time steps (Relay-assisted):"
    echo "  1. Approve the Agent Relay device sign-in link printed above (any phone or browser)."
    echo "  2. Start claude in tmux on this Mac and ask it to use the"
    echo "     setting-up-agent-relay-desktop skill to finish Agent Relay setup."
    echo "  3. Finish the Aside checklist printed above (bash install/aside-setup.sh --checklist)."
    echo "  4. Audit coordinator-only apps: bash install/worker-prune.sh (dry run by default)."
    echo "  5. Verify: bash install/check.sh"
fi
