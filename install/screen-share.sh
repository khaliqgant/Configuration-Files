#!/usr/bin/env bash
set -euo pipefail
umask 077
root=$(cd "$(dirname "$0")/.." && pwd)
home=${SCREEN_SHARE_HOME:-$HOME}
dir=$home/.config/screen-share
bin=$home/.local/bin/screen-share
if [[ -n ${dry:-} ]]; then echo "Install $bin from $root/bin/screen-share"; exit; fi
case "${1:-}" in
  ''|--restore) ;;
  *) echo "Usage: bash install/screen-share.sh [--restore]" >&2; exit 2 ;;
esac
mkdir -p "$dir" "$home/.local/bin"
chmod 700 "$dir"
if [[ -e "$bin" && ! -L "$bin" ]]; then
  mv "$bin" "$dir/previous-$(date +%Y%m%d%H%M%S)"
fi
ln -sfn "$root/bin/screen-share" "$bin"
[[ ${1:-} == --restore ]] || exit 0
stage=$(mktemp -d "$dir/restore.XXXXXX")
trap 'rm -rf "$stage"' EXIT
vault=${SCREEN_SHARE_VAULT:-Private}
op document get 'Screen Sharing - SSH inventory' --vault "$vault" --out-file "$stage/hosts"
ssh -F "$stage/hosts" -G localhost >/dev/null 2>&1
while read -r name item; do
  [[ $name =~ ^[a-zA-Z0-9_-]+$ && -n "$item" ]] || exit 1
  op read "op://$vault/$item/password" > "$stage/$name"
  [[ -s "$stage/$name" ]]
done < <(awk '$1=="#" && $2=="tunnel" { print $4,substr($0,index($0,$5)) }' "$stage/hosts")
chmod 600 "$stage"/*
mv "$stage"/* "$dir/"
if [[ ! -e "$home/.ssh/config" && ! -L "$home/.ssh/config" ]]; then
  mkdir -p "$home/.ssh"
  echo 'Include ~/.config/screen-share/hosts' > "$home/.ssh/config"
elif ! grep -Fq 'Include ~/.config/screen-share/hosts' "$home/.ssh/config"; then
  echo 'For SSH aliases, add Include ~/.config/screen-share/hosts to the start of ~/.ssh/config.'
fi
echo 'Restored the private host inventory and passwords. Run screen-share --list.'
