# launchd — scheduled local jobs

Workers now use [weekly cache-only cleanup and the shell watchdog](worker-jobs.md).
Read that guide for staging, safety boundaries, Relay delivery and migration.

## aw-disk-cleanup

**Legacy coordinator-only policy. Do not install on workers.** The guide above
supersedes historical worker deployment notes below.

**Safe** disk reclamation for the AgentWorkforce Macs. Runs 4x/day at **09:00, 13:00, 17:00,
21:00** via a per-user LaunchAgent (bumped from once-daily on 2026-08-18 — worktree backlog
was outpacing a single daily run).

**What it does (safe-only — never destroys uncommitted work):**
1. `npm cache clean --force`
2. `rm -rf ~/.npm/_npx` — the npx package cache, which `npm cache clean` does **not** touch
   and is usually the larger of the two (seen at 4.2G vs 125M for `_cacache`). Rebuildable.
3. `rm -rf ~/.cache/codex-runtimes`
4. NON-FORCE `git worktree remove` across every clone on the internal drive (`~/Projects`) **and**
   every mounted, writable external drive (`/Volumes/*`, e.g. `/Volumes/T7`, `/Volumes/Paris Drive`,
   plus `WORKER_EXTERNAL_VOLUME` / `WORKER_PROJECTS_DIR`). Runner volumes (`fleet-*`), Time Machine
   disks and `/Volumes/Macintosh HD` (a link to `/`) are skipped. A worktree must be idle for
   `WORKTREE_MIN_AGE_H` hours (default 6): its directory, index, HEAD and reflog untouched, and no
   `index.lock`. (Until 2026-12 this step only covered `~/Projects/AgentWorkforce`.)
   Owners are found by searching for `.git` **directories** to depth 3 — they are *not*
   always top-level. A top-level dir can be a plain container holding the real clone
   below it (`relay/checkout`, `customer-agents/<repo>`); the old top-level-only check
   silently skipped those, leaving 36G of worktrees under one container uncleaned.
   `git worktree remove` (no `--force`) refuses any worktree with tracked-modified or
   non-ignored-untracked files, so real work is preserved; removed worktrees keep their
   committed branch in the parent clone.

   `/private/tmp` worktrees **are** included, but only once idle for `TMP_MIN_AGE_H`
   hours (default 12; override via env). They were skipped wholesale until 2026-09-03
   as "ephemeral / possibly-active" — but that is where agent task dirs and Claude Code
   scratchpad worktrees now land, and it had become the dominant source of growth: a
   manual pass reclaimed 45G, of which 19 of 23 removed worktrees sat under
   `/private/tmp` that this script walked straight past. Three guards keep it safe:
   the idle-age gate leaves in-flight sessions alone, non-force remove refuses dirty
   worktrees, and a live Claude agent worktree is *locked*, which non-force also refuses.

**Every fallible step runs under a wall-clock watchdog** (`run_limited`; macOS has no
`timeout(1)` and the minis have no coreutils). This is not belt-and-braces: launchd will
not start a job that is already running, so a single wedged step silently cancels every
later scheduled run. finn-mini sat with `npm cache clean` hung for ~2 days that way and
skipped ~8 cleanups, leaving no error in the log — only a start line with no matching
done line. **To spot it: `grep -c 'start' log` vs `grep -c 'done' log` should match.**
The worktree phase also has a 40-minute overall deadline and logs when it stops early.

5. On worker Macs: removes the worker drive's npx cache and agent scratch idle for
   `AGENT_TMP_MAX_AGE_D` days (default 7) under `$WORKER_EXTERNAL_VOLUME/agent-tmp` (and its `tmp/`,
   the worker shells' `TMPDIR`).
6. On worker Macs set up with `--runner`: `fleet-runner-job --cleanup` deletes leftover Tart job
   guests and staging when no job is running, and prunes Tart caches older than 14 days. It only
   acts on `$WORKER_EXTERNAL_VOLUME/fleet-runner`, never on the internal disk.

It deliberately does **not** delete `~/.agentworkforce/burn`, force-remove worktrees, or
dedup session clones — those need a human.

### Install / update (idempotent)
```bash
bash launchd/install-aw-disk-cleanup.sh
```

### Manage
```bash
launchctl kickstart -k gui/$(id -u)/com.khaliqgant.aw-disk-cleanup   # run now
cat ~/Library/Logs/aw-disk-cleanup.log                               # see runs
launchctl list | grep aw-disk-cleanup                                # status ('-' idle, PID running)
launchctl bootout gui/$(id -u)/com.khaliqgant.aw-disk-cleanup        # disable
```

Deployed on: this Mac, sf-mini, finn-mini.

Worker bootstrap now stages the replacement jobs (step `worker-jobs`) instead.
