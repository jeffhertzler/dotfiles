# Shared Bash/Zsh Pi entry points. Herdr invokes a quoted `pi` in the pane's
# interactive shell; functions (unlike aliases) still resolve for that command.
unalias pb pi-bolt 2>/dev/null || true

function pb() {
  # Management commands must remain first in argv, before session-only flags.
  case "${1:-}" in
    --herdr-pi|install|remove|uninstall|update|list|config|auth|mcp|service|remote-control|doctor|compile)
      command pi-bolt "$@"
      ;;
    *)
      command pi-bolt --herdr-pi "$@"
      ;;
  esac
}

function pi-bolt() {
  pb "$@"
}

function pi() {
  # Only explicitly marked job/child panes opt in; normal Pi stays unchanged.
  case "${PI_HERDR_HARNESS:-pi}" in
    pi)
      command pi "$@"
      ;;
    pi-bolt)
      pb "$@"
      ;;
    *)
      printf 'pi: unsupported PI_HERDR_HARNESS: %s\n' "$PI_HERDR_HARNESS" >&2
      return 2
      ;;
  esac
}
