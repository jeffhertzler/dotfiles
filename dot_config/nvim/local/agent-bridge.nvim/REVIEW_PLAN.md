# Agent Review plan

## Status

This document captures the direction established while researching a native
Neovim review workflow for agent-authored changes.

Current setup:

- `agent-bridge.nvim` sends file, selection, and diagnostic context to agents
  through Herdr or tmux.
- Neovim publishes an RPC server address for both Herdr and tmux environments.
- `agent-review.nvim` now contains a buffer-first annotation core with versioned
  persistence and bidirectional agent RPC.
- `codediff.nvim` is installed as an optional diff-view adapter, not as a
  requirement for creating or rendering annotations.
- `review.nvim` was evaluated and removed. Its rendering and CodeDiff lifecycle
  code remain useful references, but its readonly mode, focus behavior, broad
  keymaps, and data model do not fit the desired workflow.
- Hunk will not be embedded in a Neovim terminal because that loses normal
  Neovim editing and navigation.

## Product definition

Build a native Neovim annotation layer where:

- annotations work directly in ordinary editable file buffers;
- diff views add revision and old/new-side context without owning the core;
- deleted content may be rendered virtually without losing old-side identity;
- annotations can target files, hunks, lines, or optional line/column ranges;
- humans and coding agents can both create and manage annotations;
- annotations remain visible while reviewing and editing;
- agent communication uses the existing Herdr/tmux bridge;
- Git is supported first, but the model and UI are not Git-specific;
- JJ and GitHub can be added through adapters without rewriting the review UI.

The annotation model, extmark anchoring, picker, and agent transport must work
without a diff UI. CodeDiff enriches the same annotations with revision-aware
old/new rendering when a diff is open.

```text
ordinary file buffers -----------------------┐
                                             v
Neogit / jj.nvim / Octo -> changeset -> CodeDiff adapter
                                             |
                                             v
                                   Agent Review layer
                                             |
                                             v
                                  agent-bridge + RPC
                                             |
                                             v
                                  Pi / Claude / OpenCode
```

## UX principles

1. **Normal Neovim first**
   - Never make the working file non-modifiable.
   - Do not introduce a separate review mode.
   - Preserve normal motions, text objects, search, registers, LSP, and editing.

2. **Minimal keymaps**
   - Do not override keys such as `i`, `d`, `e`, `q`, `f`, or `<Tab>`.
   - Start with one normal/visual annotation action.
   - Use a picker for list/edit/delete/resolve operations.
   - Leave layout, hunk, and file navigation to whichever diff/VCS adapter is active.

3. **No duplicate permanent sidebars**
   - Neogit, JJ tools, Octo, and CodeDiff can all provide file lists.
   - Only one layer should own changeset/file navigation in a workflow.
   - Prefer `]f`/`[f`, `]n`/`[n`, and Snacks pickers over another permanent panel.
   - CodeDiff's explorer can be hidden when another tool launches the review.

4. **Comments are structured state, not prompt text**
   - Human comments, agent comments, and eventual forge threads use one model.
   - Rendering and transport consume that model independently.

5. **Shared native input, distinct lifecycles**
   - AgentBridge owns one bordered, multiline native input primitive.
   - Agent composing uses a large persistent instance; annotation add/edit uses
     a compact auto-growing transient instance.
   - Leaving insert mode must preserve the draft and normal Neovim editing.

## Buffer-first core

The core owns annotations in regular file buffers using paths, optional
revisions, content anchors, and extmarks. It must support add, render, navigate,
edit, resolve, import, export, and persistence without loading CodeDiff. A
working-file annotation should also appear on the matching working side when a
diff adapter displays that same buffer.

## CodeDiff adapter

Use CodeDiff only for:

- diff computation and alignment;
- inline and side-by-side layouts;
- syntax and character-level highlighting;
- old/new buffer loading;
- hunk and file navigation;
- refreshing after file changes;
- direct file and directory comparisons.

Do not make the review layer depend on CodeDiff's lifecycle, Git explorer, or
repository state. The adapter translates CodeDiff buffers, revisions, diff
ranges, layout changes, and virtual deleted lines into the core model. Removing
CodeDiff must leave regular-buffer annotations fully functional.

## Core technical problem: old-side annotations

Working-buffer annotations use ordinary extmarks and are the baseline. New-side
virtual-revision annotations use the same mechanism when backed by a real
buffer. Old-side and inline-deletion annotations additionally require a
diff-aware anchor.

### Side-by-side layout

The original side is a real readonly/scratch buffer. An annotation can render as
an extmark there while storing the original file path, revision, and line range.

### Inline layout

Deleted lines are CodeDiff `virt_lines`. They do not have independent Neovim
buffer positions, and the cursor cannot enter them. The review layer therefore
needs a mapping such as:

```text
visible deletion block
  -> CodeDiff hunk/change
  -> old file line range
  -> nearest real buffer anchor used only for display
```

Possible initial interaction:

1. Put the cursor beside a deletion block.
2. Invoke the annotation action.
3. If multiple old lines are present, choose an old line/range in a small picker.
4. Optionally narrow the target to columns within the selected old line(s).
5. Store an explicit `side = "old"` annotation.
6. Render its note adjacent to the virtual deletion block.

Toggling inline/side-by-side must preserve the same annotation and only change
its rendering strategy. Column targeting is straightforward in real old/new
buffers and remains optional for virtual deletions, where the renderer must map
the stored old-side columns into CodeDiff's virtual-line chunks.

## Annotation model

Initial model sketch:

```lua
{
  id = "review-123",
  session_id = "session-456",

  author = {
    kind = "human", -- human | agent | forge
    name = "jeff",
  },

  target = {
    file = "lua/example.lua",
    old_file = nil, -- populated for renames
    side = "working", -- working | old | new | file | hunk
    start_line = 42,
    start_col = 8, -- optional
    end_line = 45,
    end_col = 21, -- optional
    column_encoding = "utf-8-byte", -- explicit at persistence/RPC boundaries
    hunk_id = nil,
  },

  body = "This loses the original error context.",
  kind = "issue", -- note | question | suggestion | issue | praise
  status = "open", -- open | acknowledged | resolved | stale

  revision = {
    backend = "git", -- git | jj | files | github
    base_expression = "HEAD",
    base_object_id = "...",
    target_expression = "WORKING",
    target_object_id = nil,
  },

  anchor = {
    before = { "..." },
    selected = { "..." },
    after = { "..." },
    fingerprint = "...",
  },

  remote = nil, -- eventual GitHub thread/review identifiers
  created_at = "...",
  updated_at = "...",
}
```

Line and column numbers are useful location hints, but selected text,
surrounding content, and immutable revision/tree identifiers provide durable
anchoring. A missing column means the whole targeted line range. Characterwise
visual selections populate columns; linewise selections do not. Blockwise
selections can initially normalize to one span per line rather than complicating
the core target shape.

Neovim extmarks use zero-based byte columns with an exclusive end, while the
existing agent-bridge references are human-facing and one-based. Normalize at
API boundaries and record the column encoding explicitly so multibyte text and
future LSP integrations are not ambiguous.

## Reanchoring and freshness

Borrow the conceptual model from `doubt.nvim`:

- `fresh`: target content still matches;
- `reanchored`: target moved but was found from surrounding context;
- `stale`: referenced content changed or cannot be located reliably;
- `resolved`: explicitly completed by a human or agent.

Extmarks should track ordinary edits during a live session. Persisted sessions
must revalidate anchors when reopened or when the agent edits a file. Stale
annotations remain visible but should not silently be sent as current feedback.

## Bidirectional agent protocol

### Human to agent

The review layer builds structured review context and asks `agent-bridge.nvim`
to deliver a concise trigger to the selected Herdr/tmux agent.

Public bridge transport API:

```lua
require("agent_bridge").send(payload, {
  submit = true,
  switch_to_target = false,
})
```

Potential actions:

- send all open human annotations;
- send the annotation under the cursor;
- ask the agent to inspect the current review session;
- ask the agent to address annotations and update their statuses.

### Agent to Neovim

Use the Neovim RPC socket already published to Herdr/tmux. Expose batch-oriented
Lua functions or commands:

```lua
require("agent_bridge.review").apply({ comments = { ... } })
```

Protocol operations:

- `review.context`
- `review.list`
- `review.apply` (validated batch add)
- `review.update`
- `review.resolve`
- `review.remove`
- `review.navigate`
- `review.refresh`

RPC targets accept optional `startCol`/`endCol`; omitted columns target complete
lines. The wire format must declare whether end columns are inclusive and which
column encoding is used, then normalize to Neovim's extmark conventions.

Batch application should validate the complete payload before changing state.
Agent-created notes render through the same path as human notes, with distinct
author styling rather than a separate UI.

## Persistence

Requirements:

- survive Neovim restarts;
- support multiple repositories/worktrees and review ranges;
- avoid polluting Git/JJ status;
- be inspectable by an agent when no live RPC session is available;
- use a versioned schema.

Candidate locations:

1. `stdpath("state")` or `stdpath("data")` keyed by repository identity;
2. Git metadata directory for Git-only local state;
3. optional repo-local ignored directory for portable human/agent sessions.

Do not choose a permanent format until the live model and reanchoring proof are
working. Provide import/export so storage can evolve.

## VCS-neutral provider boundary

The review layer should consume a neutral changeset interface:

```lua
---@class ReviewVcsProvider
---@field detect_root fun(path: string): string?
---@field resolve fun(root: string, expression: string): table
---@field changed_files fun(root: string, base: table, target: table): table[]
---@field read_file fun(root: string, revision: table, path: string): string[]?
---@field watch_paths fun(root: string): string[]
```

### Git provider

Support first:

- `HEAD`, branches, tags, hashes, and working tree;
- staged/unstaged state where relevant;
- renames and deleted/untracked files;
- immutable commit/tree identifiers.

### JJ provider

Add later without changing annotations or rendering:

- revsets such as `@`, `@-`, bookmarks, and change IDs;
- working-copy commits and rewritten commits;
- commit/tree IDs plus stable change IDs;
- no staging-area assumptions;
- JJ-native conflicts.

Useful references:

- `NicolasGB/jj.nvim` CodeDiff backend and temporary-file adapter;
- `julienvincent/hunk.nvim` directory-snapshot diff editing;
- `Neojj` for a Neogit-like JJ management model.

## Longer-term native VCS/forge setup

These are integrations, not MVP dependencies:

- **Neogit**: native Git status, staging, commits, branches, rebase, push/pull,
  stashes, and worktrees. It already supports CodeDiff as a viewer.
- **jj.nvim or Neojj**: candidate native JJ management layers.
- **Octo.nvim**: GitHub issues, PRs, comments, and reviews through normal buffers.
- **GitHub adapter**: eventually map local annotations to draft PR comments and
  import existing PR threads into the common model.

Potential origins for a common annotation model:

```text
local human draft
local agent note
GitHub review thread
future GitLab/other forge thread
```

## Reference implementations

Use as inspiration, not mandatory dependencies:

- `esmuellert/codediff.nvim`
  - renderer and lifecycle APIs;
  - inline deleted-line implementation;
  - split/inline toggle and refresh behavior.
- `georgeguimaraes/review.nvim`
  - comment box rendering;
  - popup input;
  - CodeDiff lifecycle hooks;
  - old/new side storage.
  - Avoid its readonly mode, broad keymaps, focus behavior, and simple anchors.
- `makefinks/doubt.nvim`
  - persistent named sessions;
  - reanchoring and stale-state model;
  - agent-written workspace sessions.
- `modem-dev/hunk`
  - session command concepts;
  - batch comment application;
  - agent navigation and review context protocol.
  - Do not embed its TUI.
- `colewhitley/agent-review.nvim`
  - structured review serialization and tmux delivery.
  - Existing agent-bridge transport supersedes its transport.
- `talldan/nvim-diff-review-opencode-plugin`
  - agent control of native Neovim diff views over RPC.

## Phased implementation

### Stabilization checkpoint

- [x] Freeze the validated annotation/RPC surface in `agent-review.nvim/STABILITY.md`.
- [x] Move core, persistence, migration, reanchoring, session, bridge, and
  CodeDiff smoke tests into a repeatable isolated test suite.
- [x] Defer additional annotation UI until real usage identifies a need.

### UX consolidation checkpoint

Status: complete.

- [x] Rename the product and public Lua namespace to Agent Review without legacy
  Native Review command/module aliases.
- [x] Collapse user commands into `:Agent` and `:AgentReview` subcommands.
- [x] Preserve the `<leader>o…` immediate-agent and `<leader>r…` durable-review
  keymap split.
- [x] Extract AgentBridge's shared multiline, bordered, auto-growing input and
  use it for both composing and annotation add/edit.
- [x] Publish/discover the Neovim RPC socket through AgentBridge.
- [x] Add the `agent-review` CLI and an agent skill.
- [x] Make agent refresh run `checktime` and anchor unopened working files from
  disk.
- [x] Document and test the clean namespaced Lua API and workflows.

### Phase 0: renderer evaluation

Status: substantially complete.

- [x] Install and evaluate CodeDiff.
- [x] Verify inline and side-by-side toggle.
- [x] Verify arbitrary file comparison.
- [x] Identify explorer/sidebar overlap.
- [x] Evaluate review.nvim and reject it as a direct dependency.
- [x] Cover refresh/editing edge cases: external working-file changes, external
  index changes, scratch revision replacement, and bounded pathological diffs.

### Phase 1: technical spike

Status: complete; multi-file selection and external refresh were manually verified.

Goal: prove the annotation core in regular buffers, then enrich it through an
optional CodeDiff adapter.

- [x] Create a small local review module with no persistence.
- [x] Add and render annotations in ordinary file buffers without CodeDiff.
- [x] Share working-file annotations with the matching CodeDiff working side.
- [x] Add one normal/visual annotation action for a line/range.
- [x] Preserve optional columns for characterwise visual selections.
- [x] Render and highlight line-only and line/column targets with extmarks.
- [x] Add an old-side annotation in side-by-side mode, including optional columns.
- [x] Map inline virtual deletion blocks to old lines for rendering and explicit
  `:AgentReview add old` selection.
- [x] Preserve annotations while toggling layouts.
- [x] Verify annotations across multi-file CodeDiff selection and external refresh.
- [x] Keep the modified buffer editable throughout.
- [x] Add a compact Snacks picker for navigation and removal.
- [x] Remove annotations from the picker, cursor, or public API.
- [x] Edit annotations from the picker, cursor, or public API.
- [x] Resolve and reopen annotations from the picker, cursor, or public API.

Exit criterion: regular-buffer annotations work independently, and human
annotations on old/working/new diff sides survive layout toggles and ordinary
edits without disrupting CodeDiff or normal Neovim behavior.

### Phase 2: bridge MVP

Status: complete.

- [x] Expose a public arbitrary-text send API from agent-bridge.
- [x] Serialize open annotations into a structured payload.
- [x] Send review feedback through existing Herdr/tmux target selection.
- [x] Add RPC `review.list` and atomically validated batch `review.apply` operations.
- [x] Render imported agent annotations with author distinction.
- [x] Add atomically validated RPC resolve/remove/update operations.

Exit criterion: a human can send several annotations to an agent, and the agent
can add several visible annotations back to the same live review.

### Phase 3: durable sessions

Status: core complete; fuzzy matching and offline bundles are explicitly deferred.

- [x] Versioned persistence format outside repositories.
- [x] Atomic debounced autosave for human and RPC mutations.
- [x] Automatic restart/session resume across repositories and plain files.
- [x] Repository-root and plain-file workspace scoping for list/send/cleanup.
- [x] Named sessions with captured backend and base/target revision context.
- [x] Store selected and surrounding context anchors.
- [x] Exact-content fresh/reanchored/stale validation with context disambiguation.
- [ ] Optional fuzzy reanchoring when selected content itself was edited.
- [x] Selective current-workspace cleanup and resolved/stale pruning.
- [x] Non-destructive session archival and restoration.
- [ ] Import/export for offline agent workflows.

### Phase 4: VCS workflow evaluation

Status: in progress; do not assume Agent Review needs to own a VCS provider.

- [x] Install Neogit while retaining external Lazygit as a fallback.
- [x] Replace CodeDiff's tab-based UI with a thin `agent-diff.nvim` host that
  reuses its C engine in editable inline and current-tab split layouts.
- [x] Reuse the same engine for Gitsigns hunk previews and Neogit character
  refinement while preserving their Git-generated operational hunks. Neogit
  keeps its line backgrounds and Tree-sitter foregrounds while exact changed
  characters use Agent Diff's stronger inner red/green groups.
- [x] Restore Neogit's full `d` popup through a no-tab changeset adapter. Show
  the file sidebar by default only when an action resolves multiple files; keep
  it toggleable in every diff view.
- [x] Add a compact diff winbar showing layout, revisions, path, file position,
  close, sidebar, and navigation controls.
- [x] Exercise `dd`, `du`, `ds`, `dh`, `dr`, `dw`, `dc`, and `dt` against real
  temporary repositories, including commits, ranges, a stash, staging, hidden
  Neogit redraws, and one-tab restoration.
- [x] Automatically refresh working buffers and Neogit changeset file lists
  after external file/index edits without overwriting unsaved local changes.
- [x] Verify durable old/new Agent Review annotations while navigating, closing,
  and reopening a multi-file revision changeset.
- [x] Verify bounded timeout behavior and live refresh on a pathological
  2,500-line rewrite.
- [ ] Evaluate native status, commits, branches, and the tested diff actions in
  sustained interactive use.
- [ ] Observe whether Agent Review needs no VCS API, thin host launch adapters,
  or a full provider boundary.
- [ ] Formalize a provider only if real workflow limitations require it.
- [ ] Evaluate jj.nvim or Neojj after the Git workflow is understood.

### Phase 5: forge integration

The proposed implementation is detailed in
[`../agent-review.nvim/GITHUB_REVIEW_PLAN.md`](../agent-review.nvim/GITHUB_REVIEW_PLAN.md).
It starts with reading other reviewers' published comments in the existing UI,
then adds selected context for Pi and explicit remote actions. Adapt selected
MIT-licensed Atlas request/mapping code through `gh`; do not install Atlas or
adopt its separate notes store. Reads and selected handoff are implemented in
`github-review` but not deployed; remote actions remain deferred.

- [x] Read GitHub PR threads, replies, and general discussion with remote identity.
- [x] Display comments at verified revisions; retain unmapped/outdated discussions.
- [x] Stage explicitly selected thread context through Agent Bridge.
- [ ] Add explicit reply and resolve/reopen actions, separate from local operations.
- [ ] Publish selected drafts with preview and safe handling of uncertain writes.

## Immediate next steps

1. Use the now-automated Neogit/Agent Diff/Agent Review path in sustained daily
   work and record friction that cannot be inferred from fixtures.
2. Observe the adaptive large-rewrite fallback in real files. The pathological
   2,500-line fixture remains bounded by skipping Tree-sitter parsing for
   virtual old text after refinement times out; ordinary sparse edits retain
   syntax-colored virtual text.
3. Keep the Herdr/tmux Lazygit popup available as the familiar fallback. Do not
   add a VCS provider, JJ adapter, or forge coupling until real use exposes a
   concrete boundary the buffer-first core cannot handle.

## Resolved design decisions

- AgentReview depends one-way on AgentBridge for input, composing, transport,
  target selection, and socket publication. AgentBridge does not own review
  state or depend on AgentReview.
- `:Agent` owns immediate communication; `:AgentReview` owns durable feedback.
- Inline old-side selection uses explicit `:AgentReview add old` plus an old-line
  picker because virtual deletion rows cannot receive the cursor.
- Stored/RPC positions use one-based lines and UTF-8 byte columns; renderer
  boundaries normalize to Neovim extmark conventions.
- Live agent integration uses the published Neovim RPC socket. Offline bundles
  remain optional deferred work.
- Flat annotations are sufficient for the current local MVP.

## Open questions

- Should annotation kinds remain fixed or become user-configurable?
- Are threads/replies needed when forge integration begins?
- Should a successfully reanchored human comment remain open automatically or
  require explicit resolution?
- Is fuzzy reanchoring worth the risk of attaching feedback to edited content?
