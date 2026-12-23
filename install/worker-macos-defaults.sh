#!/usr/bin/env bash
# Headless defaults for a worker Mac mini: stay awake, come back after a power cut,
# accept SSH and Screen Sharing, and keep modal dialogs out of the way of agents.
# Run by bash install/run.sh --profile=worker (step worker-defaults). Uses sudo.
# With dry=echo it only prints the commands.

dry=${dry:-}
warnings=0
warn() { echo "  WARN: $*" >&2; warnings=$((warnings + 1)); }
# Run a command (or print it in dry-run mode); warn instead of aborting on failure.
try() {
    if [[ -n "$dry" ]]; then echo "$*"; return 0; fi
    "$@" || { warn "failed: $*"; return 1; }
}

echo "Configuring headless worker macOS defaults..."

echo "  Power: never sleep, restart after power loss or a freeze, wake on network"
try sudo pmset -a sleep 0 disksleep 0 displaysleep 0 powernap 0 standby 0 autorestart 1 womp 1
try sudo systemsetup -setrestartfreeze on

echo "  Screen saver off for the console user"
try defaults -currentHost write com.apple.screensaver idleTime -int 0

echo "  Remote Login (SSH)"
if ! try sudo systemsetup -f -setremotelogin on; then
    # systemsetup needs Full Disk Access for the terminal on recent macOS.
    try sudo launchctl enable system/com.openssh.sshd
    try sudo launchctl bootstrap system /System/Library/LaunchDaemons/ssh.plist ||
        warn "Turn on System Settings > General > Sharing > Remote Login"
fi

echo "  Screen Sharing"
try sudo launchctl enable system/com.apple.screensharing
if [[ -n "$dry" ]] || ! sudo launchctl print system/com.apple.screensharing >/dev/null 2>&1; then
    try sudo launchctl bootstrap system /System/Library/LaunchDaemons/com.apple.screensharing.plist ||
        warn "Turn on System Settings > General > Sharing > Screen Sharing"
fi

echo "  No crash dialogs, App Nap or automatic macOS upgrade restarts"
try defaults write com.apple.CrashReporter DialogType -string none
try defaults write NSGlobalDomain NSAppSleepDisabled -bool true
try sudo defaults write /Library/Preferences/com.apple.SoftwareUpdate AutomaticallyInstallMacOSUpdates -bool false

echo "  Minimal Dock and Finder for occasional Screen Sharing sessions"
try defaults write com.apple.dock autohide -bool true
try defaults write com.apple.dock show-recents -bool false
try defaults write com.apple.finder ShowPathbar -bool true
try defaults write NSGlobalDomain AppleShowAllExtensions -bool true
try killall Dock 2>/dev/null
try killall Finder 2>/dev/null

cat <<'NOTE'
Worker defaults applied. Manual checks:
  - LaunchAgents only run after the worker account logs in. After a power cut, log in once
    through Screen Sharing, or enable automatic login (System Settings > Users & Groups;
    not available while FileVault is on).
  - Check power settings with: pmset -g
NOTE
if [[ $warnings -gt 0 ]]; then echo "$warnings setting(s) need attention (see WARN above)."; fi
exit 0
