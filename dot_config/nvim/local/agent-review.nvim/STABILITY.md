# Agent Review stability checkpoint

This file records the supported local workflow, read-only GitHub reviews,
and selected discussion handoff to Pi.

## Supported user behavior

- Annotate line or characterwise line/column ranges in ordinary editable buffers.
- Add and edit multiline comments through the shared compact Agent input UI.
- Edit, resolve/reopen, remove, list, navigate, and send annotations.
- Persist workspaces, named sessions, archival state, anchors, and active-session
  selection outside repositories.
- Reanchor exact moved content and mark changed or ambiguous content stale.
- Render matching working and revision-side annotations through CodeDiff,
  including old-side inline deletion blocks.
- Accept transactional agent batches through Neovim RPC and render incoming
  annotations immediately in visible matching buffers.
- Anchor working-file findings from disk even when their files are unopened.
- Read published GitHub threads/replies, file comments, PR conversation, and
  submitted summaries in the existing picker/read-only discussion view.
- Discover exact current-branch PR candidates, requiring explicit ambiguous selection.
- Navigate available immutable PR revisions through Agent Diff; display only
  verified working/revision projections and current complete inline alignments.
- Retain separate per-session/worktree remote caches without changing private
  IDs, draft status, local send/export, RPC v1, or Pi feedback instances.
- Stage only deliberately selected published threads via Agent Bridge without
  submitting. Track addressed status locally and explicitly read cached GitHub
  summaries or selected discussions via `agent-review github list|show`.
- Stage a whole-PR triage request for Pi separately. Local reports reference
  published threads, not private annotations. Optional `githubReports` in v3
  stores the assessment and a digest baseline. Stale assessments stay labeled;
  mismatched tokens, missing sources and failed saves cannot replace a report.

## Public boundaries

The Neovim command surface is `:AgentReview` with subcommands. The public Lua
surface is the namespaced API returned by `require("agent_review")`, documented
in `README.md`.

Agents use the `agent-review` executable. Its implementation calls the
independently versioned `require("agent_review.rpc").dispatch(request)` boundary.
RPC wire schema is v1; on-disk persistence is schema v3, with non-destructive
v1/v2 migration. Published GitHub snapshots are a separate read-only cache, not
local annotations. Local addressed markers are optional separate v3 data.
See `GITHUB_REVIEW_PLAN.md` for Phases 1–2 and the deferred publication phase. Generic mutations reject remote
records. Hashes of seen IDs prevent reuse in new RPC imports even after clearing
the cache, without reclassifying existing private annotations. Reading inactive
sessions never restores them or changes which private notes will be staged.

AgentBridge remains the one-way dependency for shared input, composing, target
selection, socket publication, and transport. AgentBridge does not depend on or
own Agent Review state.

## Explicitly deferred

- fuzzy reanchoring of edited selected text;
- blockwise annotation targets;
- direct cursor/column selection inside CodeDiff virtual deletion rows;
- unprovable GitHub locations (missing/shallow/ambiguous history, unknown old-side
  rename filenames and outdated comparison bases);
- remote mutations and pending GitHub review management;
- forge synchronization;
- offline bundle formats.

## Tests

Run from the chezmoi source tree:

```sh
bash dot_config/nvim/local/agent-review.nvim/tests/run.sh
```

The suites use copied dependency snapshots and separate Neovim stdpaths/runtime,
not the normal installed plugin profile. `dev.sh` provides the equivalent separate
interactive editor; `tests/isolation_smoke.py` verifies it in a disposable PTY.

The isolated suite covers GitHub fixture loading/pagination/failures, cache and
private-note restart, schema migration/corrupt-state protection, picker/viewer,
request supersession/session switches, fork-aware branch discovery, exact
merge-base/revision navigation and overlays, moved/changed/ambiguous content,
renames/deletions, missing original objects, two worktrees, stale alignment and
same-window buffer/session-switch cancellation, single/multi-thread handoff,
stale target cancellation, local addressed persistence, cached CLI/RPC reads,
feedback isolation, and the review
input adapter, regular buffers, columns, CRUD, command/API boundaries,
transactional RPC, unopened-file anchoring,
AgentBridge send integration, persistence/restart, v1 migration,
reanchoring/stale state, named sessions, and CodeDiff and Agent Diff adapters.
Generic AgentBridge input, context, and command behavior is covered by
AgentBridge's own suite; Agent Diff's standalone views and patch behavior are
covered by Agent Diff's suite.
