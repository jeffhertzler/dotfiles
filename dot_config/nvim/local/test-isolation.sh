# Shared Neovim test/development isolation helpers.
# Source this file before starting Neovim; it never mutates the normal profile.

agent_nvim_snapshot_dependencies() {
  local sandbox=$1
  local appname=$2
  shift 2

  local normal_data=${AGENT_NVIM_DEPENDENCY_DATA:-${XDG_DATA_HOME:-$HOME/.local/share}/nvim}
  local source_root="$normal_data/lazy"
  local target_root="$sandbox/data/$appname/lazy"
  mkdir -p "$target_root"

  local dependency source target
  for dependency in "$@"; do
    source="$source_root/$dependency"
    target="$target_root/$dependency"
    if [[ ! -e "$source" ]]; then
      printf 'Missing Neovim dependency snapshot source: %s\n' "$source" >&2
      return 1
    fi
    if [[ ! -e "$target" ]]; then
      cp -aL --reflink=auto "$source" "$target"
    fi
  done
}

agent_nvim_enter_isolation() {
  local sandbox=$1
  local appname=$2

  mkdir -p "$sandbox/config" "$sandbox/data" "$sandbox/cache" "$sandbox/state" "$sandbox/runtime"
  chmod 700 "$sandbox" "$sandbox/runtime"

  export XDG_CONFIG_HOME="$sandbox/config"
  export XDG_DATA_HOME="$sandbox/data"
  export XDG_CACHE_HOME="$sandbox/cache"
  export XDG_STATE_HOME="$sandbox/state"
  export XDG_RUNTIME_DIR="$sandbox/runtime"
  export NVIM_APPNAME="$appname"

  # A child editor must not identify as, publish through, or target the live
  # editor/agent session that launched it.
  unset NVIM NVIM_SERVER NVIM_LISTEN_ADDRESS
  unset NVIM_AGENT_REVIEW_STATE
  local variable
  while IFS= read -r variable; do
    unset "$variable"
  done < <(compgen -v | grep -E '^PI_(FEEDBACK|SESSION)' || true)
  unset HERDR_ENV HERDR_PANE_ID HERDR_TAB_ID HERDR_WORKSPACE_ID HERDR_SOCKET_PATH
  unset TMUX TMUX_PANE
}
