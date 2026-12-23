#!/usr/bin/env bash
set -euo pipefail

cli=$(dirname "$0")/../../../../../dot_local/bin/executable_agent-review
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# The child sees only fixture tools; there is no real Neovim, gh, or registry.
for tool in bash base64 tr jq; do
  ln -s "$(command -v "$tool")" "$tmp/$tool"
done
cat > "$tmp/nvim" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
[[ $1 == --headless && $2 == --server && $3 == fixture && $4 == --remote-expr ]]
if [[ $5 == v:servername ]]; then exit 0; fi
encoded=${5#*'vim.base64.decode([['}
request=$(printf '%s' "${encoded%%']]'*}" | base64 -d)
if [[ $request == *'"unknown"'* ]]; then
  printf '%s' '{"ok":false,"error":"unknown thread"}'
else
  printf '%s' "$request"
fi
MOCK
chmod +x "$tmp/nvim"
run() { env -i HOME="$tmp" PATH="$tmp" NVIM_SERVER=fixture bash "$cli" github "$@"; }

# A dead target must not redirect cached reads to another healthy editor.
mkdir -p "$tmp/.local/lib"
printf '%s\n' 'nvim_target_resolve() { NVIM_TARGET_SERVER=fixture; }' > "$tmp/.local/lib/nvim-target.sh"
if env -i HOME="$tmp" PATH="$tmp" bash "$cli" --server dead github list > "$tmp/output" 2>"$tmp/error"; then exit 1; fi
[[ ! -s $tmp/output ]]
grep -q 'selected Neovim server unavailable' "$tmp/error"
if env -i HOME="$tmp" PATH="$tmp" NVIM_SERVER=dead bash "$cli" github show THREAD_1 > "$tmp/output" 2>"$tmp/error"; then exit 1; fi
[[ ! -s $tmp/output ]]
grep -q 'selected Neovim server unavailable' "$tmp/error"
env -i HOME="$tmp" PATH="$tmp" bash "$cli" github list | jq -e '.operation == "github.list"' >/dev/null

run list | jq -e '. == {operation:"github.list",payload:{schemaVersion:1}}' >/dev/null
run show THREAD_2 THREAD_1 | jq -e '. == {operation:"github.show",payload:{schemaVersion:1,ids:["THREAD_2","THREAD_1"]}}' >/dev/null
if run show unknown > "$tmp/error"; then exit 1; fi
jq -e '.ok == false' "$tmp/error" >/dev/null
invalid() {
  local status=0
  run "$@" >/dev/null 2>&1 || status=$?
  [[ $status == 2 ]]
}
invalid
invalid list --all
invalid show
invalid show --all
invalid show ''
invalid show $'THREAD_1\nTHREAD_2'
invalid resolve THREAD_1
run report | jq -e '.operation == "github.report"' >/dev/null
invalid report --stdin
invalid report --all
save() { env -i HOME="$tmp" PATH="$tmp" bash "$cli" --server fixture github report --stdin; }
printf '%s' '{"schemaVersion":1,"token":"abc","summary":"Ready","items":[]}' | save |
  jq -e '.operation == "github.report.save" and .payload.summary == "Ready" and .payload.items == []' >/dev/null
for bad in '42' '[]' '{} {}' '' '{'; do
  if printf '%s' "$bad" | save 2>/dev/null; then exit 1; fi
done
if jq -cn '{summary:("x"*49153)}' | save 2>/dev/null; then exit 1; fi
printf 'PASS github_cli.sh\n'
