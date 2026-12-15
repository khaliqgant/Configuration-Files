#!/usr/bin/env bash
set -e
dry=${dry:-}
config=$(cd "$(dirname "$0")/.." && pwd)
# Preserve existing files on the first run. Never link a private or untracked dotfile.
backup="$HOME/.local/state/configuration-files/$(date +%Y%m%d-%H%M%S)"
link_config() {
    local source=$1 target=$2
    if [[ -L "$target" && "$(readlink "$target")" == "$source" ]]; then return 0; fi
    if [[ -e "$target" || -L "$target" ]]; then
        $dry mkdir -p -m 700 "$backup"
        $dry mv "$target" "$backup/$(basename "$target")"
    fi
    $dry ln -s "$source" "$target"
}
for file in .ackrc .curlrc .gitconfig .global-gitignore .gvimrc .jshinrtc .leptonrc .nvmrc .prettierrc .vimrc.bundles.local .vimrc.local .zprofile .zshrc; do
    [[ -f "$config/$file" ]] && link_config "$config/$file" "$HOME/$file"
done

private="$HOME/Dropbox/Khaliq Gant/KJG"
if [[ -d "$private/.aws" && ! -e "$HOME/.aws" ]]; then
    $dry ln -s "$private/.aws" "$HOME/.aws"
fi
link_config "$HOME/.global-gitignore" "$HOME/.gitignore"
$dry mkdir -p "$HOME/.config/mise"
link_config "$config/mise.toml" "$HOME/.config/mise/config.toml"
if [[ "$(uname)" == Darwin ]]; then
    bash "$(dirname "$0")/screen-share.sh"
fi

# Omarchy/Hyprland (Linux only) — only the files we've actually customized,
# not the full ~/.config/hypr and ~/.config/omarchy trees.
if [[ -d ~/.config/hypr ]]; then
    echo "Symlinking Hyprland config overrides"
    $dry ln -sf ~/Configuration-Files/hypr/bindings.lua ~/.config/hypr/bindings.lua
    $dry ln -sf ~/Configuration-Files/hypr/monitors.lua ~/.config/hypr/monitors.lua
fi

if [[ -d ~/.config/omarchy ]]; then
    echo "Symlinking Omarchy shell config"
    $dry ln -sf ~/Configuration-Files/omarchy/shell.json ~/.config/omarchy/shell.json
fi
