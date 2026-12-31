# Rebuild a Mac

Every Mac uses one of two machine profiles:

| Profile | Machine | Homebrew packages | Setup |
| --- | --- | --- | --- |
| `coordinator` (default) | the interactive desktop Mac | Brewfile.base + Brewfile.coordinator | full desktop: fonts, Terminal, macOS preferences, Mackup, app setup |
| `worker` | a headless agent Mac mini | Brewfile.base + Brewfile.worker | headless defaults, worker tokens, Agent Relay, Aside, disk cleanup; no UI-only steps |

Brewfile.base holds the shared CLI and developer tools. Brewfile.worker stays minimal (Aside and Tailscale; the Agent Relay installer adds Agent Relay Desktop and its CLI). Brewfile.coordinator holds meeting, chat, media, browser, editor and menu-bar apps. The plain Brewfile loads base + coordinator, so `brew bundle` from the repository root still installs the full coordinator set.

`run.sh`, `apps.sh` and `check.sh` take `--profile=worker|coordinator`. Without the flag they use `MACHINE_PROFILE` from the environment, then `MACHINE_PROFILE=` in `~/.config/machine-profile.env`, then `coordinator`. A worker run records `MACHINE_PROFILE=worker` in that file, so later runs on the mini pick the worker profile without the flag.

## New coordinator Mac

Use a normal account with administrator access. Install the Xcode command line tools and sign in to the Mac App Store with the account that owns your apps. The App Store step only restores previous acquisitions. Review the Brewfiles and install scripts before running them.

```sh
xcode-select --install
# After installation
git clone https://github.com/khaliqgant/Configuration-Files.git ~/Configuration-Files
cd ~/Configuration-Files
bash install/run.sh --dry-run
bash install/run.sh
```

The full run installs applications, fonts, Terminal settings, macOS preferences, shell plugins, Vim and developer tools. It also clones the repositories in install/data/repos.txt and sets up launch agents. Configure GitHub access before the repositories step. Settings that rely on Dropbox need the desktop app signed in and synced. The installer can link ~/Dropbox to an existing ~/Ingliq Dropbox. It skips Mackup if there is no Dropbox/Mackup directory.

The dotfile installer backs up conflicting files in ~/.local/state/configuration-files/. Review those backups before discarding them, particularly local Git and mise settings. The global mise link uses mise.toml. The separate mise-global.toml is an alternative profile. Only PostgreSQL 15 is requested as a Homebrew service. MySQL is installed without starting it. Obsolete pidof and MailHog packages are excluded. Review the individual third-party packages marked trusted in the Brewfiles before installing.

## New worker Mac mini

Before you start: sign in to the mini's admin account (locally or over Screen Sharing), connect it to the network, and have a 1Password service-account token that can read the **Worker Nodes** vault. Then, in Terminal on the mini:

```sh
xcode-select --install   # once; wait for it to finish
git clone https://github.com/khaliqgant/Configuration-Files.git ~/Configuration-Files && cd ~/Configuration-Files
read -rs OP_SERVICE_ACCOUNT_TOKEN && export OP_SERVICE_ACCOUNT_TOKEN   # paste the token; it is not shown or saved
bash install/run.sh --profile=worker
```

Preview it first with `bash install/run.sh --profile=worker --dry-run`. Without a service-account token, the tokens step runs `op signin` instead. The worker run does these steps in order. Resume from any of them with `--from=STEP`:

| Step | What it does |
| --- | --- |
| `apps` | Brewfile.base + Brewfile.worker |
| `worker-defaults` | `worker-macos-defaults.sh`: never sleep, restart after a power loss or freeze, wake on network, Remote Login, Screen Sharing, no screen saver, crash dialogs or automatic macOS upgrade restarts |
| `workspace` | `worker-workspace.sh`: checks `WORKER_EXTERNAL_VOLUME` is a mounted external drive, creates `WORKER_PROJECTS_DIR` (default `<drive>/Projects`), `<drive>/agent-tmp` and `<drive>/caches`, and writes the worker-node rules into `~/.claude/CLAUDE.md` and `~/.codex/AGENTS.md` |
| `worker-tokens` | `worker-tokens.sh`: GitHub CLI and git credentials, SSH key, Agent Relay workspace and API keys from 1Password (see below) |
| `shell` `vim` `mise` `repos` `npms` `pip` `gem` `cli-tools` | the same as the coordinator |
| `worker-jobs` | `worker-jobs.sh`: stages weekly cache-only cleanup and a shell watchdog; separate enablement and legacy migration required (see launchd/worker-jobs.md) |
| `agent-relay` | `agent-relay.sh`: Agent Relay Desktop from the checksum-verified release, the `agent-relay` CLI, the setting-up-agent-relay-desktop skill for Claude Code and Codex, and the device sign-in link |
| `aside` | `aside-setup.sh`: Aside CLI, `aside skills install`, the hosted Agent Relay MCP server (`https://agentrelay.com/cloud/api/v1/mcp/shared-sessions`, auth auto) and the sign-in checklist |

Fonts, Terminal settings, desktop macOS preferences, Mackup and app setup are skipped. Add `--runner` to also install the opt-in self-hosted runner tooling (step `runner`; see [Optional: self-hosted GitHub Actions runners](#optional-self-hosted-github-actions-runners)).

### Standing rule: external drive only, always clean up

**Agents on worker nodes work only on the external hard drive, and always clean up after themselves.**

- Set the drive in `~/.config/machine-profile.env` before bootstrap (or re-run `bash install/worker-workspace.sh` afterwards):

  ```sh
  WORKER_EXTERNAL_VOLUME=/Volumes/T7                 # the worker's external drive
  WORKER_PROJECTS_DIR=/Volumes/T7/Projects           # optional; this is the default
  ```

- **Where agents work:** repositories and worktrees go under `WORKER_PROJECTS_DIR`, and scratch goes under `<drive>/agent-tmp`. Worker shells (`zshes/worker.zsh`, loaded by `.zshrc`) point `TMPDIR` and the npm, uv, bun and pnpm caches at the drive, and add `wp` to jump to the workspace. Nothing goes under `~/Projects`, `~/Sites`, `/tmp` or `/private/tmp` on the internal disk. If the drive is not mounted, agents stop and report it instead of falling back to the internal disk.
- **Cleaning up:** when a task ends, agents push what they need, `git worktree remove` their worktrees, delete their scratch and temp files, and stop the processes they started.
- **How agents learn the rule:** the `workspace` step writes it as a managed block into `~/.claude/CLAUDE.md` and `~/.codex/AGENTS.md`, replaced on every run. The rest of each file is kept.
- **Backstop:** once enabled, weekly cache-only cleanup removes allowlisted rebuildable folders after ten days of inactivity on the pinned external drive. The watchdog reports shell stalls through Relay. See [installation and legacy migration](../launchd/worker-jobs.md); the old whole-worktree cleanup must be disabled on workers.
  - It removes clean worktrees idle for 6 hours (12 under `/private/tmp`) from `~/Projects` and every mounted external drive.
  - It deletes agent scratch idle for 7 days.
  - It never touches dirty or locked worktrees, and committed branches stay in their clones.
  - Keep handoff notes in a repository or a private doc, not in `agent-tmp`.
- **Checks:** `bash install/check.sh --profile=worker` checks the drive, the workspace and the agent rules. It warns about any repositories or worktrees accumulating on the internal drive and lists them.

### Relay-assisted finish

Bootstrap leaves only steps that need a person to sign in. Agents on Agent Relay handle the rest:

1. **Approve Agent Relay.** The `agent-relay` step prints an approval link for the workspace stored in 1Password. Open it on any phone or browser. To get a new link, run `bash install/agent-relay.sh` again.
2. **Let an agent finish Relay setup.** On the mini, run `tmux new -s relay`, start `claude` and ask: *"Use the setting-up-agent-relay-desktop skill to finish Agent Relay setup on this Mac, then message the coordinator with this session's address."* The agent sets sharing, auto-activation and direct delivery, registers itself and sends its `agent@machine` address.
3. **Confirm from the coordinator.** A coordinator agent checks that the new worker appears in the Relay agent list and can message it.
4. **Sign in to Aside.** Over Screen Sharing (`screen-share HOST`), work through `bash install/aside-setup.sh --checklist`: sign in to Aside with Google; link a Claude, ChatGPT or Grok account (or an Aside Pro plan); in Settings > Developers > Skill & MCP, click Connect on the `agent-relay` server and approve the sign-in. If Aside has not created its settings yet, run `bash install/aside-setup.sh` again after signing in.
5. **Verify.** `bash install/check.sh` checks power settings, Remote Login, Agent Relay, Aside, GitHub auth and the disk-cleanup LaunchAgent.

LaunchAgents start only after the worker account logs in. After a power cut, log in once over Screen Sharing, or turn on automatic login (this needs FileVault off).

### Worker tokens in 1Password

Nothing secret is committed. `worker-tokens.sh` reads the item **Worker Node Bootstrap** in the vault **Worker Nodes**, using a read-only service account that has no access to the runner vault (**Fleet Runners**; see the runner section). Every field is optional:

| Field | Installed as |
| --- | --- |
| `github-token` | `gh auth login --with-token` (token passed on standard input) and `gh auth setup-git` |
| `ssh-private-key` | `~/.ssh/worker_ed25519` (mode 600) with a `Host github.com` entry. GitHub host keys are pinned from `gh api meta`. |
| `relay-workspace` | `~/.config/worker-tokens/relay-workspace`, the Agent Relay workspace UUID for the device sign-in |

The optional document **Worker Node env** holds `export NAME=value` lines for API keys. It is written to `~/.config/worker-tokens/env.zsh` (mode 600) and sourced from `~/.secrets.zsh`. A document with any other kind of line is rejected. Override the names with `WORKER_TOKENS_VAULT`, `WORKER_TOKENS_ITEM` and `WORKER_TOKENS_ENV_DOCUMENT`, either in the environment or in `~/.config/machine-profile.env`.

### Existing worker Macs: prune coordinator apps

```sh
bash install/worker-prune.sh          # dry run: list coordinator-only apps, Login Items and LaunchAgents
bash install/worker-prune.sh --apply  # remove them (only on a worker profile)
```

Candidates are the apps listed in Brewfile.coordinator. They are matched by the app-bundle comment after each cask, or by App Store name. Their Login Items and the `~/Library/LaunchAgents` entries under the same vendor bundle-id prefix are also candidates. Removal can be undone: Homebrew casks are uninstalled (reinstall with `apps.sh`), other apps go to the Trash, and LaunchAgent plists are unloaded and moved to `~/.local/state/configuration-files/worker-prune/`.

Keep a host's own workloads with a per-host keep list. Each entry is a case-insensitive substring of an app name, cask, bundle id, Login Item or LaunchAgent label:

```sh
# ~/.config/machine-profile.env
MACHINE_PROFILE=worker
WORKER_KEEP="Xcode, OpenClaw, Miya, codexgate"
```

Alternatively, put one pattern per line in `~/.config/worker-keep.txt` (the host allowlist). Built-in defaults always keep Xcode, Agent Relay, Aside, Tailscale, 1Password, Docker, OpenClaw, Miya, codexgate, Codex, Homebrew services and this repository's own LaunchAgents.

### Optional: self-hosted GitHub Actions runners

A worker can also act as a self-hosted runner. This is off by default. Turn it on with `--runner`:

```sh
# ~/.config/machine-profile.env
WORKER_EXTERNAL_VOLUME=/Volumes/T7     # required: every image, clone, work dir and cache goes here
bash install/run.sh --profile=worker --runner
```

Every job runs in a fresh, disposable [Tart](https://tart.run) guest, never directly on the Mac. `bin/fleet-runner-job` handles one job per run:

1. Clones the slot's guest image.
2. Boots the guest with egress isolation, using Softnet to block the host, private ranges and the tailnet.
3. Asks GitHub for a single-use just-in-time runner configuration for one repository.
4. Runs that one job in the guest.
5. Stops and deletes the guest on every exit path.

The LaunchAgent `com.khaliqgant.fleet-runner.<slot>` restarts it after each job, so the next job gets a new guest.

**Host deny list.** Runners skip hosts in `WORKER_RUNNER_DENY_HOSTS` (default `finn-mini`, while iOS work runs there). Override this with `--force-runner` or `WORKER_RUNNER_FORCE=1` in `~/.config/machine-profile.env`.

**Storage.** Tart images and clones (`TART_HOME`), staging, tmp and caches live under `$WORKER_EXTERNAL_VOLUME/fleet-runner`. The installer and every job refuse a path on the internal disk and do nothing while the drive is unmounted. The worker cache-only schedule does not run `fleet-runner-job --cleanup`; runner storage maintenance is separate. Do not re-enable legacy `aw-disk-cleanup` for this purpose.

**Credentials.** The GitHub credential is a fine-grained token limited to one repository with Administration read/write, so it can create runners. Because it can administer a repository, it is kept apart from everything ordinary workers can read:

- **Vault:** it lives in a dedicated runner vault, **Fleet Runners** (`FLEET_RUNNER_VAULT`), never in the shared **Worker Nodes** vault. The default reference is `op://Fleet Runners/Fleet Runner GitHub/credential`. `--op-ref` sets a different item per repository. `add-slot`, and every job, refuse a reference into Worker Nodes, and `worker-tokens.sh` refuses to read the runner vault.
- **Who can read it:** only a runner-only 1Password service account. Its token is stored in the login Keychain (`set-op-token`, item `fleet-runner-op`), only on Macs that run runner slots. `verify-op-token`, also run by `set-op-token`, checks that this token can read Fleet Runners but not Worker Nodes, and warns about any other vault it can read. The shared, read-only Worker Nodes service account used by `worker-tokens.sh` must have no access to Fleet Runners. Then an ordinary worker never holds a repo-admin token.
- **At job time:** each job reads the credential with `op`, using only the Keychain token (or an explicit `FLEET_RUNNER_OP_TOKEN`). It ignores `OP_SERVICE_ACCOUNT_TOKEN` and other 1Password sessions in the environment. The credential stays in memory and is passed to curl on stdin. The just-in-time config reaches the guest only on stdin. Neither is ever written to disk, logged or put on a command line.

```sh
bash install/worker-runner.sh set-op-token                       # once: runner-only (Fleet Runners) token; Keychain prompts without echo
bash install/worker-runner.sh verify-op-token                    # re-check: reads Fleet Runners, not Worker Nodes
bash install/worker-runner.sh add-slot sf-mini-relay --repo AgentWorkforce/relay-app            # macOS guest
bash install/worker-runner.sh add-slot dogpatch-mini-cloud --repo AgentWorkforce/cloud --os linux # Linux guest
bash install/worker-runner.sh prepare sf-mini-relay              # pull the guest image to the external drive
bash install/worker-runner.sh enable sf-mini-relay               # owner step: starts registering runners
bash install/worker-runner.sh status                             # also part of check.sh --profile=worker
bash install/worker-runner.sh disable sf-mini-relay              # stop; keeps the slot config
bash install/worker-runner.sh uninstall sf-mini-relay            # stop and remove the slot
```

Runners register per repository with the labels `self-hosted,macOS,ARM64,<slot>`, or `self-hosted,Linux,ARM64,<slot>` for a Linux guest. Name slots `<host>-<repo>`. Before enabling a slot, install Softnet as a root-owned setuid helper (the installer prints the two `sudo install` commands). A guest will not boot without it unless the slot config sets `ALLOW_SHARED_NETWORK=1`. Retire any infra fleet LaunchDaemon (`com.agentworkforce.fleet-runner.*`) on the same Mac before enabling a slot; `enable` refuses while one exists unless `--force-runner` is passed.

**Security boundaries:**

- **Secret-free CI only.** Route only test jobs that need no secrets to these runners. Releases, deploys, signing, notarization, TestFlight uploads, and any job using production secrets stay on GitHub-hosted runners.
- **Never untrusted forks.** Every job that can select a local runner must fall back to a hosted runner for fork pull requests. For example: `runs-on: ${{ (github.event_name == 'pull_request' && github.event.pull_request.head.repo.fork) && 'macos-15' || vars.CI_MACOS_RUNNER || 'macos-15' }}`. Keep `persist-credentials: false` on checkout.
- **No production credentials on the Mac.** The only runner credential is the per-repository runner-registration token in the Fleet Runners vault, reachable only through the runner-only service account. Guests get nothing else, and they cannot reach the host, the LAN or the tailnet.
- **Owner steps.** `enable` (registering a live runner) and every change to a repository's `CI_*_RUNNER` variables are explicit owner steps. Nothing in this repository changes those variables.

## Updating an existing Mac

Run these from the repository root. The app installer accepts a fresh or existing Homebrew installation. Add `--profile=worker` on a worker, or rely on its `~/.config/machine-profile.env`.

```sh
bash install/apps.sh --plan        # managed, external or missing casks
bash install/apps.sh --casks-only  # desktop apps and CLI casks
bash install/apps.sh               # also formulae, App Store apps and uv tools
bash install/apps.sh --check       # check dependencies without upgrading
bash install/check.sh              # broader configuration audit
```

The Brewfiles are the package inventory. Shared CLI tools go in Brewfile.base, headless worker apps in Brewfile.worker and interactive apps in Brewfile.coordinator. List each entry in only one file; the tests enforce this and keep UI apps out of the worker profile. Keep each app's exact bundle name after the cask as a comment. The installer recognizes existing bundles under /Applications and leaves those installations with their current updater. To switch an external app to Homebrew, back up its data and use the vendor's uninstall procedure before rerunning the installer. Homebrew packages are restored at available versions. The installer skips routine upgrades and never runs bundle cleanup.

Review changes with `brew bundle dump --file=- --no-vscode --no-go --no-cargo --no-npm`. A dump omits externally installed apps. Keep the app comments and review renamed casks before editing the Brewfiles. Homebrew currently maps Cursor to grok-build-app and Windsurf to devin-desktop. WhatsApp comes from the App Store. Disabled casks such as BlueBubbles, Boost Note and Lepton need separate review. App data, licenses, device permissions, company-managed software and local development builds need separate backup or enrollment.

If an installer requests admin authorization, run the app command in Terminal on that Mac. Use `bash install/run.sh --from=fonts` to resume the full setup after installing apps (`--profile=worker --from=worker-defaults` on a worker). Other step names are in install/run.sh.

## Screen sharing

Sign in to Tailscale and enable the 1Password desktop app's CLI integration. If several accounts are available, set OP_ACCOUNT to the account ID shown by `op account list` that contains your Private vault.

```sh
bash install/screen-share.sh --restore
screen-share --list
screen-share HOST --check
screen-share HOST
```

Replace HOST with an alias. Plain `bash install/screen-share.sh` installs only the command. The restore reads the private “Screen Sharing - SSH inventory” document and the password items it references, then writes user-only files under ~/.config/screen-share. It creates an SSH config if one is missing. With an existing SSH config, check for conflicting aliases before adding the suggested Include line. SSH host keys and client identities must be verified and provisioned for each new machine separately.

Mac targets open directly in Screen Sharing. For a tunneled target, --check verifies its VNC greeting, --password displays its password in a terminal and --disconnect closes the tunnel. These targets require SSH access and a running loopback VNC service. The local password files are plaintext with owner-only permissions. Never commit them. The SSH inventory uses ordinary Host, HostName and User lines and optional comments of the form `# tunnel LOCAL_PORT PASSWORD_FILENAME VAULT_ITEM_TITLE`. Use unique ports and filenames.

## Tests

Run `bash install/tests/run-all.sh` for data validation, installer dry runs, both machine profiles, and the screen sharing, worker token, worker prune and Aside setup tests. The tests use simulated targets and stub commands, and do not need the vault. They ignore this Mac's own `~/.config/machine-profile.env`.
