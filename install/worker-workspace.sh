#!/usr/bin/env bash
# Sets up the external-drive workspace on a worker Mac and the standing rule for agents:
# work only on the external drive, and always clean up.
#
#   - checks WORKER_EXTERNAL_VOLUME is a mounted external drive (never the internal disk)
#   - creates $WORKER_PROJECTS_DIR (default <volume>/Projects), <volume>/agent-tmp/tmp
#     (worker shells' TMPDIR) and <volume>/caches, and records WORKER_PROJECTS_DIR in
#     ~/.config/machine-profile.env
#   - writes a managed "Worker node rules" block into ~/.claude/CLAUDE.md and
#     ~/.codex/AGENTS.md (replaced on every run; the rest of each file is kept)
# Run by bash install/run.sh --profile=worker (step workspace). Safe to re-run.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=lib/profile.sh
source "$root/install/lib/profile.sh"
# shellcheck source=lib/workspace.sh
source "$root/install/lib/workspace.sh"
dry=${dry:-}
begin='<!-- BEGIN worker-node rules (managed by Configuration-Files install/worker-workspace.sh) -->'
end='<!-- END worker-node rules -->'

volume=$(worker_volume)
if [[ -z "$volume" ]]; then
    echo "WARNING: WORKER_EXTERNAL_VOLUME is not set. Agents on a worker must work only on the external drive:"
    echo "  echo 'WORKER_EXTERNAL_VOLUME=/Volumes/<drive>' >> $machine_profile_env && bash install/worker-workspace.sh"
    exit 0
fi
projects=$(worker_projects_dir)
agent_tmp=$volume/agent-tmp

rules() {
    cat <<EOF
$begin
## Worker node rules

This Mac is a worker node. These rules always apply:

- **Work only on the external drive.** Clone repositories and create worktrees under
  \`$projects\`, and keep scratch files under \`$agent_tmp\` (worker shells set \`TMPDIR\`
  to \`$agent_tmp/tmp\`). Never create repositories, worktrees, \`node_modules\` or build
  output under \`~/Projects\`, \`~/Sites\`, \`/tmp\` or \`/private/tmp\` on the internal disk.
- **If \`$volume\` is not mounted, stop and report it.** Do not fall back to the internal disk.
- **Always clean up.** When a task ends, push what you need, then \`git worktree remove\`
  your worktrees, delete the scratch directories and temporary files you created, and stop
  processes you started.
- Once explicitly enabled, the weekly \`worker-cache-cleanup\` job removes only allowlisted
  rebuildable folders in worktrees with no activity for at least 10 days on this drive.
  It preserves worktrees, reports, evidence and scratch. See launchd/README.md for migration
  from the incompatible legacy \`aw-disk-cleanup\` job and for the shell watchdog.
$end
EOF
}

if [[ -n "$dry" ]]; then
    echo "Check $volume is a mounted external drive; create $projects, $agent_tmp/tmp, $volume/caches"
    echo "Write the worker-node rules block (work only on $projects, always clean up) to ~/.claude/CLAUDE.md and ~/.codex/AGENTS.md"
    exit 0
fi

[[ -d "$volume" ]] || { echo "$volume is not mounted. Mount the external drive, then re-run." >&2; exit 1; }
if workspace_is_internal "$volume"; then
    echo "$volume is on the internal disk. WORKER_EXTERNAL_VOLUME must be an external drive." >&2
    exit 1
fi
mkdir -p "$projects" "$agent_tmp/tmp" "$volume/caches"
chmod 700 "$agent_tmp"
if workspace_is_internal "$projects"; then
    echo "$projects resolves to the internal disk. Point WORKER_PROJECTS_DIR at the external drive." >&2
    exit 1
fi
if [[ -z "$(profile_env_value WORKER_PROJECTS_DIR)" ]]; then
    mkdir -p "$(dirname "$machine_profile_env")"
    echo "WORKER_PROJECTS_DIR=$projects" >> "$machine_profile_env"
fi

# write_rules FILE: replace the managed block, keeping everything else in FILE.
write_rules() {
    local file=$1 tmp
    mkdir -p "$(dirname "$file")"
    touch "$file"
    tmp=$(mktemp "$file.XXXXXX")
    awk -v b="$begin" -v e="$end" '$0 == b {skip=1} !skip {print} $0 == e {skip=0}' "$file" |
        sed -e :a -e '/^\n*$/{$d;N;ba' -e '}' > "$tmp"
    { [[ -s "$tmp" ]] && echo; rules; } >> "$tmp"
    chmod 644 "$tmp"
    mv "$tmp" "$file"
}
write_rules "$HOME/.claude/CLAUDE.md"
write_rules "$HOME/.codex/AGENTS.md"

echo "Worker workspace: $projects (scratch $agent_tmp) on $volume"
echo "Worker-node rules written to ~/.claude/CLAUDE.md and ~/.codex/AGENTS.md"
leftovers=$(internal_work_items | wc -l | tr -d ' ')
if [[ "$leftovers" -gt 0 ]]; then
    echo "WARNING: $leftovers repo(s)/worktree(s) on the internal drive; move them under $projects:"
    internal_work_items | head -10 | sed 's/^/  /'
fi
