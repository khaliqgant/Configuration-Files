# Rebuild a Mac

Use a normal account with administrator access. Install the Xcode command line tools and sign in to the Mac App Store with the account that owns your apps. The App Store step only restores previous acquisitions. Review the Brewfile and install scripts before running them.

```sh
xcode-select --install
# After installation
git clone https://github.com/khaliqgant/Configuration-Files.git ~/Configuration-Files
cd ~/Configuration-Files
bash install/run.sh --dry-run
bash install/run.sh
```

The full run installs applications, fonts, Terminal settings, macOS preferences, shell plugins, Vim and developer tools. It also clones the repositories in install/data/repos.txt and sets up launch agents. Configure GitHub access before the repositories step. Settings that rely on Dropbox need the desktop app signed in and synced. The installer can link ~/Dropbox to an existing ~/Ingliq Dropbox. It skips Mackup if there is no Dropbox/Mackup directory.

The dotfile installer backs up conflicting files in ~/.local/state/configuration-files/. Review those backups before discarding them, particularly local Git and mise settings. The global mise link uses mise.toml. The separate mise-global.toml is an alternative profile. Only PostgreSQL 15 is requested as a Homebrew service. MySQL is installed without starting it. Obsolete pidof and MailHog packages are excluded. Review the individual third-party packages marked trusted in the Brewfile before installing.

## Updating an existing Mac

Run these from the repository root. The app installer accepts a fresh or existing Homebrew installation.

```sh
bash install/apps.sh --plan        # managed, external or missing casks
bash install/apps.sh --casks-only  # desktop apps and CLI casks
bash install/apps.sh               # also formulae, App Store apps and uv tools
bash install/apps.sh --check       # check dependencies without upgrading
bash install/check.sh              # broader configuration audit
```

The Brewfile is the package inventory. Keep each app's exact bundle name after the cask as a comment. The installer recognizes existing bundles under /Applications and leaves those installations with their current updater. To switch an external app to Homebrew, back up its data and use the vendor's uninstall procedure before rerunning the installer. Homebrew packages are restored at available versions. The installer skips routine upgrades and never runs bundle cleanup.

Review changes with `brew bundle dump --file=- --no-vscode --no-go --no-cargo --no-npm`. A dump omits externally installed apps. Keep the app comments and review renamed casks before editing the Brewfile. Homebrew currently maps Cursor to grok-build-app and Windsurf to devin-desktop. WhatsApp comes from the App Store. Disabled casks such as BlueBubbles, Boost Note and Lepton need separate review. App data, licenses, device permissions, company-managed software and local development builds need separate backup or enrollment.

If an installer requests admin authorization, run the app command in Terminal on that Mac. Use `bash install/run.sh --from=fonts` to resume the full setup after installing apps. Other step names are in install/run.sh.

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

Run `bash install/tests/run-all.sh` for data validation, installer dry runs and screen sharing tests. The tests use simulated targets and do not need the vault.
