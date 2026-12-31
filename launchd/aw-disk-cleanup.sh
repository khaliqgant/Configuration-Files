#!/bin/bash
# aw-disk-cleanup.sh — scheduled SAFE disk reclamation for the AgentWorkforce Macs.
# Safe-only by design: caches (rebuildable) + NON-FORCE git worktree removal.
# `git worktree remove` (no --force) refuses any worktree with tracked-modified
# or non-ignored-untracked files (and any locked worktree), so uncommitted or
# untracked work is NEVER lost, and every removed worktree's committed branch
# stays in its parent clone.
# Worktrees are swept on the internal drive (~/Projects) AND on every mounted,
# writable external drive (/Volumes/*, plus WORKER_EXTERNAL_VOLUME /
# WORKER_PROJECTS_DIR from ~/.config/machine-profile.env). A worktree is only
# touched once idle: WORKTREE_MIN_AGE_H hours (default 6) since its directory,
# index or HEAD last changed, TMP_MIN_AGE_H (default 12) under /private/tmp.
# Installed + scheduled by install-aw-disk-cleanup.sh (launchd, 4x/day).
set -uo pipefail

# launchd runs with a minimal env — establish a usable PATH (incl. mise shims).
export PATH="$HOME/.local/share/mise/shims:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

PROJECTS_ROOT="${AW_PROJECTS_ROOT:-$HOME/Projects}"
VOLUMES_DIR="${AW_VOLUMES_DIR:-/Volumes}"
DATA_VOL="${AW_DATA_VOL:-/System/Volumes/Data}"
# Mount points whose device counts as the internal disk (never an "external" root).
INTERNAL_MOUNTS="${AW_INTERNAL_MOUNTS:-/ /System/Volumes/Data}"
# Minimum idle age before a worktree may be removed (hours).
WORKTREE_MIN_AGE_H="${WORKTREE_MIN_AGE_H:-6}"
TMP_MIN_AGE_H="${TMP_MIN_AGE_H:-12}"
# Agent scratch on the worker's external drive is deleted after this many idle days.
AGENT_TMP_MAX_AGE_D="${AGENT_TMP_MAX_AGE_D:-7}"
PROFILE_ENV="${MACHINE_PROFILE_ENV:-$HOME/.config/machine-profile.env}"

log() { printf '%s  %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"; }
free_kib() { df -k "$DATA_VOL" | tail -1 | awk '{print $4}'; }
human_gib() { awk -v k="$1" 'BEGIN{printf "%.1fG", k/1024/1024}'; }
if stat -c %Y "$HOME" >/dev/null 2>&1; then mtime() { stat -c %Y "$1"; }; else mtime() { stat -f %m "$1"; }; fi
# KEY=value from the machine profile env file (parsed, never sourced).
env_value() {
  [ -r "$PROFILE_ENV" ] || return 0
  sed -n "s/^[[:space:]]*\(export[[:space:]][[:space:]]*\)\{0,1\}$1=//p" "$PROFILE_ENV" |
    tail -1 | sed -e 's/[[:space:]]*$//' -e "s/^[\"']//" -e "s/[\"']\$//"
}
device_of() { df -P "$1" 2>/dev/null | awk 'NR==2{print $1}'; }
# The legacy whole-worktree/scratch policy conflicts with cache-only workers.
# Keep this before ALL commands that can delete or launch a cleanup subprocess.
profile=${MACHINE_PROFILE:-$(env_value MACHINE_PROFILE)}
case "$profile" in
  ''|coordinator) ;;
  *) log 'Legacy aw-disk-cleanup refused for worker/unknown profile; migrate to worker-cache-cleanup (launchd/README.md)'; exit 0 ;;
esac
is_internal() {
  local dev m
  dev=$(device_of "$1"); [ -n "$dev" ] || return 0
  for m in $INTERNAL_MOUNTS; do [ "$dev" = "$(device_of "$m")" ] && return 0; done
  return 1
}
WORKER_VOLUME=$(env_value WORKER_EXTERNAL_VOLUME); WORKER_VOLUME=${WORKER_VOLUME%/}
WORKER_PROJECTS=$(env_value WORKER_PROJECTS_DIR)
[ -n "$WORKER_PROJECTS" ] || { [ -z "$WORKER_VOLUME" ] || WORKER_PROJECTS=$WORKER_VOLUME/Projects; }

# Run a command under a wall-clock limit, killing its whole process group on
# expiry. macOS ships no timeout(1) and neither mini has coreutils, so this is
# hand-rolled. This matters more than it looks: launchd will not start a second
# instance of a job that is still running, so ONE wedged step silently cancels
# every later scheduled run. finn-mini sat with `npm cache clean` hung for
# ~2 days that way, skipping ~8 scheduled cleanups, with no error in the log —
# just a start line and no matching done line. Every fallible step runs here.
run_limited() {
  local secs="$1" name="$2"; shift 2
  local pid rc waited=0
  set -m                                    # give the child its own process group
  "$@" >/dev/null 2>&1 &
  pid=$!
  set +m
  while kill -0 "$pid" 2>/dev/null; do
    if [ "$waited" -ge "$secs" ]; then
      kill -TERM "-$pid" 2>/dev/null || kill -TERM "$pid" 2>/dev/null
      sleep 2
      kill -KILL "-$pid" 2>/dev/null || kill -KILL "$pid" 2>/dev/null
      wait "$pid" 2>/dev/null
      log "TIMEOUT after ${secs}s: $name (killed)"
      return 124
    fi
    sleep 1
    waited=$((waited+1))
  done
  wait "$pid"; rc=$?
  return "$rc"
}

log "=== aw-disk-cleanup start ($(hostname -s)) ==="
before=$(free_kib)
log "free before: $(human_gib "$before")"

# 1) npm cache (fully rebuildable)
if command -v npm >/dev/null 2>&1; then
  run_limited 120 "npm cache clean" npm cache clean --force \
    && log "npm cache cleaned" || log "npm cache clean failed/timed out (skipped)"
fi

# 1b) npx package cache — NOT touched by `npm cache clean`, and the bigger of the
# two in practice (seen at 4.2G while _cacache was only 125M). Fully rebuildable:
# npx re-fetches each package on next use.
if [ -d "$HOME/.npm/_npx" ]; then
  npx_kib=$(du -sk "$HOME/.npm/_npx" 2>/dev/null | awk '{print $1}')
  rm -rf "$HOME/.npm/_npx" && log "removed ~/.npm/_npx ($(human_gib "${npx_kib:-0}"))"
fi

# 2) codex runtimes cache (re-downloads on demand)
if [ -d "$HOME/.cache/codex-runtimes" ]; then
  rm -rf "$HOME/.cache/codex-runtimes" && log "removed ~/.cache/codex-runtimes"
fi

# 3) NON-FORCE git worktree removal across every clone on the internal drive and on
#    every mounted external drive. Owners are dirs with a .git DIRECTORY (a true
#    clone, not a worktree's .git file). They are NOT always top-level: a container
#    can hold the real clone a level or two down (relay/checkout, customer-agents/
#    <repo>); a top-level-only check once left 36G of worktrees uncleaned. Each
#    owner's `git worktree list` covers its worktrees wherever they live, including
#    /private/tmp agent task dirs and Claude Code scratchpads (19 of 23 worktrees in
#    the 45G manual pass of 2026-09-03 were there).
#    Guards: idle gate (an in-flight session keeps touching its index/HEAD), an
#    index.lock skip, non-force remove (dirty or locked worktrees are refused).
idle_hours() {
  local wt=$1 gitdir newest=0 t f
  gitdir=$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null) || { echo 0; return; }
  for f in "$wt" "$gitdir/index" "$gitdir/HEAD" "$gitdir/logs/HEAD"; do
    [ -e "$f" ] || continue
    t=$(mtime "$f" 2>/dev/null) || continue
    [ "$t" -gt "$newest" ] && newest=$t
  done
  echo $(( ( $(date +%s) - newest ) / 3600 ))
}
# find_owners ROOT DEPTH: clones under ROOT, skipping app bundles, dependency trees,
# hidden dirs, Library and runner storage (fleet-runner, gh-runner).
find_owners() {
  find -H "$1" -mindepth 1 -maxdepth "$2" \( -name .git -type d -print -prune \) -o \
    \( \( -name node_modules -o -name '*.app' -o -name '.?*' -o -name Library -o -name DerivedData \
       -o -name fleet-runner -o -name gh-runner -o -name '$RECYCLE.BIN' \) -prune \) 2>/dev/null |
    sed 's|/\.git$||'
}
roots=()
[ -d "$PROJECTS_ROOT" ] && roots+=("$PROJECTS_ROOT")
for v in "$VOLUMES_DIR"/*; do
  [ -d "$v" ] && [ ! -L "$v" ] && [ -w "$v" ] || continue   # "Macintosh HD" is a link to /
  case "${v##*/}" in fleet-*|.timemachine|com.apple.*) continue ;; esac
  [ -d "$v/Backups.backupdb" ] && continue                 # Time Machine disk
  is_internal "$v" && continue
  roots+=("$v")
done
if [ -n "$WORKER_PROJECTS" ] && [ -d "$WORKER_PROJECTS" ]; then roots+=("$WORKER_PROJECTS"); fi
if [ ${#roots[@]} -gt 0 ]; then
  log "worktree roots: ${roots[*]}"
  removed=0; skipped=0; active=0
  # A full pass is O(100 owners) and each remove can take 30-90s; cap the phase
  # so it always finishes well inside the 4-hourly schedule.
  wt_deadline=$(( $(date +%s) + 40*60 ))
  while IFS= read -r repo; do
    [ -n "$repo" ] || continue
    while IFS= read -r wt; do
      [ -n "$wt" ] || continue
      [ "$wt" = "$repo" ] && continue                       # the main checkout itself
      [ -d "$wt" ] || continue
      case "$wt" in /private/tmp/*|/tmp/*) min_age=$TMP_MIN_AGE_H ;; *) min_age=$WORKTREE_MIN_AGE_H ;; esac
      gitdir=$(git -C "$wt" rev-parse --absolute-git-dir 2>/dev/null) || continue
      if [ -e "$gitdir/index.lock" ] || [ "$(idle_hours "$wt")" -lt "$min_age" ]; then
        active=$((active+1))
        continue
      fi
      if [ "$(date +%s)" -ge "$wt_deadline" ]; then
        log "worktree phase deadline hit — stopping early (partial pass)"
        break 2
      fi
      if run_limited 120 "worktree remove $wt" git -C "$repo" worktree remove "$wt"; then
        log "removed worktree: $wt"
        removed=$((removed+1))
      else
        skipped=$((skipped+1))                # dirty/untracked/locked -> preserved
      fi
    done < <(git -C "$repo" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')
    git -C "$repo" worktree prune >/dev/null 2>&1
  done < <(for r in "${roots[@]}"; do
             depth=6; [ "$r" = "$PROJECTS_ROOT" ] && depth=5
             find_owners "$r" "$depth"
           done | sort -u)
  log "worktrees removed=$removed  skipped(dirty/locked)=$skipped  active(idle<gate)=$active"
fi

# 3b) Worker external drive: rebuildable caches and idle agent scratch
#     ($WORKER_EXTERNAL_VOLUME/agent-tmp and its tmp/, which worker shells use as TMPDIR).
prune_idle() {
  local dir=$1 e
  [ -d "$dir" ] || return 0
  for e in "$dir"/* "$dir"/.[!.]*; do
    [ -e "$e" ] || continue
    [ "$e" = "$dir/tmp" ] && continue
    if [ -z "$(find "$e" -mtime -"$AGENT_TMP_MAX_AGE_D" -print -quit 2>/dev/null)" ]; then
      rm -rf "$e" && log "removed idle scratch: $e"
    fi
  done
}
if [ -n "$WORKER_VOLUME" ] && [ -d "$WORKER_VOLUME" ] && ! is_internal "$WORKER_VOLUME"; then
  rm -rf "$WORKER_VOLUME/caches/npm/_npx"
  if command -v npm >/dev/null 2>&1 && [ -d "$WORKER_VOLUME/caches/npm" ]; then
    run_limited 120 "external npm cache clean" env npm_config_cache="$WORKER_VOLUME/caches/npm" npm cache clean --force \
      && log "external npm cache cleaned" || log "external npm cache clean failed/timed out (skipped)"
  fi
  prune_idle "$WORKER_VOLUME/agent-tmp"
  prune_idle "$WORKER_VOLUME/agent-tmp/tmp"
fi

# 4) Self-hosted runner storage (worker --runner Macs only). fleet-runner-job --cleanup
#    acts only on $WORKER_EXTERNAL_VOLUME/fleet-runner when that external drive is
#    mounted: it deletes leftover job guests and staging when no job holds the lock,
#    prunes Tart caches older than FLEET_CACHE_DAYS (14) and keeps guest images.
if [ -x "$HOME/.local/bin/fleet-runner-job" ]; then
  run_limited 600 "runner cache cleanup" "$HOME/.local/bin/fleet-runner-job" --cleanup \
    && log "runner/VM caches cleaned" || log "runner cache cleanup failed/timed out (skipped)"
fi

after=$(free_kib)
delta=$(( after - before ))
log "free after:  $(human_gib "$after")  (reclaimed $(human_gib "$delta"))"
log "=== aw-disk-cleanup done ==="
