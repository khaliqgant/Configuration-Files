# Worker cache cleanup and shell watchdog

Worker bootstrap uses `install/worker-jobs.sh` to **stage**, never enable, these
additional per-user LaunchAgents. Existing `aw-disk-cleanup` behavior, its installer,
worker bootstrap step, checks, workspace rules and runner cleanup remain unchanged.
`install/worker-prune.sh` still only audits/removes coordinator apps.

| Job | Schedule (local time) | Behavior |
| --- | --- | --- |
| `com.khaliqgant.worker-cache-cleanup` | Sunday 04:15 | Cache-only cleanup on one UUID-pinned external volume |
| `com.khaliqgant.worker-shell-watchdog` | Every 300 seconds | 10-second shell probe; deduplicated Relay alert and recovery notice |

## Cleanup boundaries

The exact case-sensitive allowlist is `node_modules`, `DerivedData`, `target`,
`.build`, `.next`. No other basename, whole worktree, scratch directory or global
cache is a deletion target. Candidates must be **inside a Git worktree** on the
configured mount (default `/Volumes/T7`). Ordinary clones and linked worktrees
qualify. No commit timestamp, mtime or ctime in the worktree or its Git metadata
may be newer than ten days. This includes ignored/untracked files, index, refs and
reflogs. Backdating mtime alone is insufficient. All reachable branches are checked,
so activity in a shared repository can conservatively keep an idle worktree.
Empty/no-history repositories stay.
Git metadata on another filesystem or containing symlinks also keeps the worktree.

Before each removal the job repeats mount identity, Git, age, inventory and
process checks. Missing mounts, internal volumes, wrong UUIDs, symlink mounts,
changed inodes, Git/stat failures, lock files and uncertain process views keep data.
It never creates the mount directory or substitutes another disk. Traversal and
deletion use directory descriptors and `O_NOFOLLOW`, never `rm -rf`. Filesystem
boundaries and special files cause skips. Symlinks inside an eligible cache may
be unlinked, but their targets are never traversed; symlink candidates stay.
Tracked files inside candidates keep them. Nested `.git` files/directories and
bare repositories keep the worktree. Case-insensitive `REPORT*` names and any name
containing `evidence` in a candidate or its ancestors keep it. Put evidence with
other names outside cache folders, or add a `REPORT-KEEP` marker to their cache.

Process checks use `ps` plus NUL-delimited `lsof` for open files, mappings and cwd
across **all users**. Every PID alive across both process snapshots must be visible
to lsof. Diagnostics, missing permissions/TCC visibility and timeouts cause skips.
Some macOS installations may skip every worktree until visibility is resolved;
do not bypass this check. Roots with control bytes, backslashes or non-ASCII bytes
stay because lsof can escape their names. Spaces work normally; arbitrary child
filenames are handled as filesystem bytes and JSON-escaped in logs.

An advisory lock prevents overlapping cleanup runs. It does not lock other agents
out of worktrees: userspace checks cannot atomically exclude a process that starts
writing after the final check. Each entry is restatted against its inode, type and
timestamps immediately before unlinking. Observed changes stop that candidate,
with partial removals logged individually. Schedule for an idle window. At most
one cache per worktree is removed per run; the cleanup's own directory ctime changes
defer remaining candidates rather than weakening the age gate.

Each removed path, planned removal, refused worktree/candidate and failure has a
UTC timestamp in JSON lines in `~/Library/Logs/worker-cache-cleanup.log`. Paths are
local operational data; do not publish logs if names are sensitive. Subprocess
stderr/content is never logged. Logs are append-only; monitor their size.

## Watchdog and Relay delivery

launchd starts the Homebrew **Python binary directly**, with no shell/mise shim.
Python forks an isolated process group for `/bin/zsh -l -c /usr/bin/true`, polls
with a monotonic deadline and kills only that probe group on timeout. It never
waits indefinitely for a hung/killed child. Nonzero exit and exec failure also
alert. The supervisor does not depend on a functioning shell; a machine-wide
kernel/IO stall can still prevent any local monitor from running. This job does
not establish tccd as the cause of the original incident.

Delivery uses the existing [Relaycast REST API](https://agentrelay.com/docs/relaycast-api):
`POST https://armadillo.agentrelay.com/v1/dm`, body `{ "to": "infragrok", "text": "..." }`,
bearer authentication with a **dedicated watchdog agent token**, and an
`Idempotency-Key` header. For a legacy Relaycast identity use
`https://cast.agentrelay.com/v1/dm`; use the endpoint belonging to its workspace.
The response must contain `ok: true` and a message ID. That proves Relay accepted
it, not that someone read it. Redirects are refused. The desktop session socket
is unsuitable: a LaunchAgent is not a registered interactive agent session.

The sender reads the token with `op read --no-newline op://...` **at delivery time**
using already-authorized 1Password desktop integration for the worker's user.
No token is placed in argv, logs, environment files, plists or saved profiles.
No credentials are written to disk. A locked/unavailable 1Password session defers
delivery; the job never starts sign-in. Arrange the dedicated identity and item
separately; installation creates neither and never rotates secrets. An op
reference is nonsecret, unlike the value it resolves to.

op, DNS and HTTPS run in a separate bounded sender process (25 seconds total).
Only incident IDs, notice text, pending delivery and a one-hour flap cooldown live
in private local state. The alert and stable key are persisted before sending and
retried on each five-minute tick until accepted, across restarts and recovery.
Repeated failed probes do not create more alerts. Recovery is also retried. New
incidents are limited to one per hour. Do not erase state to retry: that loses
deduplication. `worker-shell-watchdog.log` records health/delivery status without
command output, credentials or response bodies.

## Existing cleanup conflict and policy options

`aw-disk-cleanup` is documented as deployed on sf-mini and finn-mini. It runs four
times daily, removes whole clean worktrees after six idle hours (twelve under
`/private/tmp`), removes scratch after seven days, cleans global/external caches,
and invokes runner guest/cache cleanup. Those actions are broader and earlier
than this new job's ten-day, external-drive, cache-only limits. The two jobs have
independent locks, so their runs can overlap. The new job's safeguards do not
constrain the existing job or guarantee machine-wide report/evidence retention.

**This PR does not disable, narrow, replace or reconfigure the existing job.**
Khaliq can choose a separately approved policy before the new cleanup is enabled:

| Option | Consequence / follow-up |
| --- | --- |
| Keep the existing policy | Existing whole-worktree/scratch deletion remains active. Leave the new cleanup staged while deciding whether it adds useful coverage; the watchdog can be enabled independently. |
| Narrow the existing job | A separate change can exclude the new cleanup's worktrees or remove its whole-worktree/scratch phases, while retaining global caches and runner guest maintenance. Review overlap, evidence retention and schedules together. |
| Disable the existing job | The new weekly job does not replace global cache, scratch or runner guest maintenance. Decide explicitly whether to stop those functions or provide separately reviewed replacements. |

No option is selected or executed here. Any change to a deployed job requires
explicit authorization and an idle maintenance window. Updating this repository
alone does not update copies already installed on workers.

## Stage and review

These are **operator instructions**, not steps executed by tests or this PR.
Requirements: macOS worker profile, Homebrew `python@3.13`, Git, lsof, diskutil,
1Password CLI, and an existing watchdog agent token in 1Password. Keep code, Python
and state on the home disk so the watchdog works without the external volume.
The user must have a live launchd GUI domain; these jobs do not run before login.

1. Inspect the intended external volume with
   `/usr/sbin/diskutil info -plist /Volumes/T7` and record its `VolumeUUID`.
   Do not infer identity from a label. Settings below are nonsecret; credential
   values must never be stored in the machine profile or environment files.
2. Stage with actual nonsecret values in place of the placeholders:

   ```sh
   MACHINE_PROFILE=worker WORKER_EXTERNAL_VOLUME=/Volumes/T7 WORKER_VOLUME_UUID=EXPECTED-VOLUME-UUID WORKER_RELAY_TOKEN_REF='op://Worker Monitoring/Shell Watchdog/agent token' bash install/worker-jobs.sh
   ```

   This copies Python code and writes plists under
   `~/.local/state/configuration-files/worker-jobs/staged/`. It does not contact
   Relay, read a token, run cleanup or invoke launchctl. Missing settings leave
   jobs unstaged and print instructions. Existing machine-profile nonsecret
   settings are also supported. Intel uses `/usr/local/bin/python3.13`; Apple
   Silicon uses `/opt/homebrew/bin/python3.13`. `WORKER_RELAY_ENDPOINT` selects the
   legacy endpoint if needed.
3. Review both plists and run `plutil -lint` on them. Review a dry run using the
   exact Python path and UUID from the cleanup plist:

   ```sh
   /opt/homebrew/bin/python3.13 "$HOME/.local/lib/worker-jobs/worker_cleanup.py" --volume /Volumes/T7 --volume-uuid EXPECTED-VOLUME-UUID --state-dir "$HOME/.local/state/configuration-files/worker-jobs" --dry-run
   ```

4. Review the policy options above with Khaliq before enabling the additional
   cleanup. The new staging script makes no changes to the existing job. Its
   current state can be inspected read-only with
   `launchctl print gui/$(id -u)/com.khaliqgant.aw-disk-cleanup`.
5. Once a specific new job is approved for that machine, copy its reviewed plist to
   `~/Library/LaunchAgents`, then `launchctl bootstrap "gui/$(id -u)" <plist>` for
   that job. Neither has `RunAtLoad`; they start on their schedule. Disable with
   `launchctl bootout "gui/$(id -u)/<label>"` and archive its plist. Verify with
   `launchctl print`; the existing `install/check.sh` retains its original checks.
   Review a healthy watchdog tick
   locally and arrange a separately authorized delivery test. Do not hang
   production shells to test alerts.

## Tests

```sh
mkdir -p "$HOME/worker-job-test-tmp"
TMPDIR="$HOME/worker-job-test-tmp" PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s install/tests -p test_worker_jobs.py -v
bash install/tests/profiles.sh
```

Deletes and deliberately hung children are confined to owned temporary fixtures.
Mount/diskutil/process observations and Relay/op are simulated. Git uses real
temporary repositories and linked worktrees. Linux/macOS CI runs the same suite.
No test mounts a disk, contacts Relay, installs/enables a job or cleans real data.
Live macOS permissions, mount identity and delivery need operator verification
during a separately authorized rollout.
