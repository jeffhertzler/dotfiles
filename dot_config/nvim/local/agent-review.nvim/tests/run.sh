#!/usr/bin/env bash
set -euo pipefail

plugin_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
tests_root="$plugin_root/tests"
local_root=$(cd "$plugin_root/.." && pwd)
tmp=$(mktemp -d "${TMPDIR:-/tmp}/agent-review-tests.XXXXXX")
trap 'rm -rf "$tmp"' EXIT

source "$local_root/test-isolation.sh"
agent_nvim_snapshot_dependencies "$tmp/xdg" agent-review-tests snacks.nvim codediff.nvim plenary.nvim
agent_nvim_enter_isolation "$tmp/xdg" agent-review-tests

run_case() {
  local name=$1
  local state=$2
  local file=$3
  local timeout_seconds=${4:-20}
  shift 4 || true

  AGENT_REVIEW_PLUGIN_ROOT="$plugin_root" \
  AGENT_REVIEW_TEST_CASE="$tests_root/cases/$name.lua" \
  AGENT_REVIEW_TEST_FILE="$file" \
  AGENT_REVIEW_TEST_TMP="$tmp/$name-work" \
  NVIM_AGENT_REVIEW_STATE="$state" \
    timeout "${timeout_seconds}s" nvim --headless -i NONE -u "$tests_root/minimal_init.lua" \
      "+lua dofile([[${tests_root}/harness.lua]])"
}

make_file() {
  local path=$1
  printf 'header\nlocal value = 200\ntarget line\nchange me\nfooter\n' >"$path"
}

for name in github_discovery github_discovery_ui github_mapping github_projection \
  github_navigation github_navigation_edges github_safety github github_failures \
  github_ui github_reading github_picker_refresh github_context github_persistence \
  github_handoff github_addressed github_rpc github_report github_report_ui \
  core columns input commands rpc rpc_unopened bridge_send codediff_mapping \
  agent_diff agent_diff_changeset patch feedback feedback_shared feedback_return \
  feedback_rpc_contexts feedback_picker_contexts feedback_stage; do
  file="$tmp/$name.lua"
  state="$tmp/$name.json"
  make_file "$file"
  run_case "$name" "$state" "$file" 20
done

file="$tmp/feedback-reader.lua"
state="$tmp/feedback-reader.json"
make_file "$file"
run_case feedback_reader "$state" "$file" 20
run_case feedback_reader_reopen "$state" "$file" 20

file="$tmp/last-line.lua"
state="$tmp/last-line.json"
for line in $(seq 1 80); do
  printf 'line %d\n' "$line"
done >"$file"
run_case last_line "$state" "$file" 20

file="$tmp/github-restart.lua"
state="$tmp/github-restart.json"
make_file "$file"
run_case github_seed "$state" "$file" 20
run_case github_verify "$state" "$file" 20

file="$tmp/persistence.lua"
state="$tmp/persistence.json"
make_file "$file"
run_case persistence_seed "$state" "$file" 20
run_case persistence_verify "$state" "$file" 20

file="$tmp/migration.lua"
state="$tmp/migration.json"
make_file "$file"
cat >"$state" <<JSON
{"schemaVersion":1,"annotations":[{"id":"review-7","author":{"kind":"human","name":"test"},"body":"migrate me","kind":"note","status":"open","freshness":"fresh","revision":{"backend":"files","selectedExpression":"WORKING"},"target":{"file":"$file","side":"working","startLine":1,"endLine":1,"selection":"line","columnEncoding":"utf-8-byte"},"anchor":{"before":[],"selected":["header"],"after":["local value = 200"]}}]}
JSON
run_case migration "$state" "$file" 20

file="$tmp/reanchor.lua"
state="$tmp/reanchor.json"
printf 'alpha\nmove me\nomega\nchange me\nend\n' >"$file"
run_case reanchor_seed "$state" "$file" 20
printf 'intro\nalpha\nmove me\nomega\nchanged\nend\n' >"$file"
run_case reanchor_verify "$state" "$file" 20

file="$tmp/sessions.lua"
state="$tmp/sessions.json"
make_file "$file"
run_case sessions_seed "$state" "$file" 20
run_case sessions_verify "$state" "$file" 20

file="$tmp/codediff-placeholder.lua"
state="$tmp/codediff.json"
make_file "$file"
run_case codediff "$state" "$file" 30

# A real attached screen catches redraw failures that headless cases cannot.
AGENT_REVIEW_PLUGIN_ROOT="$plugin_root" \
  timeout 20s "${NVIM_TEST_PYTHON:-pynvim-python}" \
    "$tests_root/feedback_redraw_test.py" "$plugin_root" "$tmp/feedback-redraw"

bash "$tests_root/github_cli.sh"

printf '\nAll agent-review tests passed.\n'
