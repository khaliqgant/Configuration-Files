#!/usr/bin/env bash
# Exercises the external-drive workspace (install/worker-workspace.sh, zshes/worker.zsh)
# and the internal + external worktree sweep in launchd/aw-disk-cleanup.sh with real git.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp/home PATH="$tmp/bin:$PATH" MACHINE_PROFILE_ENV=$tmp/home/.config/machine-profile.env
export GIT_CONFIG_GLOBAL=$tmp/gitconfig GIT_CONFIG_NOSYSTEM=1
unset dry MACHINE_PROFILE WORKER_EXTERNAL_VOLUME WORKER_PROJECTS_DIR
git config --file "$GIT_CONFIG_GLOBAL" user.name test
git config --file "$GIT_CONFIG_GLOBAL" user.email test@example.com
git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch main
vols=$tmp/Volumes
mkdir -p "$tmp/bin" "$HOME/.config" "$vols/T7" "$vols/Paris Drive" "$vols/fleet-a" "$tmp/internal"
fail() { echo "FAIL: $*"; exit 1; }
pass() { echo "  PASS: $*"; }
# df: anything under $vols is an external drive; everything else is the internal disk.
cat > "$tmp/bin/df" <<SH
#!/bin/bash
path=\${@: -1}
case "\$path" in $vols/*) dev=/dev/disk7s1 ;; *) dev=/dev/disk3s5 ;; esac
printf 'Filesystem 1024-blocks Used Available Capacity Mounted\n%s 1000 1 524288000 1%% /x\n' "\$dev"
SH
chmod +x "$tmp/bin/df"
export AW_PROJECTS_ROOT=$HOME/Projects AW_TMP_ROOT=$tmp/private-tmp

echo "=== worker-workspace.sh ==="
out=$(MACHINE_PROFILE_ENV=/dev/null bash "$root/install/worker-workspace.sh")
grep -q 'WORKER_EXTERNAL_VOLUME is not set' <<< "$out" || fail "no warning without a volume"
pass "warns when WORKER_EXTERNAL_VOLUME is unset"
if WORKER_EXTERNAL_VOLUME=$tmp/internal bash "$root/install/worker-workspace.sh" >/dev/null 2>&1; then fail "accepted the internal disk"; fi
if WORKER_EXTERNAL_VOLUME=$vols/missing bash "$root/install/worker-workspace.sh" >/dev/null 2>&1; then fail "accepted an unmounted drive"; fi
pass "refuses the internal disk and an unmounted drive"
printf 'MACHINE_PROFILE=worker\nWORKER_EXTERNAL_VOLUME=%s\n' "$vols/T7" > "$MACHINE_PROFILE_ENV"
mkdir -p "$HOME/.claude"
printf '# My own instructions\nKeep this line.\n' > "$HOME/.claude/CLAUDE.md"
mkdir -p "$HOME/Projects/AgentWorkforce/leftover/.git"
out=$(bash "$root/install/worker-workspace.sh")
bash "$root/install/worker-workspace.sh" >/dev/null
[[ -d "$vols/T7/Projects" && -d "$vols/T7/agent-tmp/tmp" && -d "$vols/T7/caches" ]] || fail "workspace dirs missing"
grep -qx "WORKER_PROJECTS_DIR=$vols/T7/Projects" "$MACHINE_PROFILE_ENV" || fail "WORKER_PROJECTS_DIR not recorded"
[[ $(grep -c '^WORKER_PROJECTS_DIR=' "$MACHINE_PROFILE_ENV") == 1 ]] || fail "WORKER_PROJECTS_DIR recorded twice"
for f in "$HOME/.claude/CLAUDE.md" "$HOME/.codex/AGENTS.md"; do
  [[ $(grep -c 'BEGIN worker-node rules' "$f") == 1 && $(grep -c 'END worker-node rules' "$f") == 1 ]] || fail "rules block not exactly once in $f"
  grep -q "Work only on the external drive" "$f" && grep -q "$vols/T7/Projects" "$f" && grep -q "Always clean up" "$f" || fail "rules text missing in $f"
done
grep -qx 'Keep this line.' "$HOME/.claude/CLAUDE.md" || fail "existing CLAUDE.md content lost"
grep -q "repo(s)/worktree(s) on the internal drive" <<< "$out" && grep -q 'AgentWorkforce/leftover' <<< "$out" || fail "internal leftovers not reported"
rm -rf "$HOME/Projects/AgentWorkforce/leftover"
out=$(dry=echo bash "$root/install/worker-workspace.sh")
grep -q 'worker-node rules' <<< "$out" || fail "dry run plan missing"
pass "creates the external workspace, records it, writes the agent rules once, reports internal leftovers"

echo "=== zshes/worker.zsh ==="
if command -v zsh >/dev/null; then
  env_out=$(zsh -fc "source '$root/zshes/worker.zsh'; print -r -- \"\$TMPDIR|\$WORKER_PROJECTS_DIR|\$npm_config_cache|\$MACHINE_PROFILE\"")
  [[ "$env_out" == "$vols/T7/agent-tmp/tmp|$vols/T7/Projects|$vols/T7/caches/npm|worker" ]] || fail "worker env wrong: $env_out"
  coord=$(MACHINE_PROFILE_ENV=/dev/null TMPDIR=/orig zsh -fc "source '$root/zshes/worker.zsh'; print -r -- \"\$TMPDIR|\${WORKER_PROJECTS_DIR:-unset}\"")
  [[ "$coord" == "/orig|unset" ]] || fail "worker.zsh changed a non-worker shell: $coord"
  unmounted=$(WORKER_EXTERNAL_VOLUME=$vols/missing TMPDIR=/orig zsh -fc "source '$root/zshes/worker.zsh'; print -r -- \"\$TMPDIR\"" 2>/dev/null)
  [[ "$unmounted" == /orig ]] || fail "TMPDIR moved to an unmounted drive"
  grep -q 'zshes/worker.zsh' "$root/.zshrc" || fail ".zshrc does not load worker.zsh"
  pass "worker shells use the external drive for TMPDIR and caches; other shells unchanged"
else
  echo "  SKIP: zsh not installed"
fi

echo "=== aw-disk-cleanup worktree sweep ==="
old=202601010000
age() { # WORKTREE: make it look idle for months (directory, index, HEAD, reflog)
  local gitdir
  gitdir=$(git -C "$1" rev-parse --absolute-git-dir)
  touch -t "$old" "$1" "$gitdir/index" "$gitdir/HEAD" "$gitdir/logs/HEAD" 2>/dev/null || touch -t "$old" "$1" "$gitdir/HEAD"
}
clone() { git init -q "$1" && git -C "$1" commit -q --allow-empty -m init; }
wt() { git -C "$1" worktree add -q -b "$(basename "$2")" "$2"; }
internal=$HOME/Projects/AgentWorkforce/relay/checkout
clone "$internal"
wt "$internal" "$HOME/Projects/AgentWorkforce/relay-worktrees/old-clean"; age "$HOME/Projects/AgentWorkforce/relay-worktrees/old-clean"
wt "$internal" "$HOME/Projects/AgentWorkforce/relay-worktrees/fresh-clean"
wt "$internal" "$HOME/Projects/AgentWorkforce/relay-worktrees/old-dirty"; touch "$HOME/Projects/AgentWorkforce/relay-worktrees/old-dirty/notes.txt"; age "$HOME/Projects/AgentWorkforce/relay-worktrees/old-dirty"
wt "$internal" "$HOME/Projects/AgentWorkforce/relay-worktrees/old-locked"; git -C "$internal" worktree lock "$HOME/Projects/AgentWorkforce/relay-worktrees/old-locked"; age "$HOME/Projects/AgentWorkforce/relay-worktrees/old-locked"
external="$vols/Paris Drive/RelayWork/agent/cloud"
clone "$external"
wt "$external" "$vols/Paris Drive/RelayWork/agent/cloud-wt/old-clean-ext"; age "$vols/Paris Drive/RelayWork/agent/cloud-wt/old-clean-ext"
wt "$external" "$vols/Paris Drive/RelayWork/agent/cloud-wt/fresh-ext"
clone "$vols/T7/Projects/infra"
wt "$vols/T7/Projects/infra" "$vols/T7/Projects/infra-wt/old"; age "$vols/T7/Projects/infra-wt/old"
clone "$vols/fleet-a/runner-repo"
wt "$vols/fleet-a/runner-repo" "$vols/fleet-a/wt-old"; age "$vols/fleet-a/wt-old"
mkdir -p "$vols/T7/agent-tmp/old-scratch" "$vols/T7/agent-tmp/new-scratch" "$vols/T7/agent-tmp/tmp/old-file-dir"
touch -t "$old" "$vols/T7/agent-tmp/old-scratch" "$vols/T7/agent-tmp/tmp/old-file-dir"
touch "$vols/T7/agent-tmp/new-scratch/work"

# The old policy is coordinator-only; exercise that compatibility path explicitly.
log=$(MACHINE_PROFILE=coordinator AW_VOLUMES_DIR=$vols AW_INTERNAL_MOUNTS=$tmp/no-such-mount AW_DATA_VOL=/ bash "$root/launchd/aw-disk-cleanup.sh" 2>&1)
grep -q "worktree roots: .*Paris Drive" <<< "$log" || fail "external drive not swept: $log"
grep -q "fleet-a" <<< "$(grep 'worktree roots' <<< "$log")" && fail "runner volume swept"
for gone in "$HOME/Projects/AgentWorkforce/relay-worktrees/old-clean" "$vols/Paris Drive/RelayWork/agent/cloud-wt/old-clean-ext" "$vols/T7/Projects/infra-wt/old"; do
  [[ ! -e "$gone" ]] || fail "idle clean worktree kept: $gone"
done
for kept in relay-worktrees/fresh-clean relay-worktrees/old-dirty relay-worktrees/old-locked; do
  [[ -d "$HOME/Projects/AgentWorkforce/$kept" ]] || fail "removed $kept"
done
[[ -d "$vols/Paris Drive/RelayWork/agent/cloud-wt/fresh-ext" && -d "$vols/fleet-a/wt-old" ]] || fail "removed an active or runner-volume worktree"
git -C "$internal" rev-parse --verify -q old-clean >/dev/null || fail "branch of a removed worktree was deleted"
[[ ! -e "$vols/T7/agent-tmp/old-scratch" && -e "$vols/T7/agent-tmp/new-scratch" ]] || fail "agent scratch cleanup wrong"
[[ -d "$vols/T7/agent-tmp/tmp" && ! -e "$vols/T7/agent-tmp/tmp/old-file-dir" ]] || fail "TMPDIR cleanup wrong"
grep -q 'worktrees removed=3 ' <<< "$log" || fail "unexpected removal count: $(grep 'worktrees removed' <<< "$log")"
grep -q -- '=== aw-disk-cleanup done ===' <<< "$log" || fail "cleanup did not finish"
pass "sweeps idle clean worktrees on internal and external drives; keeps fresh, dirty, locked and runner-volume ones; prunes idle scratch"

echo 'Worker workspace tests passed'
