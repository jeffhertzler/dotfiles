# Herdr integration and plugin management

Chezmoi manages the desired agent integrations and shared plugin inventory,
shared keybindings, and user-owned plugin configuration. Herdr continues to own
its generated integration files, `plugins.json` registry, managed GitHub
checkouts, caches, logs, and state.

The source-only files are:

- `.chezmoidata/herdr.yaml` — the desired integrations, five desired plugins,
  maintained-fork metadata, and Windows compatibility metadata
- `dot_local/bin/executable_herdr-plugin-reconcile.mjs` — clone, validate,
  fast-forward, fetch upstream, and link a user-maintained plugin checkout
- `.chezmoiscripts/run_onchange_after_30-herdr.sh.tmpl` — install public plugins
  and reconcile maintained plugins on Arch, macOS, and WSL
- `.chezmoiscripts/run_onchange_after_30-herdr.ps1.tmpl` — install integrations
  and reconcile the profile-specific private plugin branches on Windows

The rendered scripts include the current date. Consequently, the first
`chezmoi apply` each day refreshes integrations and plugins automatically, and
the scripts also run immediately whenever their inventory or implementation
changes. Once they run, `chezmoi status` returns to clean instead of permanently
showing an always-run script.

## Agent integrations

Chezmoi installs Herdr integrations for Pi, Claude, Codex, OpenCode, and Cursor.
Windows and WSL skip an integration when the corresponding executable is
missing from PATH. On those profiles, `dotfiles-doctor` reports a missing hook
as optional only while the executable is absent. It still flags outdated hooks.
Installation is idempotent and updates older hooks and extensions in place.

Herdr owns the generated integration files because their formats and versions
follow the installed Herdr release. Removing an integration remains an explicit
`herdr integration uninstall <name>` operation followed by removing it from the
inventory.

## Plugin update and removal policy

On WSL, macOS, and Arch, reconciliation reruns `herdr plugin install` for each
public plugin. That resolves the current upstream default ref and replaces an
older managed checkout. A failed update preserves an already installed copy,
but failure to install a missing required plugin stops the apply.

A user-maintained plugin uses the same local-clone reconciler on every profile.
The reconciler requires a clean checkout on the declared branch, validates the
private `origin` and public `upstream`, fast-forwards only from the matching
`origin` branch, fetches public upstream for comparison, and links the checkout
into Herdr. It never merges upstream or pushes either remote.

Worktrunk and Command Palette use maintained private repositories, with public
upstream remotes retained for comparison. Command Palette keeps a separate
`agent/windows-support` branch. Worktrunk uses **one maintained `main` on every
profile**, following upstream's platform-filtered manifest: Bash on Unix and
native Windows PowerShell on Windows. Test that same commit on both platforms
before pushing Worktrunk `main`.

Worktrunk's Windows actions and pane IDs end in `-windows`. The maintained native
picker, current-branch creation, PR hooks, and pinned removal behavior exist in
both implementations. The Windows plugin no longer invokes Node, Git Bash, or
jq; Git Bash remains the default interactive shell. Native executable discovery
avoids Windows Terminal's `wt` alias, prefers real Worktrunk installations over
Mise shims, and resolves fzf's WinGet link target. These preserve compatibility
with the restricted SSH environment without weakening Windows protections.

The reconciler accepts an explicit `--previous-ref` for the old Worktrunk Windows
branch. It changes branches only when both the old checkout and any existing
local target branch are ancestors of the fetched target, and the checkout is
clean. It updates tracking for single-branch clones and never discards local
commits. Other unexpected branches still fail. The inventory supplies this
one-time migration; future reconciliations simply fast-forward `main`.

The Worktrunk fork reports a checkout's PR as the `$pr` workspace token. Herdr's
second space row keeps `$session`, branch, and Git status, then adds that token.
Opening a native worktree workspace starts a nonblocking refresh. Startup
restores PR metadata for resumed workspaces, and workspace focus refreshes each
checkout with a five-minute cooldown. Run
`herdr plugin action invoke refresh-pr --plugin worktrunk` to bypass the cooldown
and refresh the focused workspace after a PR changes state (use `refresh-pr-windows`
on Windows). A branch with no PR clears an old value;
missing GitHub CLI authentication and network failures do not stop checkout
opening.

There is no separate open-PR action. Worktrunk's native picker opens the selected
PR with `Alt+O`.

Reconciliation is additive. Every declared plugin must be present and enabled,
but an undeclared plugin is only reported by `dotfiles-doctor`; it is not
silently uninstalled. This allows temporary plugin evaluation without an apply
deleting it. Removing an unwanted plugin remains an explicit
`herdr plugin uninstall` operation.

## Command palette

`prefix+space` opens the maintained `fabiogaliano/herdr-command-palette`. It
searches executable Herdr operations, live agents, workspaces, tabs, configured
custom commands, and installed plugin actions such as `worktrunk.refresh-pr`.
Client-only terminal modes remain shortcut references. The fzf interface uses
Herdr's popup frame rather than drawing a second nested border.

The private repository fixes plugin-action discovery for Herdr 0.8 on `main`.
Its `agent/windows-support` branch launches the same Python palette through
PowerShell and requires Herdr 0.9.0 or later. Herdr now normalizes the Windows
plugin root, so the manifest no longer strips the extended-path prefix. It still
builds an absolute script path from `HERDR_PLUGIN_ROOT`: a relative `-File`
argument fails when a caller supplies a checkout cwd outside the plugin.
The launcher resolves real mise executables instead of shims and runs WinGet's
restricted fzf package through Git Bash. Chezmoi links both profiles from
`~/dev/herdr-command-palette`; it
does not install the public package directly.

## Windows desktop notifications from WSL

The WSL Herdr client uses `[ui.toast] delivery = "system"` for background
agent completions and input requests, including remote Arch sessions. Herdr
0.9.3 calls `notify-send --app-name Herdr -- TITLE [BODY]`. The WSL-only
`~/.local/bin/notify-send` routes those calls according to the viewing terminal.
Other invocations go to `/usr/bin/notify-send` if installed.

- **Rex:** The bridge sends OSC 777 to the client's controlling terminal.
  Rex creates a native Windows notification linking to the originating Rex
  window and block. Enable Terminal Notifications in Rex's notification settings.
  Herdr's Linux client passes text, not a pane ID, so clicking returns to the
  Herdr session but does not switch to a specific agent inside it.
- **Other WSL terminals:** Windows PowerShell and WinRT show a non-interactive
  toast. The first one registers **Herdr (WSL)** under the current Windows
  user's `HKCU\Software\Classes\AppUserModelId\Herdr.WSL`.

After applying, reload each attached client with `Ctrl+A`, `Shift+R`. Test
with `herdr notification show 'Herdr test' --body 'Windows delivery'` inside
the attached session and check Windows Notification Center (`Win+N`); the
CLI's `shown` response alone does not confirm desktop delivery.

## Scratch terminals (Arch)

`Ctrl+A`, then `t` shows or hides an 80% popup for the current tab, even
while a command is running. Its shell starts in the active pane's directory
on first use. Changing panes in that tab returns to the same shell. `exit`
or `Ctrl+D` at an empty prompt ends it; `Ctrl+A` twice sends a literal Ctrl+A.
The launcher's Terminal shortcut (`Ctrl+A`, `p`, `t`) shows or hides the same
shell, using the launcher's 90% popup when opened there. On systems without
`herdr-scratch`, that menu entry opens a disposable shell. Processes is
`Ctrl+A`, `p`, `p`.

`~/.local/bin/herdr-scratch` starts a separate named Herdr server on demand
and uses `terminal session control` for the popup. Inspect its workspaces with
`herdr --session dotfiles-scratch workspace list`. This session is reserved for
these shells. A watcher per originating server listens for close events and
checks ownership using tab, pane and terminal IDs under
`~/.local/state/herdr-scratch/`. **Closing the parent tab or workspace ends
its scratch shell and can interrupt running jobs.** Hiding preserves processes;
restarting the backing server does not. The popup displays Herdr's ANSI frames,
not inline graphics.

Run `python3 tests/herdr-scratch_test.py` on Arch for isolated Herdr/Zsh
popup tests. The tests use a temporary home and private session sockets.

## Worktrunk picker

The action names below are Unix IDs. Windows keybindings use the corresponding
`-windows` IDs while retaining the same keys. Workspace mode works with Git Bash
as the interactive shell. Windows compatibility tab mode checks the newly opened
pane's shell and rejects non-PowerShell shells rather than injecting incompatible
commands; it closes only that newly created tab. Prefer workspace mode.

`prefix+shift+g` invokes `worktrunk.open`, which runs Worktrunk's native switch
picker with linked worktrees, local branches, and open pull or merge requests.
Remote branches without open PRs are omitted so same-repository PRs remain
visible as PR rows instead of being folded into `origin/*` rows. Worktrunk owns its previews and `Enter`, `Alt-C`, `Alt-X`, and
`Escape` behavior. The maintained plugin passes a successful switch result to
Herdr's worktree workspace command and closes Herdr workspaces whose checkouts
`Alt-X` removed.

The managed plugin config uses an `85%` by `75%` popup. Change
`picker_placement` to `"overlay"` in
`dot_config/herdr/plugins/config/worktrunk/config.toml` for a full-terminal
picker; overlay placement ignores the popup dimensions. The separate
`worktrunk.new-current` action uses a compact popup for creating a checkout from
the current branch.

`prefix+ctrl+x` invokes `worktrunk.remove-current`. It pins the focused linked
checkout before showing its confirmation and keeps Worktrunk's safety checks and
hooks. Unix closes the matching Herdr workspace after successful removal.
Windows opens the confirmation from the primary workspace, then closes the
pinned linked workspace first to release the checkout's directory handle. This
keeps the confirmation process alive while Worktrunk removes the checkout.
If Worktrunk refuses, the linked workspace reopens with its original label.
Canceling confirmation leaves focus on the primary workspace.
Removing another checkout remains available
through `Alt+X` in the native picker.

## Private plugin clones

Private clones live under `~/dev`. They are not submitted to the Herdr registry
and are not intended as supported public packages.

| Plugin | Private repository | Ref | Profiles | Local path |
| --- | --- | --- | --- | --- |
| Command Palette | `jeffhertzler/herdr-command-palette` | `main` | Linux, macOS, WSL | `~/dev/herdr-command-palette` |
| Command Palette | `jeffhertzler/herdr-command-palette` | `agent/windows-support` | Windows | `~/dev/herdr-command-palette` |
| Layout Tools | `jeffhertzler/herdr-layout-tools-windows` | `agent/windows-support` | Windows | `~/dev/herdr-layout-tools-windows` |
| Herdr Splits | `jeffhertzler/herdr-splits-windows` | `agent/windows-support` | Windows | `~/dev/herdr-splits-windows` |
| Worktrunk | `jeffhertzler/herdr-worktrunk` | `main` | All | `~/dev/herdr-worktrunk` |
| Window Title Sync | `jeffhertzler/herdr-window-title-sync-windows` | `agent/windows-support` | Windows | `~/dev/herdr-window-title-sync-windows` |

Window Title Sync uses Bun on every profile. The Windows compatibility branch
stays aligned with upstream's runtime and only adds portable temporary/home
directory handling plus session-file discovery through Bun's filesystem API
instead of Unix `find`.
