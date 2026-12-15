#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp PATH="$tmp/.local/bin:$PATH"
unset dry
for _ in 1 2; do bash "$root/install/screen-share.sh"; done
test -L "$HOME/.local/bin/screen-share"
cat > "$HOME/.config/screen-share/hosts" <<'HOSTS'
Host laptop laptop-long
    HostName laptop.example
Host desktop desktop-long
    HostName desktop.example
    # tunnel 12345 test Example
HOSTS
printf '#!/bin/bash\necho "$1"\n' > "$HOME/.local/bin/open"
printf '#!/bin/bash\nexit 0\n' > "$HOME/.local/bin/ssh"
chmod +x "$HOME/.local/bin/"{open,ssh}
[[ $(screen-share laptop-long) == vnc://laptop.example ]]
[[ $(screen-share desktop | tail -1) == vnc://127.0.0.1:12345 ]]
[[ $(screen-share desktop-long | tail -1) == vnc://127.0.0.1:12345 ]]
if screen-share missing 2>/dev/null; then exit 1; fi
if screen-share desktop --password 2>/dev/null > "$tmp/redirect"; then exit 1; fi
echo 'Screen sharing tests passed'
