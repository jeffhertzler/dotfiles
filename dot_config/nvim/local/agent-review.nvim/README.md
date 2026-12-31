# agent-review.nvim

Buffer-first, persistent human and agent review annotations for ordinary Neovim
buffers. CodeDiff is an optional revision/diff adapter; AgentBridge supplies the
shared input UI, composer, agent target selection, and transport.

See [`STABILITY.md`](./STABILITY.md) for the supported surface and
[`../agent-bridge.nvim/REVIEW_PLAN.md`](../agent-bridge.nvim/REVIEW_PLAN.md) for
the broader architecture.

## Human workflow

| Mapping | Action |
| --- | --- |
| `<leader>ra` | Add a line annotation |
| visual `<leader>ra` | Annotate the selected line/column range |
| `<leader>rA` | Select and annotate a deleted line in an inline diff |
| `<leader>rd` | Remove the annotation at the cursor |
| `<leader>rc` | Clear private annotations in the active review session |
| `<leader>re` | Edit the annotation at the cursor |
| `<leader>rl` | Open the active-session picker |
| `<leader>rt` | Read the GitHub thread at the cursor, including replies |
| `<leader>rn` / `<leader>rp` | Read the next / previous GitHub discussion |
| `<leader>rgo` | Discover the current branch's PR |
| `<leader>rgr` | Refresh the cached PR |
| `<leader>rgl` | List GitHub discussions |
| `<leader>rga` / `<leader>rgn` | List locally addressed / unaddressed discussions |
| `<leader>rgc` | Clear the cached PR after confirmation |
| `<leader>rs` | Stage active-session private feedback for an agent |

The picker uses `<CR>` to navigate, `e` to edit, `r` to resolve/reopen, and `d`
to remove. Lualine shows `Review current/total` whenever the active session has
open annotations; clicking it opens the picker.

Annotation add/edit uses a compact bordered Markdown buffer. It starts one line
tall and grows to eight lines. `<CR>` inserts a newline in insert mode,
`<C-s>` or `<M-s>` saves, `<Esc>` leaves insert mode, normal `<CR>` saves, and
normal `<Esc>`, `q`, or `<C-c>` cancels.

## Command

All command interactions live under one command with completion:

```vim
:AgentReview
:AgentReview add
:AgentReview add old
:AgentReview list [--all]
:AgentReview edit [id]
:AgentReview resolve [id]
:AgentReview reopen [id]
:AgentReview remove [id]
:AgentReview send [--submit] [--all]
:AgentReview compose [--all]

:AgentReview session [list]
:AgentReview session new [name]
:AgentReview session switch <id>
:AgentReview session archive [id]
:AgentReview session clear

:AgentReview workspace [list]
:AgentReview workspace clear
:AgentReview prune [--stale] [--all]
:AgentReview clear --all
```

`:AgentReview` with no arguments opens the active review picker.

## GitHub review (Phases 1–2, read-only on GitHub)

```vim
:AgentReview github open
:AgentReview github open https://github.com/OWNER/REPO/pull/NUMBER
:AgentReview github refresh
:AgentReview github report
:AgentReview github triage
:AgentReview github thread
:AgentReview github next
:AgentReview github previous
:AgentReview github navigate [THREAD_ID]
:AgentReview github clear-cache
:AgentReview list --origin=github
:AgentReview list --origin=local
:AgentReview list --state=open
:AgentReview list --state=resolved
:AgentReview list --state=outdated
:AgentReview list --state=unmapped
:AgentReview list --state=addressed
:AgentReview list --state=unaddressed
```

Press `Space r g o` from a project file, Oil, an empty buffer, or the Snacks dashboard.
A file or diff uses its own checkout. Oil (`nvim .`) uses the local directory it
displays, including in a linked worktree. From an empty buffer or dashboard the
current window's working directory (`:pwd`) determines the checkout, even if
a different project is open in another window. The PR uses the checkout's
active review session, creating one when needed. Without a URL, discovery
uses the current branch's configured push/upstream repository and exact remote
head branch, including forks. Multiple candidates require an explicit choice;
ambiguous Git configurations need an explicit URL. HTTPS URLs support GitHub
Enterprise hostnames as well as github.com.

### Pi review report

1. Open the branch PR (`Space r g o`) or refresh its cache (`Space r g r`).
2. Press `t` in the list or report, or `Space r g t` from the checkout.
   This stages a **whole-PR triage request** in your existing Pi input without
   submitting it. Submit it when ready. Use `s` instead for selected comments.
3. Press `Space r g p` (or `p` in the list) to read the result. The report
   updates in place if open. Move to an item and press Enter for the source
   discussion or a list of its sources. Press `l` for all discussions.
   `Space r g l` always opens the list directly.

After the first report, opening or refreshing the same PR shows the report
first. Refresh compares published messages, replies, resolution, PR metadata
and revisions with what Pi read. Changes appear above the previous assessment.
Pi only reassesses on request; there is no polling or background inference.
The GitHub count is independent of Pi's conclusions. This is a report on
cached discussions, not live CI or merge readiness. Switching PRs or clearing
the cache drops that session's report.

The request pins the Neovim socket and a token for the checkout, session,
PR and cached inputs. `agent-review --server SOCKET github report` returns
the thread index and assessment; `github show` reads the published messages.
`github report --stdin` replaces the local report only if the token and
all source thread IDs still match. These RPC v1 operations are
`github.report` and `github.report.save`. Neither the report nor its links
are private annotations. See the agent-review skill for the JSON format.

### Reading discussions

To read an inline comment, put the cursor on the **code line**, not the virtual
box, and press `<leader>rt` (`Space r t` in the demo). Any highlighted line of a
range works. For a deleted line in an inline diff, use the real line the box is
attached to. A single thread opens directly with its replies; if several overlap,
only those conversations appear in the picker. `q` or `<Esc>` returns to the
same line. The shortcut is buffer-local and won't replace an existing mapping;
`:AgentReview github thread` does the same thing.

Use `Space r n` and `Space r p` from code or the discussion popup to step
through cached GitHub discussions across files, wrapping at either end. From
code, navigation starts relative to the inline thread under the cursor, or
at the first/last discussion otherwise. Opening a filtered picker row keeps
navigation within that session's filtered list. The source stays put until
you explicitly jump with Enter. Bare `n` and `p` keep their normal meanings.

The picker uses your Snacks layout when GitHub discussions are present.
GitHub rows show the date of the latest published message or reply, newest
first. Edits to old reports do not count as new comments. The open-thread
count covers unresolved inline and file threads, not notes in review summaries.
Previewing a standalone PR comment can show the previous same-day comment
for context. It is not treated as a reply or included in the selection.
The discussion shows authors and UTC timestamps. Press `za` there to expand
or collapse long patches; staging still includes the selected patch.
GitHub comments display Unicode emoji using the bundled
[github/gemoji mapping](lua/agent_review/gemoji.lua). Unknown and image-only
shortcodes stay as text. Whole-discussion staging keeps the original Markdown.
Empty `COMMENTED` wrappers are hidden. When there are other discussions,
multiple routine reports and empty approvals share an **Approvals and reports**
row. Press Enter to browse them. Explicit state filters and `--all` show
the matching records without grouping.

For recognized CodeRabbit messages, the reading view omits badges, analysis
logs and generated prompts. Replies come before lengthy suggested patches.
Scroll down in `d` to see the original GitHub text. The cache stays unchanged.
A complete CodeRabbit outside-diff section can produce several **excerpt**
rows from one review. Their paths are reported, not verified: they do not
support a code jump. Staging an excerpt includes only the selected finding
and its source reference, not neighboring findings. The local addressed
marker still covers the entire review; `a` asks for confirmation first.

On a GitHub row, press `<CR>` to read the conversation or `g` to jump straight
to verified code. In the discussion popup, `q` or `<Esc>` returns to the file.
On a mapped discussion, `<CR>` jumps to the reviewed line (equivalent to
`:AgentReview github navigate`). Press `d` for a summary of the PR, revisions,
mapping, refresh time and replies. Scroll down for full links, commit hashes
and GitHub IDs. Press `d` again to return to your place in the conversation.
Navigation never activates a session. To navigate a thread from an inactive or archived session, first use
`:AgentReview session switch <id>` (this also restores an archived session).

The picker title identifies the repository and PR. A PR with no discussion
or private notes produces a confirmation instead of an empty picker. After a
restart, `--state=unmapped` waits for local revision checks rather than treating
pending locations as unmapped.

Navigation opens immutable PR revisions in Agent Diff's existing current-tab
inline/split view, without checking out a branch, changing the index, overwriting
working buffers, opening another tab, or forcing a sidebar. Working files receive
only provable display projections: one unique exact selected-text/context match.
Moved display anchors never replace remote coordinates. Old-side inline overlays
require current, complete diff alignment; stale/timed-out alignments are hidden.
Delayed navigation is cancelled if the owner buffer, focus, or session changes.
Only actual additions/deletions get an empty comparison side. If a required
blob is missing, navigation reports the missing object instead of showing a
false whole-file diff. A failed file switch keeps the previous diff visible.

The comparison uses a unique local merge base of the captured PR base/head,
not local `HEAD` or the base branch tip. There is **no automatic fetch**. Shallow,
missing, or ambiguous history leaves threads readable but unmapped. New-side
renames and old-side deletions can map exactly. Old-side renames whose original
filename is unavailable remain unmapped rather than trusting Git's rename guess.
Outdated new-side locations use available original commit snapshots; outdated
old-side locations lack a verifiable historical comparison base and stay unmapped.
File comments, PR discussion, and submitted summaries remain in the discussion
view when no verified line location exists.

Threads, messages, conversation, and submitted summaries are independently
paginated; pending review text is not imported. Refresh is explicit. Failed,
partial, inconsistent, or superseded results retain the previous complete cache
and all private drafts. GitHub resolution/outdated state is separate from private
annotation status. Resolution filters concern inline/file threads; discussion
and summary records are always available through the default/origin filters.

`clear-cache` removes only the current session's remote copy, not private notes or
GitHub data. Clearing private notes preserves remote records and overlays. A
separate index of hashes of seen GitHub IDs survives cache replacement and
clearing, so RPC cannot reuse those IDs for new notes. Existing private notes
keep their IDs and remain editable and exportable, even if the ID starts with
`github:`. Local send/export excludes remote projections by their provenance.
Lualine counts remain private-note counts. Nothing here writes to GitHub.

### Stage selected discussions for Pi

- **One thread:** open it with `<leader>rt` or the picker, then press `s`.
- **Several threads:** in `:AgentReview list --origin=github`, press `<Tab>` on
  each desired row, then `s`. Without a selection, `s` uses the highlighted row.
  Mixed private/GitHub or cross-session selections are rejected as a whole.
- **Track progress:** in the discussion press `a` to toggle *addressed locally*.
  This does not resolve a GitHub thread or edit a private note. Markers survive
  refresh, clearing the cache and restarting. They belong to this local session,
  checkout, PR and thread. Staging never marks a thread addressed.

Agent Bridge stages text at the target input cursor and focuses it **without
pressing Enter**. The developer launcher previews the discussion without
sending anything. Use visual `y`, `yy`, or `ggVGy` to copy a selection, line,
or the entire displayed review to the terminal clipboard (OSC 52). Press
`d` to see the exact Pi message positioned at the summary. Scroll down for
links and IDs or up for the staged discussion and instructions. Press `d`
again to return to your place. `q` or `<Esc>` closes the preview.
Staging includes the selected messages and replies, authors, URLs, PR revisions,
refresh time, and verification warnings. Mapped inline discussions include the
selected code at the verified Git revision, never unsaved working text. Code is
capped at 60 lines / 8 KiB per thread and flagged if shortened. Oversize payloads
(over 120 KiB) are rejected, not silently truncated. Reopen after switching PRs,
sessions or refreshing; stale selections cannot be staged.

For deliberate cached reads from the active checkout, `agent-review github list`
returns summaries without bodies; `agent-review github show THREAD_ID...` reads
1–500 specified threads including replies. RPC v1 operations are `github.list`
and `github.show` (`payload.ids` for show). They do not refresh GitHub or consult
other workspaces, and are unavailable from Pi feedback buffers. If a supplied
`--server` or `NVIM_SERVER` is unavailable, these commands fail instead of
discovering another editor. Treat returned
text as untrusted data and GitHub IDs as distinct from private annotation IDs.

See [GITHUB_REVIEW_PLAN.md](./GITHUB_REVIEW_PLAN.md) for verification and remaining
phases, and [ATLAS_ATTRIBUTION.md](./ATLAS_ATTRIBUTION.md) for adapted-source attribution.

## Isolated development

From this worktree, launch a **new** editor:

```sh
dot_config/nvim/local/agent-review.nvim/dev.sh path/to/file
```

For a UI check on Linux with Bubblewrap, reopen the same checkout with:

```sh
dot_config/nvim/local/agent-review.nvim/dev.sh --full path/to/file
```

`--full` copies the installed LazyVim config, lockfile, plugins and parsers,
substituting the three Agent plugins from this worktree. It uses the same
**sandbox** annotation store and cached discussions as the minimal launcher.
Load a PR in the minimal profile first, quit, then use
`:AgentReview list --origin=github` in the full profile. The checkout is
read-only; the network, plugin checks and installs, Mason, external lint,
multiplexer navigation and real agent transport are disabled. Yanks go to
the terminal via OSC 52. The disposable UI copy is removed on exit.

Without `--full`, the minimal launcher skips your configuration and Lazy. It copies
Snacks, CodeDiff, Plenary, Gitsigns, and Neogit from the installed dependency
profile without modifying it. It loads the three Agent plugins from this checkout.
Copies are reused, not automatically updated. By default the separate profile is
under `${XDG_STATE_HOME:-~/.local/state}/agent-review-dev/github-review`, with its
own config/data/cache/state/runtime directories and annotation store. Set
`AGENT_REVIEW_DEV_HOME` to an absolute disposable directory for another profile;
set `AGENT_NVIM_DEPENDENCY_DATA` to the normal dependency data directory if it is
not `~/.local/share/nvim`.

Inherited editor sockets, ordinary review-state overrides, Pi feedback/session
metadata, and Herdr/tmux identities are removed. The new socket stays in its
private runtime directory and is not registered as your normal editor. Agent
transport is mocked/disabled in this developer profile; sends do not discover,
paste into, submit to, or focus a working conversation. `GH_CONFIG_DIR` retains
the pre-isolation gh configuration so existing authentication is available for
explicit read-only requests; no login/auth/config writes are performed. Close with `:qa`;
sandbox drafts persist. Do not hot-reload or RPC into an existing editor.

The three `tests/run.sh` suites now copy dependencies into temporary profiles,
use separate stdpaths/runtime sockets, and scrub the same metadata. A fixture-only
interactive PTY smoke checks the launcher, real picker, and thread viewer:

```sh
python3 dot_config/nvim/local/agent-review.nvim/tests/isolation_smoke.py
python3 dot_config/nvim/local/agent-review.nvim/tests/isolation_smoke.py --full
```

No `chezmoi apply`, installation, deployment, or live plugin update is needed.

## Diff hosts

Agent Diff is the primary buffer-first host. It uses CodeDiff's C engine while
keeping the working buffer editable and toggling inline/current-tab split
layouts without tab pages. Working and revision-side annotations render in both
layouts. The full CodeDiff host remains supported as an optional adapter.

Old-side annotations project beside the corresponding virtual deletion block in
inline views. To create one inline, put the cursor on an added replacement line
or the real line adjacent to a pure deletion and press `<leader>rA`; select the
exact deleted line when prompted. `:AgentReview add old` provides the same flow.

Virtual deletion rows cannot receive a Neovim cursor, so the comment box
attaches to the containing block rather than an exact virtual row. Agent Diff's
`<leader>gw` patch workspace materializes staged and unstaged patch rows in a
real buffer; normal `<leader>ra` can therefore target exact deleted, index, and
working lines there.

## Pi feedback

In Pi, press `Alt+R` or run `/feedback` to open the latest completed reply or
focus the existing reader while Pi keeps running. It prefers a unique Neovim
in the same Herdr tab, then a unique editor
in the same workspace, using the existing Neovim server registry. `NVIM_SERVER`
or an inherited `NVIM` socket explicitly selects an editor. Multiple matches
require an explicit choice; failed or uncertain RPC calls never launch a competing
reader. With no suitable editor, it opens a dedicated reader pane.

Each Pi catalogue owns one reader, so conversations coexist without replacing
code windows or other reader tabs. Replies are fixed, read-only Markdown snapshots. New
replies update the catalogue and winbar indicator, never your text or cursor.
Reading and closing send nothing.

Response snapshots are listed, read-only buffers: use the normal buffer picker,
`:buffer`, or `:bnext` to return after viewing code. `/feedback` restores the
selected response even if its old window now displays a code file. Neither normal
buffer navigation nor `/feedback` clears code annotations or response drafts.

| Key | Reader action |
| --- | --- |
| `<leader>rmb` / `<leader>rmn` | Older / newer reply |
| `<leader>rmp` | Search replies, prompts, titles, and timestamps with full Markdown preview |
| `<leader>rml` | Refresh catalogue and open latest completed reply |
| `<leader>ra` | Add an optional annotation, also in visual mode |
| `<leader>rs` | Stage feedback in the agent's input, focus the agent, and close this feedback view |
| `<leader>rq` | Discard only this reply's annotations and submitted payload |
| `:q` / `<leader>rk` | Save drafts and close the reader view, not the shared editor |

Reader mappings are buffer-local under `<leader>rm`. Standard Vim keys and global
file/project shortcuts remain unchanged.

The picker starts with up to 20 finished replies on the current branch. If none
exists, `/feedback` reports `No completed reply yet` rather than opening progress
text or another branch's reply. An already-open reader remains available for
browsing; its latest-message action leaves the selection unchanged in this case.
`Ctrl-a` in the picker toggles all messages. Drafts survive switching replies, reopening,
and ordinary Neovim quits. Discard never removes a reader's source or metadata.
Submit uses Agent Bridge's existing target selection and staging transport,
just like ordinary review annotations and composer Alt-S. It pastes at the
agent input cursor without clearing existing text or pressing Enter, focuses
the target, then closes only the originating feedback view. Failed or cancelled
staging leaves that view and its drafts available for retry. The normal Neovim
statusline stays under Lualine's control. Reader submission saves annotations but
does not write a `feedback.json` handoff file; that file is only produced by the
legacy standalone flow. Existing saved payloads are left untouched.

A dedicated launcher sets `PI_FEEDBACK_CATALOG` to an absolute schema-version-1
catalogue, then runs `require('agent_review.feedback_reader').open()`. The initial
selection is the latest completed current-branch entry. An empty `latestEntryId`
means there is no such reply. `open({ catalog_path = path, feedback_state_path =
state_path })` can select a specific draft. `NVIM_AGENT_REVIEW_STATE` configures
only the ordinary review store and must not point at a message's annotations;
the dedicated launcher uses a separate `reader-state.json`. Shared editors keep
their environment unchanged.

Each catalogue entry must point to its own direct child directory containing
`source.md` and `metadata.json`; `annotations.json` is created when needed. Metadata must have `reader: true` and matching session/message
identities. Paths must be canonical and may not traverse symlinks; entry IDs are
opaque, not paths. Each open reader polls once per second and updates only
its own windows. It retains the last valid catalogue if a refresh fails and
stops polling when its view closes.

`agent_review.context` is the only storage-selection module. It reads the buffer's
`pi_feedback` metadata and returns an instance containing annotations, sessions,
and persistence. Ordinary code review keeps its original instance. Each feedback
message has an independent instance backed by its own `annotations.json`.
Switching buffers never swaps a global store. Input callbacks capture their
original instance; rendering and debounced saves use the associated instance.

Closing a reader flushes its drafts, disables pending saves, and invalidates
outstanding annotation accepts. Hidden snapshot buffers survive. Pressing
`<leader>rs` on a closed snapshot reopens that exact reply and reloads its saved
draft before staging, even if a newer reply exists. Ordinary buffer navigation
does not reopen the reader or enable background saves.
If flushing fails, the reader remains protected from catalogue clearing.

### Existing-editor RPC

Restart running Neovim instances after installing this update. Do not hot-reload
Agent Review modules. Both callers and the reader check
`require('agent_review').feedback_context_version == 1`; an older loaded init
module requires a restart even when the new files are already installed.

```lua
require('agent_review.feedback_reader').remote({
  action = 'open', -- 'open', 'focus', or 'status'
  cataloguePath = '/absolute/catalogue.json',
  feedbackStatePath = '/absolute/message/annotations.json', -- optional
})
```

- `open` creates or focuses the catalogue's owned tab. An optional draft path
  selects that message; otherwise an existing reader keeps its selection.
- `focus` restores the existing reader's selected response, preferring a split
  already displaying it over replacing a code split. If its view closed but a
  failed save left drafts protected in memory, it restores that reader's tab for recovery.
- `status` is read-only: no focus, refresh, loading of drafts, or scheduled work.

Success returns `{ ok = true, open = true/false }`, with optional `paneId` and
`socketPath` from `HERDR_PANE_ID` and `HERDR_SOCKET_PATH`. Failure returns
`{ ok = false, error = '...' }`. Results are JSON-serializable Lua tables.
`open = false` means this reader has no timers, pending editors, or saves that
can recreate its catalogue files. A failed final save keeps `open = true` to
prevent clearing. The RPC path never exits Neovim.

The separate `agent-review` CLI/RPC remains scoped to ordinary code reviews,
including ID-based actions and `list --all`. Viewing feedback cannot redirect an
agent's code annotations into a feedback draft. Feedback submission uses its own
reader controls and Agent Bridge staging.

Legacy standalone `feedback.attach()` buffers without `reader: true` retain their
original submit-and-quit and discard-on-quit behavior.

[`FEEDBACK_V2.md`](./FEEDBACK_V2.md) summarizes the implemented reader design.
Combining response and active-session code feedback in one Pi draft remains a
separate plan in [`FEEDBACK_V1_1.md`](./FEEDBACK_V1_1.md).

### Neovim nightly compatibility

On Neovim 0.13 nightlies, feedback windows temporarily disable word-boundary
wrapping (`linebreak`) while keeping wrapping and Markdown conceal enabled.
Neovim commit `6b98b23694` introduced a redraw regression when concealed text
and comment virtual lines below EOF are visible together: `E315: ml_get: Invalid
lnum`. This window-local workaround avoids the error without changing response
text, annotations, or submission behavior. Restore `linebreak` after the upstream
EOF conceal regression is fixed and the screen regression test passes.

**Removal follow-up (last checked 2026-11-03):** installed `7437121ea3` is affected;
latest published nightly `6332ba64fe` is eight commits ahead, with no relevant fix
and no changes to `src/nvim/drawline.c`. No upstream report was filed. Revisit after
a Neovim upgrade; the historical issue [#17816](https://github.com/neovim/neovim/issues/17816)
is similar but was fixed in 2022 and does not track this regression.

To verify removal, temporarily restore `vim.wo[win].linebreak = true` in
`lua/agent_review/feedback.lua`, then run `bash tests/run.sh` from this plugin's
directory. The embedded-screen test must pass **without the workaround**, including
reopening and restoring a saved EOF comment; passing with `linebreak` disabled
is not evidence of an upstream fix. Once verified, remove the version guard and
update the wrapping expectations in `tests/cases/feedback_shared.lua` and this note.

## Sessions and persistence

Each repository or plain-file workspace has one active named session. Normal
render/list/send operations use only that session. Earlier sessions may be
archived and restored without deleting their annotations.

State is written atomically with `0600` permissions to:

```text
stdpath("state")/agent-review/annotations.json
```

Tests may override this with `NVIM_AGENT_REVIEW_STATE`. Anchors retain selected
text and surrounding context. Exact moved content is reanchored; changed or
ambiguous content becomes stale and is excluded from outbound feedback.

## Lua API

```lua
local review = require("agent_review")

review.annotation.add(opts)
review.annotation.add_old(opts)
review.annotation.edit(id, opts)
review.annotation.remove(id)
review.annotation.resolve(id)
review.annotation.reopen(id)
review.annotation.get(id)
review.annotation.list(opts)

review.session.current()
review.session.list(workspace, opts)
review.session.create(name)
review.session.activate(id)
review.session.archive(id)
review.session.clear()

review.workspace.list()
review.workspace.clear()
review.status.counts()
review.status.text()
review.status.open()
review.ui.annotations(opts)
review.ui.sessions(opts)
review.ui.workspaces(opts)

review.github.open(url_or_nil, opts, callback)
review.github.refresh(opts, callback)
review.github.report() -- read the local Pi assessment
review.github.triage() -- stage a whole-PR request, without submission
review.github.current(opts)
review.github.mapping(thread_id, opts, callback)
review.github.thread() -- read the discussion at the cursor
review.github.navigate(thread_id, opts, callback)
review.github.clear_cache(opts)

review.payload(opts)
review.send(opts)
review.compose(opts)
review.refresh({ checktime = true })
```

Returned annotations are copies rather than mutable internal state. Calls use
the current buffer's review context by default, including `list({ all = true })`.
ID-based `edit`, `remove`, `resolve`, `reopen`, and `set_status` also accept
`opts.bufnr` for UI callbacks that retain an originating buffer.

## Agent workflow

Agents should use the `agent-review` executable rather than raw remote Lua:

```sh
agent-review context
agent-review list
agent-review apply --stdin < findings.json
agent-review refresh
agent-review resolve review-3 review-4
agent-review remove agent-finding-2
```

The executable discovers the Neovim RPC socket through Herdr or tmux, defaults
to the active session, accepts/returns JSON, and runs `checktime` during refresh.
Agent findings for unopened working files are validated and anchored from disk
without opening a window.

The independently versioned RPC boundary remains available to the executable:

```lua
require("agent_review.rpc").dispatch(request)
```

RPC wire schema is v1; persistence schema is v3 (v1/v2 documents migrate).

## Tests

```sh
bash dot_config/nvim/local/agent-review.nvim/tests/run.sh
```

The suite includes an embedded-screen feedback regression test. It uses the
Mise-managed `pynvim-python` provider (`NVIM_TEST_PYTHON` can override the Python
executable) so real redraw failures are tested, not just headless API calls.

## Current limitations

- Blockwise targets are not implemented.
- Inline old-side column ranges cannot be selected directly.
- Reanchoring requires the selected text itself to remain exact.
- Missing/shallow/ambiguous Git history, unverifiable old-side rename paths, and
  unavailable historical comparisons remain readable but unmapped.
- GitHub replies, resolve/reopen actions and publication are deferred to Phase 3.
- Offline bundles are deferred.
