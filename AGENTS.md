## Tests

Run tests relevant to the changed component. Expand coverage when shared code
changes affect other components; run the full suite only for a concrete
repository-wide impact or an explicit request.

For TypeScript tests, use `tsx --test` with the relevant test file paths from the
repository root. The TSX loader resolves runtime dependencies used by the managed
Pi extensions; `bun test` and plain `node --test` do not exercise those tests
correctly.

## Agent skills

### Issue tracker

Issues live in this repo's GitHub Issues (`jeffhertzler/dotfiles`), accessed with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Triage labels

Use the default triage labels: `needs-triage`, `needs-info`, `ready-for-agent`, `ready-for-human`, and `wontfix`. See `docs/agents/triage-labels.md`.

### Domain docs

This is a single-context repo with `CONTEXT.md` and `docs/adr/` at the root. See `docs/agents/domain.md`.
