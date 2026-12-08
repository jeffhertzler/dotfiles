# Managed Herdr subagents

## Harness inheritance (Linux, Bash/Zsh)

New Tasks use Pi-Bolt when the actual parent executable is Pi-Bolt; stock Pi parents use stock Pi. Detection reads `--version` from `process.execPath`, with a five-second timeout and bounded output: native Bolt identifies its product, while Node/Bun identify their runtime. These metadata commands start no session/model request; Bolt exits before loading extensions. Detection is independent of PATH, so an absolute-path launch or a running older Bolt remains Bolt when PATH changes. Neither Bun alone, argv (which `--herdr-pi` can spoof), nor an inherited pane marker selects Bolt. The supported SDKs do not export a distinguishing `APP_NAME`. Unreadable or unrecognized runtime metadata blocks new child launches instead of guessing stock Pi, while saved Task tools remain available.

Every new child tab gets an explicit `PI_HERDR_HARNESS=pi-bolt` or `pi`, overriding inherited pane state. Herdr still owns `agent start --kind pi`, managed prompt delivery, and lifecycle checks. The managed `${XDG_CONFIG_HOME:-$HOME/.config}/shell/pi.sh`, sourced by `common.sh` in the destination interactive Bash/Zsh shell, routes `pi` according to that marker. Its Bolt branch supplies `--herdr-pi`; the extension does not add Bolt-only native arguments or launch a separate unmanaged process. Tools, provider/model, thinking, cwd, completion, attention, and wait guards are unchanged. This is not a Windows launch contract.

Deploy `pi.sh` and the `common.sh` sourcing change **before** this extension. A detected Bolt launch requires an executable `pi-bolt` on PATH and a readable managed routing file; missing prerequisites fail before Task artifacts or Herdr resources are created, never by falling back to stock Pi. Recovered Bolt Tasks have the same preflight. Presence alone cannot verify that an already-running shell loaded the new routing, so restart old shells after deploying it. Injected test clients do not require a real home-directory routing file.

The Task manifest persists `harness`, independently of the current parent. Interrupted Bolt Tasks still resume Bolt after a stock-parent restart, and stock Tasks still resume stock under a Bolt parent. Existing managed tabs keep their launch-time environment; reopened tabs receive the persisted explicit marker. Legacy manifests without `harness` represent stock-Pi Tasks. If such a Task's process is absent, recovery creates an explicitly stock-routed tab instead of trusting a potentially inherited marker, retaining its saved Agent conversation and Task identity. Any old tab stays intact: an absent agent does not establish that the terminal is idle or safe to close. An unavailable required Bolt binary leaves the Task interrupted and recoverable.

## Subagent Result retention

A Task's completion, Result delivery, and tab cleanup are separate events.

- `finish_task` saves the child's final Result.
- An active `subagent_wait` claims that Result. If the child finishes while the parent is busy, its Result stays pending in the extension instead of entering Pi's follow-up queue. A later `subagent_wait` collects it and suppresses automatic delivery.
- At the next `turn_end`, after all tools in that turn return, still-uncollected Results are appended together for the next model request. They do not wait for the parent’s entire run to finish or interrupt an executing tool. `agent_before_settle` catches completions arriving after the last turn boundary.
- An idle parent is automatically woken with an available Result, even if another child is still working. Explicit waiting is for synchronizing dependent work, not a requirement for automatic reporting. Pending Results survive reload and remain restricted to their owning conversation branch.
- Successful autonomous tabs close automatically. Interactive, failed, and cancelled tabs remain available for review.
- `subagent_wait` also retrieves saved terminal Results. It works after automatic delivery, explicit close, and parent reload or restart. Repeated retrieval does not enqueue another follow-up.
- `subagent_close` closes a terminal tab, not its Result. Closing an already-cleaned Task succeeds without contacting Herdr. An active Task must finish or be cancelled first.

Results report whether cleanup is automatic, required, or already complete. If automatic cleanup fails, a later wait reports that explicit cleanup is required.

A pending-result idle check also handles manual compaction, which can return idle without an agent-settled event. Aborted or failed runs keep pending Results without automatically restarting the parent; a later run, explicit wait, or session restoration can collect them. The idle check stops when no Results remain pending or the session shuts down.

## Storage and ownership

Private Task records live under `~/.pi/agent/subagents/<task-id>/`, or the equivalent `PI_CODING_AGENT_DIR`. The directory is mode 0700; the manifest and Result files are mode 0600.

Closing a tab removes the transient state file but retains `task.json` and the full `result.json`. Cleaned records do not appear in the active-task widget. Reports larger than 48 KiB are bounded in tool output, with a path to the full saved Result until it expires.

## Retention policy

The default retention window is **30 days**. Configure it in `~/.pi/agent/subagents/retention.json`, managed by `dot_pi/agent/subagents/retention.json`:

```json
{
  "retentionDays": 30
}
```

Use a positive whole number of days, or `0` to disable automatic artifact deletion. Invalid configuration skips cleanup with a warning rather than reverting to a destructive default. Changes take effect on the next sweep without reloading.

A Task becomes eligible only when it is terminal, its tab has been cleaned up, and its final report is confirmed in the **saved parent transcript on disk**. A queued follow-up or a `delivered` flag is not enough. The retention window begins when cleanup first observes these conditions, not at launch, first delivery, or file mtime.

Once eligible for the configured number of days, cleanup removes the full Result and its owned child conversation JSONL. It also requires those files to have been unmodified for that many days. Active, interrupted, uncollected, and still-open Tasks are protected. Parent and unrelated conversations are never deleted. If a former child's conversation is referenced as another Task's parent, it is protected too.

The small `task.json` receipt remains, including ownership, status, and expiry time. This lets `subagent_close` remain idempotent and distinguishes an expired Result from an unknown Task. `subagent_wait` then returns the report saved on the current parent branch with an expiry notice. For oversized Results, that saved report may be truncated; the full report is no longer available after expiry. If the parent report is unavailable, wait reports that explicitly and does not rerun the child.

Starting or settling a Pi session never runs a retention sweep. On the Arch workstation, chezmoi enables `pi-subagent-retention.timer`: once daily at 04:00 local time, with up to 15 minutes of jitter and catch-up after downtime, it starts a standalone Node process. No Pi session, Herdr tab, or model is involved. systemd runs only one instance of this service at a time and caps it at 512 MiB with no swap. The service uses the default agent store unless `PI_CODING_AGENT_DIR` is set in its environment. Other platforms can schedule the same CLI themselves (Node with native TypeScript support required).

- Check the schedule: `systemctl --user list-timers pi-subagent-retention.timer`. Check the last run: `journalctl --user -u pi-subagent-retention.service`.
- Preview outside Pi: `node ~/.pi/agent/extensions/herdr-subagent/prune.mjs --dry-run`. To apply now under the service's limits: `systemctl --user start pi-subagent-retention.service`.
- The explicit `/subagent-prune` (preview) and `/subagent-prune --apply` commands still work in Pi. A preview never starts retention clocks; an apply never forces young or protected Tasks to expire.

Older records gain their parent transcript location when that parent is resumed. They receive a fresh retention window when first confirmed eligible. Historical child transcripts whose Task records were deleted by the old extension are not swept because ownership cannot be verified safely. Missing or unverifiable parent history also prevents cleanup.

Task operations enforce the launching parent session and branch. A terminal wait can read the durable record even when the Task is no longer in the active in-memory map.

For pre-fix Tasks whose records were deleted, wait can recover a Result already present in a `subagent_result` message or successful `subagent_wait` result on the current branch. If neither the record nor that saved message exists, it reports that no saved Result is available. It does not rerun the child or infer completion from changed files.

## Regression coverage

Run from the dotfiles repository root:

```sh
tsx --test tests/herdr-subagent-harness.test.ts tests/herdr-subagent.test.ts tests/herdr-subagent-retention.test.ts tests/herdr-subagent-prune-cli.test.ts
```

Harness tests inject executable identities and temporary PATHs, exercising the production client's tab-env and managed-launch CLI path without starting real agents: stock/Bolt runtime metadata, argv spoofing, generic Bun, inherited/invalid markers, missing/mismatched PATH installations, unknown runtime identity, XDG routing, missing prerequisites, and existing/reopened/legacy tabs across parent restart.

The tests cover completion while the parent is busy followed by a late wait, automatic next-turn delivery and batching, no redelivery after subsequent retrieval or final settlement, pending Results across reload/branch changes/abort, idle wake-up while other children are still working, legacy queued-but-not-recorded delivery followed by restart, repeat retrieval, terminal close, concurrent automatic/explicit cleanup, branch and session ownership, cancelled Tasks, large reports, and recovery of pre-fix transcript Results. Retention tests use temporary stores and controlled timestamps to exercise expiry, preview, configuration, ownership checks, and protection of unrelated histories.

Canonical issue: [dotfiles #8](https://github.com/jeffhertzler/dotfiles/issues/8). The linked papercut IDs are reproduction history, not separate fixes.
