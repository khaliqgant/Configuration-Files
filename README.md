# Mac configuration

Follow the [Mac setup guide](install/README.md) to rebuild a machine, synchronize applications, restore screen sharing or audit an existing installation.

Every Mac is either the interactive **coordinator** (the default) or a headless **worker** agent Mac mini:

```sh
cd ~/Configuration-Files
bash install/apps.sh --plan
bash install/run.sh --dry-run                    # coordinator
bash install/run.sh --profile=worker --dry-run   # worker
```

### New worker Mac mini

```sh
xcode-select --install   # once
git clone https://github.com/khaliqgant/Configuration-Files.git ~/Configuration-Files && cd ~/Configuration-Files
read -rs OP_SERVICE_ACCOUNT_TOKEN && export OP_SERVICE_ACCOUNT_TOKEN   # Worker Nodes service-account token
bash install/run.sh --profile=worker
```

This installs only the shared CLI tools plus the worker apps, and applies headless power and sharing defaults. It restores worker tokens from 1Password and installs Agent Relay, Aside and the disk-cleanup LaunchAgent. Then approve the Agent Relay sign-in link and let an agent on the mini finish Relay setup. Finish by signing in to Aside. See [New worker Mac mini](install/README.md#new-worker-mac-mini). On existing minis, `bash install/worker-prune.sh` lists the coordinator-only apps that could be removed. Agents on workers work only on the external drive (`WORKER_EXTERNAL_VOLUME`) and always clean up. The scheduled cleanup removes idle clean worktrees from the internal and external drives (see [the standing rule](install/README.md#standing-rule-external-drive-only-always-clean-up)). Add `--runner` to make the mini an opt-in self-hosted GitHub Actions runner. Each job runs in a disposable Tart guest on an external drive (see [the runner section](install/README.md#optional-self-hosted-github-actions-runners)).

Worker bootstrap also stages an additional weekly cache-only cleanup and a shell watchdog for separate review and enablement. The existing disk cleanup stays unchanged; see [the policy conflict and migration options](launchd/worker-jobs.md).

[Brewfile.base](Brewfile.base) (shared CLI tools), [Brewfile.worker](Brewfile.worker) and [Brewfile.coordinator](Brewfile.coordinator) track Homebrew, App Store and uv packages. The plain [Brewfile](Brewfile) loads base + coordinator. Private host lists, passwords and credentials stay outside this repository.

## Vim

* I am also using spf13-vim-3 (http://vim.spf13.com/#install) for my vimrc settings which holds the majority of my settings. Any overrides or extra settings are located in the vimrc.local which overrides spf13 settings.
* In addition I am using JSHint (https://github.com/Shutnik/jshint2.vim) as an additional bundle
* Also using numbers.vim (https://github.com/myusuf3/numbers.vim) to toggle numbers, specifically to show line numbers within nerdtree for faster navigation
* Using [Vim Instant Markdown](https://github.com/suan/vim-instant-markdown) to open up an instant preview
    run ```InstantMarkdownPreview```
* Making use of [YouCompleteMe](https://github.com/Valloric/YouCompleteMe). Steps:
    1. Add to Vundle (.vimrc-bundles.local)
    2. cd into the YouCompleteMe directory and run
        ```
        ./install.sh --clang-completer
        ```
    3. In my instance, I had brew unlink cmake and reinstall via brew
    4. Also to quiet the python quitting error, had to brew unlink python as wel

Linting
---------
* Using [ALE](https://github.com/w0rp/ale) to run linting checks since it lints
asynchrnously to prevent lag. Syntastic is installed but disabled:
```
# https://stackoverflow.com/questions/20030603/vim-syntastic-how-to-disable-the-checker
let g:syntastic_mode_map = { 'mode': 'passive', 'active_filetypes': [],'passive_filetypes': [] }
nnoremap <C-w>E :SyntasticCheck<CR> :SyntasticToggleMode<CR>
```
* ALE lags on text entering so it doesn't lint on text change:
```
let g:ale_lint_on_text_changed = 'never'
```
