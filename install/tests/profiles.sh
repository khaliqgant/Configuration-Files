#!/usr/bin/env bash
# Dry-run checks for the worker and coordinator machine profiles.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
cd "$root"
export MACHINE_PROFILE_ENV=/dev/null
unset MACHINE_PROFILE dry
errors=0
fail() { echo "  FAIL: $1"; errors=$((errors + 1)); }
pass() { echo "  PASS: $1"; }
has() { if grep -Fq -- "$2" <<< "$1"; then pass "$3 has '$2'"; else fail "$3 is missing '$2'"; fi; }
lacks() { if grep -Fq -- "$2" <<< "$1"; then fail "$3 should not have '$2'"; else pass "$3 skips '$2'"; fi; }

echo "=== worker profile dry run ==="
worker=$(bash install/run.sh --dry-run --profile=worker 2>&1)
has "$worker" "Machine profile: worker" worker
has "$worker" "Brewfile.base Brewfile.worker" worker
lacks "$worker" "Brewfile.coordinator" worker
for step in "cp -R iterm/fonts" "dev.terminal" "mackup restore" "BetterSnapTool" "defaults write com.apple.dock tilesize"; do
    lacks "$worker" "$step" worker
done
for step in "pmset -a sleep 0" "autorestart 1" "setremotelogin on" "com.apple.screensharing" \
    "vault 'Worker Nodes'" "agent-relay" "aside skills install" \
    "agentrelay.com/cloud/api/v1/mcp/shared-sessions" "Aside and sign in with Google" \
    "install-aw-disk-cleanup.sh" "worker-cache-cleanup" "worker-shell-watchdog" \
    "MACHINE_PROFILE=worker" "external-drive workspace" "brew bundle install --no-upgrade" "mise install"; do
    has "$worker" "$step" worker
done
# Tokens are restored before repositories are cloned.
tokens_line=$(grep -n "restoring worker tokens" <<< "$worker" | cut -d: -f1)
repos_line=$(grep -n "cloning my repos" <<< "$worker" | cut -d: -f1)
if [[ -n "$tokens_line" && -n "$repos_line" && $tokens_line -lt $repos_line ]]; then
    pass "worker tokens run before repos"
else
    fail "worker tokens must run before repos"
fi

echo ""
echo "=== coordinator profile dry run ==="
default=$(bash install/run.sh --dry-run 2>&1)
explicit=$(bash install/run.sh --dry-run --profile=coordinator 2>&1)
# Ignore temporary file names and backup timestamps, which differ between runs.
normalize() { sed -e 's/Brewfile\.coordinator\.[A-Za-z0-9]*/TMP/g' -e 's/[0-9]\{8\}-[0-9]\{6\}/TIME/g' <<< "$1"; }
if [[ "$(normalize "$default")" == "$(normalize "$explicit")" ]]; then
    pass "default profile is coordinator"
else
    fail "default run differs from --profile=coordinator"
fi
has "$default" "Brewfile.base Brewfile.coordinator" coordinator
for step in "cp -R iterm/fonts" "mackup restore" "defaults write com.apple.dock tilesize"; do
    has "$default" "$step" coordinator
done
for step in "pmset" "Worker Nodes" "aside skills install" "install-aw-disk-cleanup.sh" "worker-cache-cleanup"; do
    lacks "$default" "$step" coordinator
done

echo ""
echo "=== profile resolution and arguments ==="
from_env=$(MACHINE_PROFILE=worker bash install/run.sh --dry-run 2>&1)
has "$from_env" "Machine profile: worker" "MACHINE_PROFILE=worker"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf '# test\nexport MACHINE_PROFILE="worker"\nWORKER_KEEP="Xcode, codexgate"\n' > "$tmp/machine-profile.env"
from_file=$(MACHINE_PROFILE_ENV="$tmp/machine-profile.env" bash install/run.sh --dry-run 2>&1)
has "$from_file" "Machine profile: worker" "machine-profile.env"
lacks "$from_file" "Recording MACHINE_PROFILE=worker" "machine-profile.env with a profile"
override=$(MACHINE_PROFILE_ENV="$tmp/machine-profile.env" bash install/run.sh --dry-run --profile=coordinator 2>&1)
has "$override" "Machine profile: coordinator" "--profile over machine-profile.env"
for args in "--profile=desktop" "--profile=" "--profile=worker --from=fonts" "--from=aside"; do
    # shellcheck disable=SC2086
    if bash install/run.sh --dry-run $args >/dev/null 2>&1; then fail "run.sh accepted $args"; else pass "run.sh rejects $args"; fi
done
resumed=$(bash install/run.sh --dry-run --profile=worker --from=aside 2>&1)
lacks "$resumed" "restoring worker tokens" "--from=aside"
has "$resumed" "aside skills install" "--from=aside"
cleanup_resumed=$(bash install/run.sh --dry-run --profile=worker --from=disk-cleanup 2>&1)
has "$cleanup_resumed" "install-aw-disk-cleanup.sh" "--from=disk-cleanup"
has "$cleanup_resumed" "worker-cache-cleanup" "--from=disk-cleanup"
lacks "$cleanup_resumed" "restoring worker tokens" "--from=disk-cleanup"
for script in apps.sh check.sh; do
    if bash "install/$script" --profile=laptop >/dev/null 2>&1; then fail "$script accepted --profile=laptop"; else pass "$script rejects --profile=laptop"; fi
done
lacks "$worker" "worker-runner" "worker without --runner"
lacks "$worker" "cirruslabs/cli/tart" "worker without --runner"
runner=$(FLEET_RUNNER_HOSTNAME=sf-mini bash install/run.sh --dry-run --profile=worker --runner 2>&1)
has "$runner" "opt-in self-hosted runner tooling" "worker --runner"
has "$runner" "brew install cirruslabs/cli/tart" "worker --runner"
has "$runner" "No runner is registered until" "worker --runner"
denied=$(FLEET_RUNNER_HOSTNAME=finn-mini bash install/run.sh --dry-run --profile=worker --runner 2>&1)
has "$denied" "runner deny list" "worker --runner on finn-mini"
lacks "$denied" "cirruslabs/cli/tart" "worker --runner on finn-mini"
forced=$(FLEET_RUNNER_HOSTNAME=finn-mini bash install/run.sh --dry-run --profile=worker --force-runner 2>&1)
has "$forced" "brew install cirruslabs/cli/tart" "worker --force-runner on finn-mini"
for args in "--runner" "--profile=coordinator --runner" "--profile=worker --from=runner"; do
    # shellcheck disable=SC2086
    if bash install/run.sh --dry-run $args >/dev/null 2>&1; then fail "run.sh accepted $args"; else pass "run.sh rejects $args"; fi
done
apps=$(dry=echo bash install/apps.sh --profile=worker 2>&1)
has "$apps" "Brewfile.base Brewfile.worker" "apps.sh --profile=worker"

echo ""
if [[ $errors -gt 0 ]]; then echo "=== $errors profile check(s) FAILED ==="; exit 1; fi
echo "=== All profile checks PASSED ==="
