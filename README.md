# Dotfiles

`sh -c "$(curl -fsLS get.chezmoi.io)" -- init --apply jeffhertzler`

## Machine profiles

Chezmoi detects one of four supported profiles:

- `arch`: Arch Linux hosts
- `wsl`: Linux running under Windows Subsystem for Linux
- `macos`: macOS
- `windows`: native Windows

All four supported profiles receive a shared application base plus narrowly
scoped shell, launcher, and workstation differences. Generic Linux and unknown
platforms remain denied by default.

## Shell layout

- `.config/shell/common.sh` contains dependency-free editor settings and aliases
  shared by Bash and Zsh.
- WSL, macOS, and Arch render the same Zsh baseline plus their respective
  `.wsl.zsh`, `.mac.zsh`, or `.arch.zsh` profile overlay.
- Native Windows manages `.bash_profile` and `.bashrc` for Git Bash.

For Rex on Windows, keep WSL as the default and add Git Bash as a local
shell with `"C:\Program Files\Git\bin\bash.exe" --login -i`. In either shell,
`h` starts Herdr locally. The existing `hatw` and `hatv` helpers connect through
Herdr to the work and vimme sessions on `archt`. Inside a Rex pane, WSL
exposes `rex.exe` as `rex` when no native CLI is available.

The native Windows profile manages `%APPDATA%\rex\init.lua`. In Rex,
`Ctrl+V` goes to the terminal instead of Rex's local file uploader. In a
WSL `herdr --remote` session, use it for clipboard images: Herdr transfers
screenshots to the remote host and pastes the remote path. Use `Ctrl+Shift+V`
or `Shift+Insert` for normal Rex paste, including text. This changes the
shortcut in all Rex terminals, not right-click paste or drag and drop.
Run `rex config reload` after applying the Windows config.

Machine-local SSH configuration and credentials are intentionally not managed.

## Steam Controller on Windows

The optional [timeout helper](dot_local/bin/steam-controller-timeout.py)
checks the first wireless slot of a selected Steam Controller Puck when Steam
connects a controller or switches into or out of Lizard Mode. It repairs a
15-minute reset using the active account's saved idle timeout. For Never it
needs to observe Steam's device value first. It skips missing or ambiguous
preferences and other device durations.

Chezmoi deploys the script on Windows. Startup is opt-in per PC. With the
puck plugged in, run the following once in PowerShell with uv installed.

```powershell
$root = Join-Path $env:LOCALAPPDATA SteamControllerTimeout
uv venv --managed-python --python 3.12 "$root\venv"
uv pip install --python "$root\venv\Scripts\python.exe" hidapi==0.16.0
$serial = & "$root\venv\Scripts\python.exe" -c "import hid; [p] = [d for d in hid.enumerate(0x28de, 0x1304) if d['interface_number'] == 2 and d['usage_page'] == 65280 and d['usage'] == 1]; print(p['serial_number'])"
if ($LASTEXITCODE -or $serial -notmatch '^[0-9A-Za-z]+$') { throw 'Connect a single Steam Controller Puck' }
$steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam').SteamPath
$path = Join-Path ([Environment]::GetFolderPath('Startup')) 'Steam Controller Timeout.lnk'
$link = (New-Object -ComObject WScript.Shell).CreateShortcut($path)
$link.TargetPath = "$root\venv\Scripts\pythonw.exe"
$link.WorkingDirectory = $root
$link.Arguments = '-B "' + $HOME + '\.local\bin\steam-controller-timeout.py" --steam "' + $steam + '" --puck ' + $serial
$link.Save()
Start-Process -FilePath $path -WindowStyle Hidden
```

Check `%LOCALAPPDATA%\SteamControllerTimeout\watch.log` for the saved
preference, timer readback and worker PID. To disable the helper, remove
`Steam Controller Timeout.lnk` from `shell:startup` and sign out. To pick up
script changes, sign out and back in.

## SSH and tunnels

Keep host aliases, pins, and device keys local. Provision SSH keys separately;
`CHEZMOI_INCLUDE_SECRETS=1` does not install keys or manage `~/.ssh`.

On WSL and macOS, `tunnel up` uses the local `~/.ssh/lan-host.sh arch` check
to select LAN or Tailscale at startup. Rerun it after changing networks, or
force `tunnel up lan` / `tunnel up tailscale`. The `arch-tunnel-*` aliases
and their port lists belong in the machine's SSH config.

## Package bootstrap

The deliberately small native package manifests live in
[`packages`](packages/README.md). They restore the shell/editor foundation and
host-role essentials without snapshotting every installed application or OS
dependency. Shared runtimes and portable CLIs remain declared through Mise.

## Health check

Run `dotfiles-doctor` from any supported shell for a read-only report covering
required tools, resolved versions and paths, Git and Chezmoi state, Arch Mise
bootstrap convergence, Herdr plugins and integrations, and optional Yazi preview
support. It exits nonzero for required or managed-state failures; optional
capabilities are reported without failing the check.

## Tests

Run TypeScript tests from the repository root with `tsx`, which supplies the
TypeScript loader and resolves the runtime dependencies used by Pi extensions:

```sh
tsx --test tests/herdr-subagent.test.ts
```

Use `tsx --test tests/*.test.ts` to run the complete TypeScript test suite.
This is the authoritative runner; do not substitute `bun test` or plain
`node --test` for these files.

The managed Pi extension comes from `atuin setup --only --agent-history --agents pi`
with the installer-specific executable path replaced by `atuin`. On Unix and
WSL, the test and doctor generate the hook in a temporary home and compare it
with the managed snapshot. Native Windows Atuin can write to the real profile
even with a temporary home. The Windows doctor checks the deployed file against
Chezmoi, and the generation test runs only on Unix and WSL.

## Git layout

Portable identity, defaults, and global ignores live in `.config/git`. Profile
conditions add only integrations installed on that system. Optional machine-only
settings belong in the unmanaged `~/.config/git/local.config` file.

## LazyGit layout

All supported profiles set `XDG_CONFIG_HOME` to `~/.config`, manage one
`.config/lazygit/config.yml`, and use the same custom Neovim bridge. Unix
invokes the bridge directly; native Windows wraps it with Git Bash because
LazyGit launches editor commands through `cmd.exe` there.
