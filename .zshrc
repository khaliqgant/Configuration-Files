# Path to your oh-my-zsh configuration.
ZSH=$HOME/.oh-my-zsh

ZSH_THEME="robbyrussell"

# Update Oh My Zsh without an interactive prompt.
DISABLE_UPDATE_PROMPT=true

export NVM_AUTO_USE=true

[[ -d "$HOME/.zsh/completions" ]] && fpath=("$HOME/.zsh/completions" $fpath)
plugins=($(<~/Configuration-Files/zshes/plugins.txt))

[[ -f "$ZSH/oh-my-zsh.sh" ]] && source "$ZSH/oh-my-zsh.sh"

# Customize to your needs...
typeset -U path PATH
path=(/usr/local/bin $path)

# set vim as editor
export VISUAL=vim
export EDITOR="$VISUAL"


#####################
# KJG's Customization
#####################

# Terminal Settings
bindkey -M viins 'jj' vi-cmd-mode
bindkey -v

# History
source ~/Configuration-Files/zshes/history.zsh
source ~/Configuration-Files/zshes/clipboardHistory.zsh

# Folder Nav
source ~/Configuration-Files/zshes/folder-nav.zsh

# Open Config Files
source ~/Configuration-Files/zshes/config.zsh

# Deploy
source ~/Configuration-Files/zshes/deploy.zsh

# load git aliases
source ~/Configuration-Files/zshes/git.zsh

# load docker shortcuts
source ~/Configuration-Files/zshes/docker.zsh

# load in path exports
source ~/Configuration-Files/zshes/path.zsh

# load other functions
source ~/Configuration-Files/zshes/functions/main.zsh

# load in histdb
source ~/Configuration-Files/zshes/histdb.zsh

# load in any custom private scripts
[[ -f ~/Dropbox/"Khaliq Gant"/KJG/Development/scripts.zsh ]] && source ~/Dropbox/"Khaliq Gant"/KJG/Development/scripts.zsh

# switch terraform versions on directory change
source ~/Configuration-Files/zshes/tfswitch.zsh

# Add RVM to PATH for scripting. Make sure this is the last PATH variable change.
export PATH="$PATH:$HOME/.rvm/bin"

# >>> conda initialize >>>
# !! Contents within this block are managed by 'conda init' !!
__conda_setup="$("$HOME/miniforge3/bin/conda" 'shell.zsh' 'hook' 2> /dev/null)"
if [ $? -eq 0 ]; then
    eval "$__conda_setup"
else
    if [ -f "$HOME/miniforge3/etc/profile.d/conda.sh" ]; then
        . "$HOME/miniforge3/etc/profile.d/conda.sh"
    else
        export PATH="$HOME/miniforge3/bin:$PATH"
    fi
fi
unset __conda_setup
# <<< conda initialize <<<

for _zsh_syntax_highlighting in \
  /opt/homebrew/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh \
  /usr/share/zsh/plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh \
  ~/.oh-my-zsh/custom/plugins/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
do
  [[ -f "$_zsh_syntax_highlighting" ]] && source "$_zsh_syntax_highlighting" && break
done
unset _zsh_syntax_highlighting

# pnpm
export PNPM_HOME="$HOME/Library/pnpm"
case ":$PATH:" in
  *":$PNPM_HOME:"*) ;;
  *) export PATH="$PNPM_HOME:$PATH" ;;
esac
# pnpm end

if (( $+commands[brew] )); then
  sdk="$(brew --prefix)/share/google-cloud-sdk"
  for init in path.zsh.inc completion.zsh.inc; do
    [[ -r "$sdk/$init" ]] && source "$sdk/$init"
  done
  unset sdk init
fi

# bun completions
[ -s "$HOME/.bun/_bun" ] && source "$HOME/.bun/_bun"

# bun
export BUN_INSTALL="$HOME/.bun"
export PATH="$BUN_INSTALL/bin:$PATH"

# opencode
export PATH=$HOME/.opencode/bin:$PATH
export PATH="$HOME/.local/bin:$PATH"

# Added by flyctl installer
export FLYCTL_INSTALL="$HOME/.fly"
export PATH="$FLYCTL_INSTALL/bin:$PATH"

# omnara
export OMNARA_INSTALL="$HOME/.omnara"
export PATH="$OMNARA_INSTALL/bin:$PATH"
if (( $+commands[npm] )); then export PATH="$(npm config get prefix)/bin:$PATH"; fi

[[ -f $HOME/.daytona.completion_script.zsh ]] && source $HOME/.daytona.completion_script.zsh

[[ -f ~/.secrets.zsh ]] && source ~/.secrets.zsh
# Worker nodes: external-drive workspace, TMPDIR and caches (no-op elsewhere)
[[ -f ~/Configuration-Files/zshes/worker.zsh ]] && source ~/Configuration-Files/zshes/worker.zsh
path=("$HOME/superset/bin" $path)

# Claude logins (separate via CLAUDE_CONFIG_DIR): claude-<name> = always that account, one per
# ~/.claude-<name> folder (new ones: claude-account add <name>). Plain claude = the login picked
# with claude-switch (none picked = ~/.claude, whatever it's logged into).
for d in ~/.claude-*(N/); do
  [[ -e $d/.claude.json ]] && alias "claude-${${d:t}#.claude-}=CLAUDE_CONFIG_DIR=$d claude"
done
# Codex logins the same way (CODEX_HOME): codex-<name> = ~/.codex-<name> (claude-account codex-add <name>)
for d in ~/.codex-*(N/); do alias "codex-${${d:t}#.codex-}=CODEX_HOME=$d codex"; done
unset d
if (( $+commands[claude-account] )); then
  alias claude-usage='claude-account usage'
  alias codex-switch='claude-account codex-switch'
  alias claude-switch='claude-account switch'
fi
claude() {
  local pick=$(cat ~/.claude-current 2>/dev/null)
  if [[ -z $CLAUDE_CONFIG_DIR && -n $pick ]]; then
    CLAUDE_CONFIG_DIR=$HOME/.claude-$pick command claude "$@"
  else
    command claude "$@"
  fi
}

path=("$HOME/.local/bin" "$HOME/.composal/bin" "$HOME/.codeium/windsurf/bin" $path)

[[ -d "$HOME/.stripe/bin" ]] && path=("$HOME/.stripe/bin" $path)

# Activate mise again so its tools win over the PATH entries added above
if (( $+commands[mise] )); then eval "$(mise activate zsh)"; fi
[[ -d "$HOME/.bun/bin" ]] && path=("$HOME/.bun/bin" $path)

# Keep Ollama models loaded between requests
export OLLAMA_KEEP_ALIVE="-1"

# grok
if [[ -d "$HOME/.grok/bin" ]]; then
  path=("$HOME/.grok/bin" $path)
  fpath=("$HOME/.grok/completions/zsh" $fpath)
  autoload -Uz compinit && compinit -C
fi

# Agent Relay sessions MCP token (macOS keychain, then a mode-0600 file; never stored here)
if (( $+commands[security] )); then
  _arst="$(security find-generic-password -s agent-relay-sessions -w 2>/dev/null)"
  [[ -n "$_arst" ]] && export AGENT_RELAY_SESSIONS_TOKEN="$_arst"
  unset _arst
fi
[ -z "${AGENT_RELAY_SESSIONS_TOKEN:-}" ] && [ -r "$HOME/.config/agent-relay/sessions-token" ] && export AGENT_RELAY_SESSIONS_TOKEN="$(cat "$HOME/.config/agent-relay/sessions-token")"
