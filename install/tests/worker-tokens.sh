#!/usr/bin/env bash
# Exercises install/worker-tokens.sh against stub op, gh and ssh-keygen commands.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp/home PATH="$tmp/bin:$PATH" MACHINE_PROFILE_ENV=/dev/null
export OP_SERVICE_ACCOUNT_TOKEN=test-service-account
unset dry WORKER_TOKENS_VAULT WORKER_TOKENS_ITEM WORKER_TOKENS_ENV_DOCUMENT
mkdir -p "$HOME" "$tmp/bin"
perm() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }

cat > "$tmp/bin/op" <<'OP'
#!/bin/bash
case "$1 $2" in
  "item get") [[ "$3" == "Worker Node Bootstrap" && "$5" == "Worker Nodes" ]] ;;
  "read op://Worker Nodes/Worker Node Bootstrap/github-token") echo 'ghp_SECRETTOKEN' ;;
  "read op://Worker Nodes/Worker Node Bootstrap/ssh-private-key") echo 'PRIVATE-KEY-SECRET' ;;
  "read op://Worker Nodes/Worker Node Bootstrap/relay-workspace") echo '0000-test-workspace' ;;
  "document get")
    [[ "$3" == "Worker Node env" ]] || exit 1
    out=${@: -1}
    printf '# API keys\nexport OPENAI_API_KEY=sk-SECRET\nANTHROPIC_API_KEY=sk-ant-SECRET\n' > "$out" ;;
  *) exit 1 ;;
esac
OP
cat > "$tmp/bin/gh" <<'GH'
#!/bin/bash
log=$HOME/gh.log
case "$1 $2" in
  "auth login") echo "login $* stdin=$(cat)" >> "$log" ;;
  "auth setup-git") echo "setup-git" >> "$log" ;;
  "auth status") exit 0 ;;
  "api meta") echo 'ssh-ed25519 AAAATESTKEY' ;;
esac
GH
cat > "$tmp/bin/ssh-keygen" <<'KG'
#!/bin/bash
echo 'ssh-ed25519 AAAAPUBLIC worker'
KG
chmod +x "$tmp/bin/"*

for _ in 1 2; do
  output=$(bash "$root/install/worker-tokens.sh" 2>&1)
done
if grep -q SECRET <<< "$output"; then echo "FAIL: secret value printed"; exit 1; fi
grep -q 'GitHub CLI and git credentials' <<< "$output"
grep -q 'stdin=ghp_SECRETTOKEN' "$HOME/gh.log"
if grep 'login' "$HOME/gh.log" | grep -q 'ghp_SECRETTOKEN.*stdin\|--with-token ghp'; then echo "FAIL: token passed as an argument"; exit 1; fi
grep -q setup-git "$HOME/gh.log"
[[ $(perm "$HOME/.config/worker-tokens") == 700 ]]
[[ $(perm "$HOME/.ssh/worker_ed25519") == 600 ]]
[[ $(cat "$HOME/.ssh/worker_ed25519") == PRIVATE-KEY-SECRET ]]
[[ $(grep -c '^Host github.com' "$HOME/.ssh/config") == 1 ]]
[[ $(grep -c '^github.com ' "$HOME/.ssh/known_hosts") == 1 ]]
[[ $(cat "$HOME/.config/worker-tokens/relay-workspace") == 0000-test-workspace ]]
[[ $(perm "$HOME/.config/worker-tokens/relay-workspace") == 600 ]]
[[ $(perm "$HOME/.config/worker-tokens/env.zsh") == 600 ]]
grep -q OPENAI_API_KEY "$HOME/.config/worker-tokens/env.zsh"
[[ $(perm "$HOME/.secrets.zsh") == 600 ]]
[[ $(grep -c worker-tokens/env.zsh "$HOME/.secrets.zsh") == 1 ]]
if ls "$HOME/.config/worker-tokens" | grep -q restore; then echo "FAIL: staging directory left behind"; exit 1; fi

# A malformed env document is rejected without replacing the existing one.
sed -i.bak 's/export OPENAI_API_KEY=sk-SECRET/rm -rf ~/' "$tmp/bin/op"
if bash "$root/install/worker-tokens.sh" >/dev/null 2>&1; then echo "FAIL: accepted a non-assignment env line"; exit 1; fi
grep -q OPENAI_API_KEY "$HOME/.config/worker-tokens/env.zsh"

# The shared worker restore never reads the runner vault.
if WORKER_TOKENS_VAULT="Fleet Runners" bash "$root/install/worker-tokens.sh" >/dev/null 2>&1; then echo "FAIL: read the runner vault"; exit 1; fi

# A missing item fails loudly.
if WORKER_TOKENS_ITEM=Nope bash "$root/install/worker-tokens.sh" >/dev/null 2>&1; then echo "FAIL: missing item accepted"; exit 1; fi
out=$(dry=echo bash "$root/install/worker-tokens.sh")
grep -q "vault 'Worker Nodes'" <<< "$out"
echo 'Worker token tests passed'
