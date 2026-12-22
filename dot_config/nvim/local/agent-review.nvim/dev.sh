#!/usr/bin/env bash
set -euo pipefail

plugin_root=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
local_root=$(cd "$plugin_root/.." && pwd)
source "$local_root/test-isolation.sh"
# Neovim gets a private config; gh reads the existing authenticated account.
# No auth/login/config-write command is run by this launcher or Phase 1.
gh_config=${GH_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/gh}

sandbox=${AGENT_REVIEW_DEV_HOME:-${XDG_STATE_HOME:-$HOME/.local/state}/agent-review-dev/github-review}
appname=agent-review-dev

if [[ ${1:-} == --full ]]; then
  shift
  source "$plugin_root/tests/full_profile.sh"
  exit
fi

unset AGENT_REVIEW_FULL_PROFILE
agent_nvim_snapshot_dependencies "$sandbox" "$appname" \
  snacks.nvim codediff.nvim plenary.nvim gitsigns.nvim neogit
agent_nvim_enter_isolation "$sandbox" "$appname"
export GH_CONFIG_DIR="$gh_config"

export AGENT_REVIEW_PLUGIN_ROOT="$plugin_root"
printf 'Agent Review isolated Neovim\n  sandbox: %s\n  checkout: %s\n' "$sandbox" "$PWD" >&2
exec nvim -i NONE -u "$plugin_root/tests/dev_init.lua" "$@"
