vim.cmd("edit " .. vim.fn.fnameescape(vim.env.AGENT_REVIEW_TEST_FILE))
local review = require("agent_review")
local contexts = require("agent_review.context")
local model = require("agent_review.github_report")
local store = contexts.ordinary()
local state, persistence = store.state, store.persistence
local session = assert(review.session.create("Pi report"))
local id = session.id
local note = assert(review.annotation.add({ body = "private draft" }))
local path = assert(vim.env.NVIM_AGENT_REVIEW_STATE)
local function read() return table.concat(vim.fn.readfile(path), "\n") end
local function restore(document)
  vim.fn.writefile({ vim.json.encode(document) }, path, "b")
  assert(persistence.load())
end
local function rejected(payload, session_id)
  local ok, err = model.save(session_id or id, payload)
  assert(ok == false and type(err) == "string" and err ~= "", vim.inspect(payload))
end
local function inspect() return assert(model.inspect(id)) end
local function message(number)
  return { id = "COMMENT_" .. number, body = "Comment " .. number, author = { login = "author", kind = "User" } }
end
local snapshot = { root = session.root, completed_at = "2026-01-01T00:00:00Z", pr = {
  hostname = "github.com", repository = "example/project", repository_id = "RID", id = "PR_ID",
  number = 7, title = "Progress", url = "https://github.com/example/project/pull/7", base_oid = "base", head_oid = "head",
}, threads = {
  { id = "A", kind = "inline", resolved = false, outdated = false, messages = { message(1), message(2) } },
  { id = "B", kind = "file", resolved = true, messages = { message(3) } },
} }
snapshot.threads[1].messages[2].reply_to = "COMMENT_1"
assert(not model.inspect(id))
state.set_github_snapshot(id, snapshot)
assert(persistence.save_now())
local prior = vim.json.decode(read())
assert(prior.schemaVersion == 3 and not prior.githubReports)
local initial = inspect()
assert(#initial.token == 64 and initial.token:match("^[0-9a-f]+$"))
assert(vim.deep_equal(initial, { token = initial.token, stale = false, changes = {}, revisionChanged = false }))
local payload = { schemaVersion = 1, token = initial.token, summary = "Pi summary", items = {
  { section = "attention", title = "Check", detail = "Read this", sources = { "A", "B" } },
  { section = "settled", title = "Done", detail = "Resolved", sources = { "B" } },
  { section = "other", title = "Note", detail = "FYI", sources = { "A" } },
} }
for _, patch in ipairs({ { schemaVersion = 2 }, { token = false }, { token = string.rep("0", 64) }, { generatedAt = "x" },
  { summary = "   " }, { summary = "two\nlines" }, { summary = string.rep("a", 2049) }, { items = vim.empty_dict() },
  { items = false }, { items = { vim.NIL } }, { items = { [2] = payload.items[1] } } }) do
  rejected(vim.tbl_extend("force", payload, patch))
end
for _, patch in ipairs({ { section = "unknown" }, { extra = 1 }, { title = "" }, { detail = "\0" }, { detail = "\194\155" },
  { title = "\27[31m" }, { sources = {} }, { sources = { "A", "A" } }, { sources = { "COMMENT_1" } },
  { sources = { note.id } }, { sources = { "A", "missing" } } }) do
  local invalid = vim.deepcopy(payload)
  invalid.items[2] = vim.tbl_extend("force", invalid.items[2], patch)
  rejected(invalid)
end
local oversized = vim.deepcopy(payload)
oversized.items = {}
for i = 1, 13 do
  oversized.items[i] = vim.tbl_extend("force", payload.items[1], { detail = string.rep("a", 4096) })
end
rejected(oversized)
assert(not inspect().report and not vim.json.decode(read()).githubReports)
assert(model.save(id, payload))
local saved = vim.json.decode(read()) -- no debounce or extra save_now
assert(saved.githubReports[id] and vim.deep_equal(saved.annotations, prior.annotations))
assert(vim.deep_equal(saved.githubSnapshots, prior.githubSnapshots) and not review.payload():find(payload.summary, 1, true))
local fresh = inspect()
assert(not fresh.stale and not fresh.revisionChanged and #fresh.changes == 0 and fresh.token == initial.token)
assert(fresh.report.generatedAt:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$"))
assert(vim.deep_equal(fresh.report, { summary = payload.summary, items = payload.items, generatedAt = fresh.report.generatedAt }))
local copy = inspect()
copy.report.items[1].title, payload.items[1].title = "mutated", "also mutated"
assert(vim.deep_equal(fresh, inspect()))
restore(prior)
assert(vim.deep_equal(initial, inspect()))
restore(saved)
assert(vim.deep_equal(fresh, inspect()))

-- Local-only changes and refresh ordering don't make the published report stale.
assert(state.set_github_addressed(id, "A", true))
local refreshed = vim.deepcopy(snapshot)
refreshed.completed_at, refreshed.comparison = "later", { base_oid = "merge base" }
refreshed.threads[1].permissions = { resolve = true }
refreshed.threads[1], refreshed.threads[2] = refreshed.threads[2], refreshed.threads[1]
state.set_github_snapshot(id, refreshed)
assert(vim.deep_equal(fresh, inspect()))
for _, change in ipairs({
  function(t) t.messages[1].body = "edited" end,
  function(t) t.messages[2].body = "edited" end,
  function(t) table.insert(t.messages, message(4)) end,
  function(t) t.resolved = true end,
  function(t) t.outdated = true end,
}) do
  refreshed = vim.deepcopy(snapshot)
  change(refreshed.threads[1])
  state.set_github_snapshot(id, refreshed)
  local status = inspect()
  assert(status.stale and not status.revisionChanged and status.token ~= initial.token)
  assert(vim.deep_equal(status.changes, { { id = "A", kind = "changed" } }))
  rejected(payload)
end
for _, field in ipairs({ "base_oid", "head_oid" }) do
  refreshed = vim.deepcopy(snapshot)
  refreshed.pr[field] = "next"
  state.set_github_snapshot(id, refreshed)
  assert(inspect().stale and inspect().revisionChanged and #inspect().changes == 0)
  rejected(payload)
end
refreshed.threads[2].id = "C"
state.set_github_snapshot(id, refreshed)
local stale = inspect()
assert(vim.deep_equal(stale.changes, { { id = "B", kind = "removed" }, { id = "C", kind = "new" } }))
assert(persistence.save_now() and persistence.load())
assert(vim.deep_equal(stale, inspect()), "removed sources must survive reload")
rejected(vim.tbl_extend("force", payload, { token = stale.token }))
local empty = { schemaVersion = 1, token = stale.token, summary = "Updated", items = {} }
local before = read()
local rename = vim.uv.fs_rename
vim.uv.fs_rename = function() return nil, "test failure" end
rejected(empty)
vim.uv.fs_rename = rename
assert(read() == before and vim.deep_equal(stale, inspect()), "failed replacement must roll back")
local save_now = persistence.save_now
persistence.save_now = function() error("test exception") end
rejected(empty)
persistence.save_now = save_now
assert(read() == before and vim.deep_equal(stale, inspect()))
assert(model.save(id, empty))
assert(persistence.load() and not inspect().stale and #inspect().report.items == 0)

restore(saved)
local second = assert(review.session.create("Same checkout"))
state.set_github_snapshot(second.id, snapshot)
local other = assert(model.inspect(second.id))
assert(not other.report and other.token ~= initial.token and not model.inspect(id))
rejected(payload, second.id)
rejected(payload)
assert(review.session.activate(id))
assert(vim.deep_equal(fresh, inspect()))
for _, field in ipairs({ "id", "repository_id", "hostname" }) do
  local switched = vim.deepcopy(snapshot)
  switched.pr[field] = "other"
  state.set_github_snapshot(id, switched)
  assert(not inspect().report and inspect().token ~= initial.token)
  rejected(payload)
  state.set_github_snapshot(id, snapshot)
  assert(not inspect().report)
  restore(saved)
end
state.set_github_snapshot(id, nil)
assert(not model.inspect(id) and persistence.save_now() and not vim.json.decode(read()).githubReports)
rejected(payload)
state.set_github_snapshot(id, snapshot)
assert(not inspect().report)
local quiet = vim.deepcopy(snapshot)
quiet.threads = {}
state.set_github_snapshot(id, quiet)
assert(model.save(id, vim.tbl_extend("force", empty, { token = inspect().token })))
assert(persistence.load() and not inspect().stale and #inspect().report.items == 0)

-- A malformed or transplanted report blocks overwrite, including through save().
restore(saved)
for _, corrupt in ipairs({
  function(doc) doc.schemaVersion = 2 end,
  function(doc) doc.githubReports = vim.NIL end,
  function(doc) doc.githubReports[id].threads.A = string.rep("1", 64) end,
  function(doc) doc.githubReports[id].report.items[1].sources = { "missing" } end,
  function(doc) doc.githubReports[id].report.generatedAt = "bad" end,
  function(doc) doc.githubSnapshots[id] = nil end,
  function(doc) doc.githubSnapshots[id].pr.id = "other" end,
  function(doc) doc.sessions[1].root, doc.githubSnapshots[id].root = "/other", "/other" end,
}) do
  local bad = vim.deepcopy(saved)
  corrupt(bad)
  local contents = vim.json.encode(bad)
  vim.fn.writefile({ contents }, path, "b")
  assert(not persistence.load() and not model.inspect(id))
  rejected(payload)
  assert(not persistence.save_now() and read() == contents and state.get(note.id).body == note.body)
end
restore(saved)
assert(vim.deep_equal(fresh, inspect()))
local buf = vim.api.nvim_create_buf(false, true)
local directory = vim.env.AGENT_REVIEW_TEST_TMP .. "/feedback"
local feedback = assert(contexts.attach(buf, { feedbackDirectory = directory }))
vim.api.nvim_buf_call(buf, function()
  assert(not model.inspect(id))
  rejected(payload)
end)
assert(feedback.persistence.save_now())
vim.fn.writefile({ vim.json.encode(saved) }, directory .. "/annotations.json", "b")
assert(not feedback.persistence.load() and not feedback.persistence.save_now())
assert(vim.deep_equal(fresh, inspect()))
