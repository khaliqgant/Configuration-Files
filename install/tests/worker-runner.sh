#!/usr/bin/env bash
# Exercises install/worker-runner.sh and bin/fleet-runner-job with stub tart, op,
# security, curl, df and launchctl. Nothing is registered and no VM is started.
set -euo pipefail
root=$(cd "$(dirname "$0")/../.." && pwd)
command -v jq >/dev/null || { echo 'SKIP: jq not installed'; exit 0; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export HOME=$tmp/home PATH="$tmp/bin:$PATH" STUB_LOG=$tmp/stub.log
export MACHINE_PROFILE_ENV=$HOME/.config/machine-profile.env
export FLEET_RUNNER_HOSTNAME=sf-mini FLEET_FAILURE_BACKOFF=0 FLEET_RUNNER_SOFTNET=$tmp/no-softnet
unset dry MACHINE_PROFILE WORKER_EXTERNAL_VOLUME WORKER_RUNNER_FORCE WORKER_RUNNER_DENY_HOSTS OP_SERVICE_ACCOUNT_TOKEN
ext=$tmp/ext
mkdir -p "$tmp/bin" "$HOME/.config" "$ext" "$tmp/internal"
printf 'MACHINE_PROFILE=worker\nWORKER_EXTERNAL_VOLUME=%s\n' "$ext" > "$MACHINE_PROFILE_ENV"
SECRET=github_pat_TESTSECRET
JIT=SklUQ09ORklHLVRFU1Q=
fail() { echo "FAIL: $*"; exit 1; }
pass() { echo "  PASS: $*"; }
runner_sh() { bash "$root/install/worker-runner.sh" "$@"; }

# df: paths under $ext are the external drive; everything else is the internal disk.
cat > "$tmp/bin/df" <<SH
#!/bin/bash
path=\${@: -1}
case "\$path" in $ext|$ext/*) dev=/dev/disk7s1 ;; *) dev=/dev/disk3s5 ;; esac
printf 'Filesystem 1024-blocks Used Available Capacity Mounted\n%s 1000 1 524288000 1%% /x\n' "\$dev"
SH
if ! command -v shasum >/dev/null; then
  cat > "$tmp/bin/shasum" <<'SH'
#!/bin/bash
[[ "$1" == -a ]] && shift 2
exec sha256sum "$@"
SH
fi
cat > "$tmp/bin/tart" <<'SH'
#!/bin/bash
echo "tart TART_HOME=$TART_HOME $*" >> "$STUB_LOG"
case "$1" in
  --version) echo 2.43.0 ;;
  clone) mkdir -p "$TART_HOME/vms/$3" ;;
  delete) rm -rf "$TART_HOME/vms/$2" ;;
  run) sleep 30 ;;
  exec)
    if [[ "$*" == *'read -r config'* ]]; then
      IFS= read -r config
      echo "guest received jit=$config" >> "$STUB_LOG.jit"
      exit "${STUB_JOB_RC:-0}"
    fi ;;
esac
exit 0
SH
# op: only the runner-only service account can read the runner vault.
cat > "$tmp/bin/op" <<SH
#!/bin/bash
echo "op \$* token=\${OP_SERVICE_ACCOUNT_TOKEN:-none} session=\${OP_SESSION_test:-none}" >> "\$STUB_LOG"
case "\$1 \$2" in
  "vault list")
    case "\${OP_SERVICE_ACCOUNT_TOKEN:-}" in
      ops_RUNNER) echo '[{"name":"Fleet Runners"}]' ;;
      ops_EXTRA) echo '[{"name":"Fleet Runners"},{"name":"Other"}]' ;;
      ops_BROAD) echo '[{"name":"Fleet Runners"},{"name":"Worker Nodes"}]' ;;
      ops_WORKER) echo '[{"name":"Worker Nodes"}]' ;;
      *) exit 1 ;;
    esac ;;
  read*)
    case "\${OP_SERVICE_ACCOUNT_TOKEN:-}" in ops_RUNNER|ops_RUNNER_ENV) echo '$SECRET' ;; *) exit 1 ;; esac ;;
esac
SH
cat > "$tmp/bin/security" <<'SH'
#!/bin/bash
echo "security $*" >> "$STUB_LOG"
[[ "$1" == find-generic-password ]] && echo "${STUB_KEYCHAIN_TOKEN:-ops_RUNNER}"
exit 0
SH
cat > "$tmp/bin/curl" <<SH
#!/bin/bash
echo "curl \$*" >> "\$STUB_LOG"
config=''
[[ " \$* " != *" --config - "* ]] || config=\$(cat)
[[ "\$config" == *'Bearer $SECRET'* ]] && echo "curl auth via stdin" >> "\$STUB_LOG"
while [[ \$# -gt 0 ]]; do
  case "\$1" in
    --data) printf '%s' "\$2" > "\$STUB_LOG.body"; shift ;;
    -o) out=\$2; shift ;;
  esac
  shift
done
[[ -z "\${out:-}" ]] || { echo "runner-\$(basename "\$out")" > "\$out"; exit 0; }
[[ "\$config" == *DELETE* || "\$*" == *DELETE* ]] && exit 0
echo '{"runner":{"id":42},"encoded_jit_config":"$JIT"}'
SH
printf '#!/bin/bash\necho "launchctl $*" >> "$STUB_LOG"\n[[ "$1" == print ]] && exit 1\nexit 0\n' > "$tmp/bin/launchctl"
printf '#!/bin/bash\necho "brew $*" >> "$STUB_LOG"\n[[ "$1" == --prefix ]] && echo /opt/homebrew\nexit 0\n' > "$tmp/bin/brew"
printf '#!/bin/bash\ncase "$1" in -s) echo Darwin ;; -m) echo arm64 ;; *) echo Darwin ;; esac\n' > "$tmp/bin/uname"
printf '#!/bin/bash\nexit 0\n' > "$tmp/bin/tmutil"
chmod +x "$tmp/bin/"*
# Stub tarballs are named after their destination; pin their digests for this test.
chmod +x "$tmp/bin/"*
digest() { printf '%s\n' "$1" | shasum -a 256 | awk '{print $1}'; }
FLEET_RUNNER_SHA_OSX=$(digest runner-actions-runner-osx-arm64-2.339.0.tar.gz.part)
FLEET_RUNNER_SHA_LINUX=$(digest runner-actions-runner-linux-arm64-2.339.0.tar.gz.part)
export FLEET_RUNNER_SHA_OSX FLEET_RUNNER_SHA_LINUX

echo "=== host gate ==="
out=$(FLEET_RUNNER_HOSTNAME=finn-mini dry=echo runner_sh install)
grep -q 'runner deny list' <<< "$out" && ! grep -q 'cirruslabs/cli/tart' <<< "$out" || fail "finn-mini not skipped"
pass "finn-mini skips runner setup by default"
out=$(FLEET_RUNNER_HOSTNAME=finn-mini dry=echo runner_sh install --force-runner)
grep -q 'cirruslabs/cli/tart' <<< "$out" || fail "--force-runner did not override"
pass "--force-runner overrides the deny list"
out=$(FLEET_RUNNER_HOSTNAME=finn-mini WORKER_RUNNER_FORCE=1 dry=echo runner_sh install)
grep -q 'cirruslabs/cli/tart' <<< "$out" || fail "WORKER_RUNNER_FORCE=1 did not override"
pass "WORKER_RUNNER_FORCE=1 overrides the deny list"
out=$(FLEET_RUNNER_HOSTNAME=lab-mini WORKER_RUNNER_DENY_HOSTS="lab-mini, other" dry=echo runner_sh install)
grep -q 'runner deny list' <<< "$out" || fail "custom deny list ignored"
pass "WORKER_RUNNER_DENY_HOSTS is honoured"
if FLEET_RUNNER_HOSTNAME=finn-mini runner_sh add-slot finn-mini-relay --repo A/b >/dev/null 2>&1; then fail "add-slot ran on finn-mini"; fi
pass "add-slot refuses a denied host"

echo "=== storage guard ==="
if WORKER_EXTERNAL_VOLUME=$tmp/internal runner_sh install >/dev/null 2>&1; then fail "accepted an internal-disk volume"; fi
[[ ! -e "$tmp/internal/fleet-runner" ]] || fail "created runner data on the internal disk"
pass "internal disk refused"
if MACHINE_PROFILE_ENV=/dev/null runner_sh install >/dev/null 2>&1; then fail "installed without WORKER_EXTERNAL_VOLUME"; fi
pass "WORKER_EXTERNAL_VOLUME required"

echo "=== install ==="
runner_sh install > "$tmp/install.out"
for d in tart-home tmp runner state slots; do [[ -d "$ext/fleet-runner/$d" ]] || fail "missing $d on the external drive"; done
[[ -f "$ext/fleet-runner/runner/actions-runner-osx-arm64-2.339.0.tar.gz" && -f "$ext/fleet-runner/runner/actions-runner-linux-arm64-2.339.0.tar.gz" ]] || fail "runner tarballs missing"
[[ -x "$HOME/.local/bin/fleet-runner-job" ]] || fail "wrapper not installed"
grep -q 'brew install cirruslabs/cli/softnet' "$STUB_LOG" || fail "softnet not installed"
grep -q 'sudo install -o root -g staff -m 4750' "$tmp/install.out" || fail "Softnet owner step not printed"
if grep -q 'launchctl bootstrap' "$STUB_LOG"; then fail "install registered something"; fi
pass "install puts everything on the external drive and registers nothing"

echo "=== slots ==="
runner_sh add-slot sf-mini-relay --repo AgentWorkforce/relay-app >/dev/null
runner_sh add-slot dogpatch-mini-cloud --repo AgentWorkforce/cloud --os linux >/dev/null
grep -qx 'REPO=AgentWorkforce/relay-app' "$HOME/.config/fleet-runner/sf-mini-relay.env"
grep -qx 'GUEST_OS=linux' "$HOME/.config/fleet-runner/dogpatch-mini-cloud.env"
if grep -vi '^OP_REF=' "$HOME/.config/fleet-runner/sf-mini-relay.env" | grep -qi 'token\|pat_\|ops_'; then fail "secret in slot config"; fi
for bad in "Bad_Slot --repo A/b" "ok-slot --repo nope" "ok-slot --repo A/b --os windows"; do
  # shellcheck disable=SC2086
  if runner_sh add-slot $bad >/dev/null 2>&1; then fail "add-slot accepted: $bad"; fi
done
pass "add-slot writes secret-free slot configs and validates input"

echo "=== disposable guest job ==="
: > "$STUB_LOG"
out=$("$HOME/.local/bin/fleet-runner-job" sf-mini-relay 2>&1) && fail "job ran without Softnet isolation"
grep -q 'Softnet helper missing' <<< "$out" || fail "wrong isolation error: $out"
if grep -q 'tart.* clone\|curl' "$STUB_LOG"; then fail "guest booted or runner minted without isolation"; fi
pass "no guest boots without egress isolation"
echo 'ALLOW_SHARED_NETWORK=1' >> "$HOME/.config/fleet-runner/sf-mini-relay.env"
echo 'ALLOW_SHARED_NETWORK=1' >> "$HOME/.config/fleet-runner/dogpatch-mini-cloud.env"
: > "$STUB_LOG"
OP_SERVICE_ACCOUNT_TOKEN=ops_WORKER OP_SESSION_test=sess "$HOME/.local/bin/fleet-runner-job" sf-mini-relay 2> "$tmp/job.err"
grep -q "tart TART_HOME=$ext/fleet-runner/tart-home clone ghcr.io/cirruslabs/macos-sequoia-xcode:16.4 fleet-sf-mini-relay-job" "$STUB_LOG" || fail "guest not cloned on the external drive"
grep -q "run --no-graphics.*--dir input:$ext/fleet-runner/slots/sf-mini-relay/input:ro fleet-sf-mini-relay-job" "$STUB_LOG" || fail "guest not started with read-only staging"
grep -qx "guest received jit=$JIT" "$STUB_LOG.jit" || fail "JIT config did not reach the guest on stdin"
grep -q 'security find-generic-password -s fleet-runner-op' "$STUB_LOG" || fail "op token not read from Keychain"
grep -q 'op read op://Fleet Runners/Fleet Runner GitHub/credential token=ops_RUNNER session=none' "$STUB_LOG" || fail "GitHub credential not read from the runner vault with the runner-only token"
if grep -q 'token=ops_WORKER' "$STUB_LOG"; then fail "shared Worker Nodes token used for the runner credential"; fi
grep -q 'curl auth via stdin' "$STUB_LOG" || fail "credential not sent on stdin"
jq -e '.labels == ["self-hosted","macOS","ARM64","sf-mini-relay"] and (.name | startswith("sf-mini-relay-"))' "$STUB_LOG.body" >/dev/null || fail "wrong runner labels: $(cat "$STUB_LOG.body")"
grep -q 'repos/AgentWorkforce/relay-app/actions/runners/generate-jitconfig' "$STUB_LOG" || fail "not registered per repo"
grep -q "tart .*delete fleet-sf-mini-relay-job" "$STUB_LOG" || fail "guest not deleted"
[[ ! -e "$ext/fleet-runner/tart-home/vms/fleet-sf-mini-relay-job" && ! -e "$ext/fleet-runner/slots/sf-mini-relay/input" ]] || fail "guest or staging left behind"
[[ ! -e "$ext/fleet-runner/job.lock.d" ]] || fail "lock left behind"
grep -q 'idle last job ok' "$ext/fleet-runner/state/sf-mini-relay.state"
if grep -rqF -e "$SECRET" -e "$JIT" "$ext" "$HOME" "$tmp/job.err" "$STUB_LOG"; then fail "credential or JIT config written to disk or logs"; fi
pass "one job: fresh guest on the external drive, ephemeral per-repo runner, guest deleted, no secrets on disk"

: > "$STUB_LOG"; rm -f "$STUB_LOG.jit"
"$HOME/.local/bin/fleet-runner-job" dogpatch-mini-cloud 2>/dev/null
jq -e '.labels == ["self-hosted","Linux","ARM64","dogpatch-mini-cloud"]' "$STUB_LOG.body" >/dev/null || fail "wrong Linux labels"
grep -q 'mount -t virtiofs' "$STUB_LOG" || fail "Linux guest share not mounted"
grep -q 'installdependencies.sh' "$STUB_LOG" || fail "Linux runner dependencies not ensured"
pass "Linux guest slot uses Linux labels"

: > "$STUB_LOG"
if STUB_JOB_RC=3 FLEET_RUNNER_OP_TOKEN=ops_RUNNER_ENV "$HOME/.local/bin/fleet-runner-job" sf-mini-relay 2>/dev/null; then fail "failed job reported success"; fi
grep -q 'curl.*-X DELETE.*actions/runners/42' "$STUB_LOG" || fail "failed runner registration not removed"
grep -q "tart .*delete fleet-sf-mini-relay-job" "$STUB_LOG" || fail "guest not deleted after failure"
if grep -q 'security find-generic-password' "$STUB_LOG"; then fail "Keychain used although FLEET_RUNNER_OP_TOKEN was set"; fi
grep -q 'idle last job failed' "$ext/fleet-runner/state/sf-mini-relay.state"
pass "a failed job still deletes its guest and its registration"

: > "$STUB_LOG"
if WORKER_EXTERNAL_VOLUME=$tmp/unplugged "$HOME/.local/bin/fleet-runner-job" sf-mini-relay 2>/dev/null; then fail "ran with the drive unplugged"; fi
if grep -q '^tart\|^curl' "$STUB_LOG"; then fail "touched tart or GitHub without the drive"; fi
pass "no job without the external drive"

echo "=== runner vault separation ==="
if runner_sh add-slot shared-slot --repo A/b --op-ref "op://Worker Nodes/Fleet Runner GitHub/credential" >/dev/null 2>&1; then fail "slot accepted a Worker Nodes OP_REF"; fi
cp "$HOME/.config/fleet-runner/dogpatch-mini-cloud.env" "$HOME/.config/fleet-runner/shared-slot.env"
sed -i.bak 's|^OP_REF=.*|OP_REF="op://Worker Nodes/x/credential"|' "$HOME/.config/fleet-runner/shared-slot.env"
: > "$STUB_LOG"
out=$("$HOME/.local/bin/fleet-runner-job" shared-slot 2>&1) && fail "wrapper ran a slot whose OP_REF is in Worker Nodes"
grep -q "must not point at the shared 'Worker Nodes' vault" <<< "$out" || fail "wrong error: $out"
if grep -q '^op \|^tart' "$STUB_LOG"; then fail "wrapper touched op or tart for a Worker Nodes OP_REF"; fi
rm -f "$HOME/.config/fleet-runner/shared-slot.env"*
out=$(runner_sh verify-op-token) || fail "runner-only token rejected"
grep -q "Runner token OK" <<< "$out" || fail "verify output: $out"
for bad in ops_WORKER ops_BROAD notatoken; do
  if STUB_KEYCHAIN_TOKEN=$bad runner_sh verify-op-token >/dev/null 2>&1; then fail "verify-op-token accepted $bad"; fi
done
out=$(STUB_KEYCHAIN_TOKEN=ops_EXTRA runner_sh verify-op-token) || fail "extra-vault token rejected"
grep -q 'WARNING: the runner token can also read: Other' <<< "$out" || fail "no least-privilege warning"
if FLEET_RUNNER_VAULT="Fleet Runners" WORKER_TOKENS_VAULT="Fleet Runners" bash "$root/install/worker-tokens.sh" >/dev/null 2>&1; then fail "worker-tokens read the runner vault"; fi
pass "runner credentials only from the runner vault with the runner-only token; Worker Nodes refused both ways"

echo "=== cleanup ==="
mkdir -p "$ext/fleet-runner/tart-home/vms/fleet-old-job" "$ext/fleet-runner/tart-home/vms/fleet-base-keep"
: > "$STUB_LOG"
"$HOME/.local/bin/fleet-runner-job" --cleanup 2>/dev/null
[[ ! -e "$ext/fleet-runner/tart-home/vms/fleet-old-job" ]] || fail "leftover job guest kept"
[[ -d "$ext/fleet-runner/tart-home/vms/fleet-base-keep" ]] || fail "non-job VM removed"
grep -q 'prune --entries=caches --older-than=14' "$STUB_LOG" || fail "Tart caches not pruned"
mkdir -p "$ext/fleet-runner/tart-home/vms/fleet-busy-job" "$ext/fleet-runner/job.lock.d"
echo $$ > "$ext/fleet-runner/job.lock.d/pid"
"$HOME/.local/bin/fleet-runner-job" --cleanup 2>/dev/null
[[ -d "$ext/fleet-runner/tart-home/vms/fleet-busy-job" ]] || fail "cleanup removed a running job's guest"
rm -rf "$ext/fleet-runner/job.lock.d"
grep -q 'fleet-runner-job" --cleanup' "$root/launchd/aw-disk-cleanup.sh" || fail "aw-disk-cleanup does not run runner cleanup"
pass "cleanup removes leftovers, prunes caches, spares running jobs; wired into aw-disk-cleanup"

echo "=== LaunchAgent ==="
: > "$STUB_LOG"
runner_sh enable sf-mini-relay >/dev/null
plist=$HOME/Library/LaunchAgents/com.khaliqgant.fleet-runner.sf-mini-relay.plist
grep -q '<string>com.khaliqgant.fleet-runner.sf-mini-relay</string>' "$plist"
grep -q "<string>$HOME/.local/bin/fleet-runner-job</string>" "$plist"
grep -q 'launchctl bootstrap gui/.* '"$plist" "$STUB_LOG" || fail "enable did not bootstrap"
out=$(runner_sh status)
grep -q 'sf-mini-relay: plist present but not loaded' <<< "$out" || fail "status wrong: $out"
if runner_sh status --check >/dev/null; then fail "status --check passed with an unloaded agent"; fi
runner_sh disable sf-mini-relay >/dev/null
[[ ! -e "$plist" ]] && grep -q 'launchctl bootout gui/.*/com.khaliqgant.fleet-runner.sf-mini-relay' "$STUB_LOG" || fail "disable incomplete"
[[ -f "$HOME/.config/fleet-runner/sf-mini-relay.env" ]] || fail "disable removed config"
runner_sh status --check >/dev/null || fail "status --check failed for disabled slots"
runner_sh uninstall sf-mini-relay >/dev/null
[[ ! -e "$HOME/.config/fleet-runner/sf-mini-relay.env" ]] || fail "uninstall kept config"
if FLEET_RUNNER_HOSTNAME=finn-mini runner_sh enable dogpatch-mini-cloud >/dev/null 2>&1; then fail "enable ran on finn-mini"; fi
pass "enable/disable/uninstall and status"

echo 'Worker runner tests passed'
