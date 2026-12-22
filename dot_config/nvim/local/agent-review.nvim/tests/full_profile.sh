# Sourced by dev.sh --full. Keep the demo's annotations and socket directory,
# but build a fresh disk-backed copy of the installed UI for each invocation.
command -v bwrap >/dev/null || { echo 'Full profile requires bubblewrap' >&2; exit 1; }
normal_config=${XDG_CONFIG_HOME:-$HOME/.config}/nvim
normal_data=${AGENT_NVIM_DEPENDENCY_DATA:-${XDG_DATA_HOME:-$HOME/.local/share}/nvim}
[[ -f "$normal_data/lazy/lazy.nvim/lua/lazy/init.lua" && -f "$normal_config/lua/config/lazy.lua" ]] ||
  { echo 'Full profile requires an installed LazyVim configuration' >&2; exit 1; }
umask 077
mkdir -p "$sandbox"
sandbox=$(realpath "$sandbox")
run=$(mktemp -d "$sandbox/full.XXXXXXXX")
trap 'rm -rf -- "$run"' EXIT
config="$run/config/$appname"
data="$run/data/$appname"
mkdir -p "$config/local" "$data/site/queries" "$run"/{cache,home,tmp}
cp -aL --reflink=auto "$normal_config"/{init.lua,lua,lazyvim.json,lazy-lock.json} "$config/"
cp -aL --reflink=auto "$local_root"/agent-{bridge,diff,review}.nvim "$config/local/"
cp -L "$local_root/../lua/plugins/agent-review.lua" "$config/lua/plugins/agent-review.lua"
cp -aL --reflink=auto "$normal_data/lazy" "$data/"
for dir in lazy-rocks site/parser site/parser-info; do
  if [[ -d "$normal_data/$dir" ]]; then cp -aL --reflink=auto "$normal_data/$dir" "$data/$dir"; fi
done
# Query symlinks point into the installed plugin tree; skip dangling ones.
for query in "$normal_data"/site/queries/*; do
  if [[ -d "$query" ]]; then cp -aL --reflink=auto "$query" "$data/site/queries/"; fi
done

# Keep /tmp private, but don't hide the checkout when it lives under /tmp.
checkout_mount=()
cwd=$(pwd -P)
if [[ $cwd == /tmp/* ]]; then
  checkout=$(git -C "$cwd" rev-parse --show-toplevel 2>/dev/null || printf '%s' "$cwd")
  [[ $checkout == /tmp/* ]] && checkout_mount=(--ro-bind "$checkout" "$checkout")
fi
agent_nvim_enter_isolation "$sandbox" "$appname"
printf 'Agent Review · copied LazyVim profile · offline · agent sends disabled\n' >&2
# Only the disposable profile and its private state are writable. In particular
# no normal plugin, checkout or configuration path is mounted writable.
bwrap --die-with-parent --unshare-pid --unshare-net --unshare-ipc \
  --ro-bind / / --proc /proc --dev /dev --tmpfs /run/user \
  --bind "$run" "$run" --bind "$run/tmp" /tmp "${checkout_mount[@]}" \
  --bind "$XDG_STATE_HOME" "$XDG_STATE_HOME" --bind "$XDG_RUNTIME_DIR" "$XDG_RUNTIME_DIR" \
  --clearenv --setenv PATH "$PATH" --setenv HOME "$run/home" \
  --setenv TERM "${TERM:-xterm-256color}" --setenv COLORTERM "${COLORTERM:-}" \
  --setenv LANG "${LANG:-C.UTF-8}" --setenv USER "$(id -un)" \
  --setenv NVIM_APPNAME "$appname" --setenv XDG_CONFIG_HOME "$run/config" \
  --setenv XDG_DATA_HOME "$run/data" --setenv XDG_CACHE_HOME "$run/cache" \
  --setenv XDG_STATE_HOME "$XDG_STATE_HOME" --setenv XDG_RUNTIME_DIR "$XDG_RUNTIME_DIR" \
  --setenv AGENT_REVIEW_PLUGIN_ROOT "$config/local/agent-review.nvim" \
  --setenv AGENT_REVIEW_FULL_PROFILE 1 --chdir "$cwd" \
  -- "$(command -v nvim)" -i NONE -u "$config/local/agent-review.nvim/tests/dev_init.lua" "$@"
