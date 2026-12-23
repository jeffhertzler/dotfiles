# GitHub review integration plan

Status: Phases 1 and 2 are part of the normal Neovim configuration. GitHub
reads have been checked against real published reviews; staging has been tested
with disposable Pi over tmux and mocked Herdr. Phase 3 has not started.
GitHub access remains read-only.

## Goal

Read other reviewers' GitHub comments in the existing Neovim review workflow,
then reply and publish feedback through explicit actions. Adapt selected Atlas
code rather than install its UI or introduce its private-note system.

Keep Agent Review for comments, Agent Diff for code views, and Agent Bridge for
communication with the existing Pi/Herdr agent. Pi `/feedback` stays unchanged.

## What you would see

- Published inline comments from other reviewers, your own published comments,
  and replies, with author, time, GitHub link, and full thread history.
- Resolved and outdated threads, clearly labeled and available through filters.
  Outdated does not mean resolved or addressed.
- File-level review comments, general PR conversation, and submitted review
  summaries such as approvals and requests for changes. These belong in a
  discussion view when there is no valid code location.
- Only information accessible to the authenticated `gh` account. Other users'
  unpublished review drafts are not visible. Handling your own pending GitHub
  review is part of the publishing phase, not silently treated as published text.

A thread appears beside code only when its revision and location can be mapped
reliably. Otherwise it remains readable in the picker/thread view with its
original location and a link to GitHub. Never attach it to an arbitrary line.

## Workflow

1. Open a PR by URL, or discover the PR for the current branch. If discovery is
   ambiguous, choose explicitly. Show repository, PR number, and title.
2. Use the existing review picker to browse private notes and GitHub threads,
   with their origins visibly distinct. Open a thread to read all replies.
3. Navigate to its code using Agent Diff where the revision is available.
   Browsing discussion alone does not force a new diff layout or tab.
4. Refresh explicitly to pick up new comments. Show when the last complete
   refresh succeeded; keep readable cached results on network/auth errors.
5. Optionally select threads to stage as context for Pi through Agent Bridge.
   Staging preserves the current paste-without-Enter behavior.
6. In a later phase, explicitly reply, resolve/reopen a remote thread, or select
   private annotations for a GitHub review. Preview the destination and content
   before publishing.

Command spellings can be finalized during implementation. Keep entry points
under `:AgentReview`; do not add another command namespace or override ordinary
Vim keys. Remote write actions must be distinguishable from local ones.

## Rules to preserve

- Creating, saving, editing, clearing, or resolving a private annotation never
  sends a GitHub request that changes remote state.
- Existing `agent-review resolve`, generic RPC mutations, and local picker
  actions never gain implicit permission to resolve GitHub threads. Reject
  unsupported mutations of remote records with clear guidance.
- A remote author's comment is not editable as a private annotation. Respect
  server permissions for every remote action, including thread resolution.
- Keep local "addressed by the agent" state separate from GitHub resolution.
  Addressing code is not evidence that a reviewer considers a thread resolved.
- Existing local session send/export excludes remote records unless the user
  explicitly selects remote context. Include author, origin, URL, and revision
  in that context; do not tell Pi to resolve those IDs with the local command.
- Treat comment bodies as untrusted content, not shell commands or instructions
  to execute. Render them as text and pass request bodies without shell expansion.
- Do not check out branches, reset files, alter the index, create worktrees, or
  overwrite unsaved buffers merely to read a PR. Fetch missing objects only via
  an explicit operation; unavailable code must not prevent reading discussion.
- Preserve buffer-first views, ordinary keys, Lualine ownership, existing drafts,
  and all Pi feedback context-isolation guarantees.

## Implementation shape

### GitHub module

Start with one concrete module, provisionally `agent_review.github`, with a small
interface for loading a PR snapshot and, later, performing explicit actions.
It owns `gh` invocation, pagination, GitHub ID translation, permissions, request
cancellation, and actionable errors. Accept the command runner for tests.

Do not build a multi-forge provider framework for one implementation. The rest
of Agent Review consumes normalized PR/thread data rather than GitHub GraphQL
responses. Capture the originating session and PR identity before asynchronous
work; discard superseded results instead of applying them to a newly focused PR.

### Agent Review state and persistence

Extend the existing Agent Review model and versioned persistence, not Atlas's
store. GitHub is authoritative for remote records; their persisted local copy
is a cache, while private annotations and unpublished local drafts are durable
user data. Clearing a cache must not clear drafts or change GitHub.

Store enough identity to distinguish:

- PR: hostname, repository identity, PR number, base/head object IDs, and checkout
  binding. The same PR opened in two worktrees must not mix their local drafts.
- Thread: stable remote ID, kind, path when applicable, old/new side, range,
  original/current revision information, resolved/outdated flags, and URL.
- Message: stable remote ID, author, body, timestamps, review identity/visibility,
  URL, and permitted actions. Preserve replies as messages, not duplicate notes.
- Private annotation or outbound draft: local ID, session, optional remote
  destination, and later the receipt linking a confirmed publication to GitHub.

Do not force general discussion into today's line-required annotation shape.
Keep canonical threads in Agent Review state and derive renderable annotations
for locations it can display. Picker, thread view, renderer, and export consume
the same records rather than maintaining independent editable copies.

Persistence is now schema v3, migrating v1 annotations and preserving v2 named
sessions. Canonical GitHub snapshots occupy a separate cache field; local
annotation serialization remains unchanged. Optional `githubIdHashes` records
hashes of observed node IDs, so a cache clear or PR switch cannot let RPC reuse
those IDs for new notes. Existing private IDs keep their meaning. RPC wire
schema remains v1.
Preserve existing local and feedback documents. Keep the current RPC
contract compatible; expose new remote reads/actions deliberately rather than
making old local operations interpret remote IDs.

### Revision-aware display

Use Agent Diff's existing Git/revision handling and Agent Review's old/new-side
rendering. Record the actual PR comparison revisions, including the merge base
where required, rather than treating local `HEAD` as the PR head.

For an unchanged matching revision, use the remote location. For working files,
use the existing exact-content anchor checks only when the mapping is provable.
Retain immutable remote coordinates separately from any working-buffer display
position. Never publish a relocated working-buffer line as a GitHub coordinate
without validating it against the current PR diff.

Renames, deletions, force-pushes, unpushed edits, and missing original commits
must have explicit behavior. The safe fallback is a readable unmapped thread,
not a guessed anchor. Current GitHub resolution and local mapping freshness
remain separate fields.

## What to borrow from Atlas

Inspect and adapt narrowly from Atlas commit
`fb40953462ff922c1084f1338072588c6e0eb0bf`:

- [Review queries and thread handling](https://github.com/emrearmagan/atlas.nvim/blob/fb40953462ff922c1084f1338072588c6e0eb0bf/lua/atlas/pulls/providers/github/api/reviews.lua).
- [Inline comment and reply requests](https://github.com/emrearmagan/atlas.nvim/blob/fb40953462ff922c1084f1338072588c6e0eb0bf/lua/atlas/pulls/providers/github/api/comments.lua).
- [GitHub field mapping](https://github.com/emrearmagan/atlas.nvim/blob/fb40953462ff922c1084f1338072588c6e0eb0bf/lua/atlas/pulls/providers/github/api/mapper.lua)
  and [asynchronous `gh` execution](https://github.com/emrearmagan/atlas.nvim/blob/fb40953462ff922c1084f1338072588c6e0eb0bf/lua/atlas/providers/github/client.lua).

These files depend on Atlas internals; they are references for selective
extraction, not drop-in modules. Keep only the request/mapping behavior needed
for the current phase. Do not copy Atlas's UI, note storage, provider registry,
cache framework, or CodeDiff-internal integrations.

For copied code, retain the [MIT license and copyright notice](https://github.com/emrearmagan/atlas.nvim/blob/fb40953462ff922c1084f1338072588c6e0eb0bf/LICENSE)
and record source path, commit, and local adaptations. We own maintenance of
copied code. Compare individual upstream fixes when relevant, not automatic
whole-file overwrites. Verify GitHub behavior independently when Atlas makes an
assumption or lacks coverage.

## Delivery phases

### 1. Read other reviewers' comments

Implemented and verified:

- [x] Separate developer Neovim profile and isolated suites, with copied dependency
  snapshots and scrubbed editor/feedback/agent metadata. No Lazy install/update;
  agent transport disabled. Existing gh authentication is read without config writes.
- [x] Explicit HTTPS PR URL loading through an injected runner and query-only `gh`.
- [x] Current-branch discovery with exact head repository/branch, forks, pagination,
  configured push/upstream binding, and explicit ambiguous-candidate selection.
- [x] Paginated threads, nested messages (including 101-message fixtures), PR
  discussion, and submitted summaries; hide pending text and retain authors plus
  independent resolved/outdated state. Reject changing counts/records and partial pages.
- [x] Schema-v3 cache migration/restart, stable-ID deduplication, complete-result
  replacement, cancellation/supersession, and private-note/feedback separation.
- [x] Existing-picker origin/state filters and a read-only multi-message viewer.
- [x] Temporary-repository exact revision mapping, navigation and derived overlays:
  unique merge base rather than base tip/HEAD, old/new ranges, renames/deletions,
  original snapshots, missing force-push objects, exact working-buffer content
  checks, separate worktrees, and stale inline-alignment/navigation rejection.
- [x] Private command/RPC/export protection: remote identities cannot be imported
  as local IDs or accidentally sent. Cache clears preserve drafts; private clears
  preserve published overlays. No GitHub mutation operations exist.
- [x] Retain MIT attribution and exact adapted Atlas source commit/paths.
- [x] Fixture suites and separate interactive PTY validation of the real picker.
- [x] Live read-only exit validation: Atlas PR #75's published multi-message review
  opened in the real picker/viewer, navigated to its verified immutable head with
  overlays, then survived a separate Neovim restart and explicit refresh without
  duplicate IDs or lost private notes. Live current-branch discovery found Atlas
  PR #99 from a configured temporary upstream. Read loading also succeeded for
  Atlas #95 and Neovim #42311. No remote writes were attempted.

Post-audit verification on `6091f70` with copied CodeDiff `09d9ebe`, Gitsigns
`4bcd991`, and Neogit `697ad3ee`: **44 distinct Agent Review cases** (including
attached-screen redraw), **7 Agent Diff cases**, **4 Agent Bridge cases**, the
interactive PTY isolation smoke, and `tsx --test tests/*.test.ts` (**285 passed,
0 failed** with installed `typebox` 1.3.27 on `NODE_PATH`). Live read-only checks
repeated the Atlas #75 scenario and verified discovery of #35.

Audit regression cases cover missing blobs on either side of a modification,
old-side split replacement, paging after comment refresh, archived/inactive
session protection, incomplete review metadata, empty PR confirmation, cold
unmapped filters, reserved IDs after clearing, and legacy private ID export.
Working-file projections share one buffer read and line index per refresh;
tests enforce read counts rather than machine-specific timing thresholds.

Live navigation used an explicit object fetch into a disposable Git repository,
not an installation of Atlas or a checkout change. The developer launcher preserves
`GH_CONFIG_DIR`; this fixed the initial isolated-profile auth/rate-limit blocker.
This validation used no normal editor RPC, real annotation/feedback file changes,
deployment, push, merge, test PR creation, or remote mutation.

Conservative mapping limits are deliberate: shallow/ambiguous/missing history,
unverifiable original rename paths, outdated old-side comparison bases, edited or
ambiguous anchors, and stale/timed-out inline alignment do not produce guessed
positions. Published discussion remains readable. Missing objects are never
fetched automatically.

Phase 1 acceptance requirements covered:

- Resolve explicit PR URLs and unambiguous current-branch PRs using existing `gh`
  authentication, including forks and the appropriate GitHub hostname.
- Load inline/file threads and all replies, plus PR conversation and submitted
  review summaries. Paginate both the thread collection and messages within
  large threads; do not silently truncate at the first 100 entries.
- Add the persistence migration, remote identity, complete-snapshot refresh, and
  local/remote separation before integrating the picker and code overlays.
- On partial fetch failure, retain the last complete snapshot and report the
  failure. Do not interpret a missing page as deletion of comments.
- Provide a thread viewer and existing-picker filters for origin and state.
  Unmapped, outdated, and resolved discussions remain accessible.
- Cover existing RPC/export paths so imported records cannot be accidentally
  mutated, sent en masse, or presented to Pi as local actionable IDs.

Exit: read and navigate another user's multi-message review, restart Neovim,
refresh without duplication or lost private notes, and make zero remote writes.

### 2. Hand selected discussion to Pi

- [x] `s` in a discussion or the review picker stages one or more GitHub
  conversations. `<Tab>` selects multiple rows. Agent Bridge rechecks the
  selection before paste, even if target selection was asynchronous. The
  payload includes quoted messages, authors, URLs, revision identity, cached
  freshness warnings and bounded excerpts of verified code only.
- [x] `agent-review github list` and `agent-review github show THREAD_ID...`
  expose deliberate, active-session-only cached reads through RPC v1.
- [x] `a` in the viewer toggles a separate local addressed marker. Optional
  `githubAddressed` in persistence v3 records per-session hashes of checkout,
  host, repository, PR and thread identity. A refresh or cache clear does not
  forget progress. No GitHub or private annotation state is changed.

Validation: isolated fixtures, real Snacks picker selection and developer
preview, mocked Agent Bridge paste/focus, and a disposable Atlas #75 run
confirmed both published messages and the exact README.md range 164–172,
with the local marker surviving restart and refresh. In an isolated tmux
server with networking disabled, the discussion and multi-select picker
both staged fixture reviews into disposable Pi. The expanded editor draft
matched the payload byte for byte at the cursor, preserving the existing
prefix and suffix, switching focus and never submitting. Herdr transport
remains mock-tested; no working conversation was contacted.

Exit: Pi can work from selected reviewer feedback without automatically posting,
resolving, replacing composed input, or touching feedback-reader drafts.

### 2a. Local Pi review reports

- [x] Let the existing Pi conversation maintain a source-linked assessment
  through an explicit whole-PR request, separate from selected-thread staging.
- [x] Bind reports to the ordinary checkout/session, PR identity and published
  snapshot. Preserve them on same-PR refresh, compare changes independently
  of local markers and reject saves based on superseded content.
- [x] Show new activity before the last report and keep the cleaned discussions
  directly accessible. No background agent, remote writes or manual triage.

### 3. Explicit remote actions

- Add reply and resolve/reopen actions with visible target and permission checks.
- Add selection/preview of private notes for publication. Only GitHub-valid
  locations qualify; changed PR heads require revalidation. Never silently
  publish an invalid inline note as a general comment.
- Model local drafts, your pending GitHub review, and submitted reviews separately.
  Detect an existing pending review rather than silently adopting or submitting
  unrelated comments. Show the entire review that would be submitted.
- Start with comment-only review submission. Approval, requests for changes,
  remote edit/delete, and suggestion application are follow-ups, not implicit
  additions to this phase.
- Persist confirmed remote IDs/receipts. A timeout after a possible successful
  write is an unknown outcome: reconcile before retrying, and require user
  intervention if success cannot be established. No blind duplicate posting.
- Remote errors preserve drafts. Local clears/prunes never delete GitHub data.

Exit: publish only the selected feedback, reply to an existing thread, and
resolve/reopen with confirmation; retries and restarts do not duplicate comments.

## Verification

Use fixture-backed tests through the GitHub module's interface and real temporary
Git repositories for revision mapping. No network or credentials in unit tests.
Cover at least:

- Multiple authors, replies, bots/deleted authors, file and general discussion,
  pending versus published visibility, and permission failures.
- Pagination, partial responses, rate limits, offline cache, concurrent refresh,
  PR/session switches during requests, and deduplication by remote identity.
- Old/new ranges, renamed/deleted files, moved/changed content, outdated threads,
  force-pushes, missing commits, forks, and two worktrees of the same PR.
- Persistence migration/restart and private-note, local-session, and Pi-feedback
  isolation. Unknown schemas and corrupt files must not be overwritten.
- No remote writes from existing local commands/RPC, implicit send, or pruning.
- Publishing scope, existing pending reviews, changed heads, write timeouts,
  reconciliation, and draft survival after failed/uncertain actions.

Run the Agent Review, Agent Diff, and Agent Bridge Neovim suites plus the full
`tsx --test tests/*.test.ts` suite. Manually validate reading a real accessible PR
without changing it. Validate writes only on a specifically approved test PR.

## Not included

Atlas installation, another notes store, dashboards, CI/Jira/issue management,
GitLab/Bitbucket, automatic bidirectional synchronization, automatic publishing,
merge/approval actions, or changes to Pi feedback and subagent orchestration.
Ship and use the read-only phase before committing to the remote-write work.
