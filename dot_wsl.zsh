# WSL-specific additions kept outside the shared zsh baseline.

# Preserve terminal metadata for SSH connections to the Arch host.
export COLORTERM="${COLORTERM:-truecolor}"
export TERM_PROGRAM="${TERM_PROGRAM:-xterm-256}"

# Windows Rex puts its own CLI on PATH in WSL panes. Prefer a native CLI if present.
if [[ -n ${REX_BLOCK-} ]] && ! command -v rex >/dev/null && command -v rex.exe >/dev/null; then
  alias rex='rex.exe'
fi

# Launch the Windows-hosted PoE2 intelligence app from its project directory.
export POE2="/mnt/c/Users/Jeff Hertzler/Documents/poe2-item-intelligence"

function poe2() {
  (
    cd "$POE2" || exit 1
    command python.exe -m poe2_intel.server_control "$@"
  )
}
