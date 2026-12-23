# shellcheck shell=bash
# Worker workspace helpers (external-drive workspace root). Source install/lib/profile.sh
# first. Used by install/worker-workspace.sh and install/check.sh.
#
#   WORKER_EXTERNAL_VOLUME  the worker's external drive, e.g. /Volumes/T7
#   WORKER_PROJECTS_DIR     where agents clone repos and create worktrees
#                           (default $WORKER_EXTERNAL_VOLUME/Projects)
# Both come from the environment or ~/.config/machine-profile.env.

# Mount points whose device counts as the internal disk.
workspace_internal_mounts=${AW_INTERNAL_MOUNTS:-/ /System/Volumes/Data}

workspace_device_of() { df -P "$1" 2>/dev/null | awk 'NR==2{print $1}'; }

# workspace_is_internal PATH -> 0 when PATH is on the internal disk (or unreadable).
workspace_is_internal() {
    local dev m
    dev=$(workspace_device_of "$1")
    [[ -n "$dev" ]] || return 0
    for m in $workspace_internal_mounts; do
        [[ "$dev" == "$(workspace_device_of "$m")" ]] && return 0
    done
    return 1
}

worker_volume() {
    local v=${WORKER_EXTERNAL_VOLUME:-}
    [[ -n "$v" ]] || v=$(profile_env_value WORKER_EXTERNAL_VOLUME)
    printf '%s' "${v%/}"
}

worker_projects_dir() {
    local p=${WORKER_PROJECTS_DIR:-} v
    [[ -n "$p" ]] || p=$(profile_env_value WORKER_PROJECTS_DIR)
    v=$(worker_volume)
    [[ -n "$p" || -z "$v" ]] || p=$v/Projects
    printf '%s' "${p%/}"
}

# internal_work_items -> agent clones and worktrees left on the internal drive, one per
# line: linked worktrees under ~/Projects and /private/tmp, clones under
# ~/Projects/AgentWorkforce. Paths that resolve to an external drive are left out.
internal_work_items() {
    local projects=${AW_PROJECTS_ROOT:-$HOME/Projects} tmp_root=${AW_TMP_ROOT:-/private/tmp} item
    {
        if [[ -d "$projects" ]]; then
            find -H "$projects" -maxdepth 5 \( -name node_modules -o -name '*.app' \) -prune -o -name .git -type f -print 2>/dev/null || true
        fi
        if [[ -d "$projects/AgentWorkforce" ]]; then
            find -H "$projects/AgentWorkforce" -maxdepth 4 \( -name node_modules -o -name '*.app' \) -prune -o -name .git -type d -print 2>/dev/null || true
        fi
        if [[ -d "$tmp_root" ]]; then
            find "$tmp_root" -maxdepth 4 \( -name node_modules -o -name '*.app' \) -prune -o -name .git -type f -print 2>/dev/null || true
        fi
    } | sed 's|/\.git$||' | sort -u | while IFS= read -r item; do
        if workspace_is_internal "$item"; then printf '%s\n' "$item"; fi
    done
    return 0
}
