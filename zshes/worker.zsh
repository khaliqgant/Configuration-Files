# Worker-node shell environment. Loaded by .zshrc on every Mac; does nothing unless
# ~/.config/machine-profile.env (or $MACHINE_PROFILE) says MACHINE_PROFILE=worker.
# Agents on worker nodes work only on the external drive: this points TMPDIR and the
# package caches there and warns when a shell starts in the internal ~/Projects.
() {
  local env_file=${MACHINE_PROFILE_ENV:-$HOME/.config/machine-profile.env} line key value
  local -A cfg
  if [[ -r $env_file ]]; then
    while IFS= read -r line; do
      line=${line#export }
      [[ $line == (MACHINE_PROFILE|WORKER_EXTERNAL_VOLUME|WORKER_PROJECTS_DIR)=* ]] || continue
      key=${line%%=*} value=${line#*=}
      value=${value%\"} value=${value#\"} value=${value%\'} value=${value#\'}
      cfg[$key]=$value
    done < $env_file
  fi
  [[ ${MACHINE_PROFILE:-${cfg[MACHINE_PROFILE]}} == worker ]] || return 0
  local volume=${WORKER_EXTERNAL_VOLUME:-${cfg[WORKER_EXTERNAL_VOLUME]}}
  volume=${volume%/}
  export MACHINE_PROFILE=worker
  if [[ -z $volume ]]; then
    [[ -o interactive ]] && print -u2 "worker: set WORKER_EXTERNAL_VOLUME in $env_file (agents work only on the external drive)"
    return 0
  fi
  export WORKER_EXTERNAL_VOLUME=$volume
  export WORKER_PROJECTS_DIR=${WORKER_PROJECTS_DIR:-${cfg[WORKER_PROJECTS_DIR]:-$volume/Projects}}
  export AGENT_TMP_DIR=$volume/agent-tmp
  if [[ ! -d $volume || ! -w $volume ]]; then
    [[ -o interactive ]] && print -u2 "worker: external drive $volume is not mounted; do not work on the internal disk"
    return 0
  fi
  mkdir -p "$AGENT_TMP_DIR/tmp" "$volume/caches" 2>/dev/null
  export TMPDIR=$AGENT_TMP_DIR/tmp
  export npm_config_cache=$volume/caches/npm
  export UV_CACHE_DIR=$volume/caches/uv
  export BUN_INSTALL_CACHE_DIR=$volume/caches/bun
  export PNPM_STORE_DIR=$volume/caches/pnpm
  alias wp='cd "$WORKER_PROJECTS_DIR"'
  if [[ -o interactive && ( $PWD == $HOME/Projects || $PWD == $HOME/Projects/* ) ]]; then
    print -u2 "worker: this is the internal drive; work under $WORKER_PROJECTS_DIR (alias wp)"
  fi
}
