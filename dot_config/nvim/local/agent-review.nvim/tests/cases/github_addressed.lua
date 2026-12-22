vim.cmd("edit " .. vim.fn.fnameescape(vim.env.AGENT_REVIEW_TEST_FILE))
local contexts = require("agent_review.context")
local review = require("agent_review")
local store = contexts.ordinary()
local state, persistence = store.state, store.persistence
local session = assert(review.session.create("Local progress"))
local id = session.id
local note = assert(review.annotation.add({ body = "private draft" }))
local path = assert(vim.env.NVIM_AGENT_REVIEW_STATE)
local function read(file) return table.concat(vim.fn.readfile(file or path), "\n") end
local function save()
  assert(persistence.save_now())
  return vim.json.decode(read())
end
local function restore(document)
  vim.fn.writefile({ vim.json.encode(document) }, path, "b")
  assert(persistence.load())
end
local snapshot = { root = session.root, completed_at = "2026-01-01T00:00:00Z", pr = {
  hostname = "github.com", repository = "example/project", repository_id = "RID", id = "PR_ID",
  number = 7, title = "Progress", url = "https://github.com/example/project/pull/7", base_oid = "base", head_oid = "head",
}, threads = {
  { id = "THREAD_1", kind = "inline", resolved = false, outdated = true,
    messages = { { id = "COMMENT_1", body = "Published comment", author = { login = "author", kind = "User" } } } },
  { id = "THREAD_2", kind = "file", resolved = true,
    messages = { { id = "COMMENT_2", body = "Other comment", author = { login = "author", kind = "User" } } } },
} }
local function rejected(session_id, thread_id, value)
  local ok, err = state.set_github_addressed(session_id, thread_id, value)
  assert(ok == false and type(err) == "string" and err ~= "")
end
rejected(id, "THREAD_1", true)
state.set_github_snapshot(id, snapshot)
local prior = save()
assert(prior.schemaVersion == 3 and prior.githubAddressed == nil)
local changes = 0
local unsubscribe = state.on_change(function() changes = changes + 1 end)
assert(state.github_addressed(id, "THREAD_1") == false and state.github_addressed(id, "THREAD_2") == false)
rejected(id, "COMMENT_1", true)
rejected(id, "THREAD_1", "true")
rejected("unknown", "THREAD_1", true)
assert(state.set_github_addressed(id, "THREAD_1", true))
assert(state.set_github_addressed(id, "THREAD_1", true))
assert(changes == 1, "only actual changes should trigger persistence")
unsubscribe()
assert(state.github_addressed(id, "THREAD_1") and not state.github_addressed(id, "THREAD_2"))
local marked = save()
assert(vim.deep_equal(prior.githubSnapshots, marked.githubSnapshots) and vim.deep_equal(prior.annotations, marked.annotations))
assert(vim.deep_equal(snapshot, state.github_snapshot(id)))

-- Earlier documents replace, never inherit, the previous in-memory markers.
for version = 1, 3 do
  local old = vim.deepcopy(prior)
  old.schemaVersion, old.githubIdHashes = version, nil
  if version < 3 then old.githubSnapshots = nil end
  if version == 1 then old.sessions, old.activeSessions, old.annotations[1].sessionId = nil, nil, nil end
  restore(old)
  assert(state.get(note.id).body == note.body)
  assert(save().githubAddressed == nil)
  restore(marked)
  assert(state.github_addressed(id, "THREAD_1"))
end

-- A changed head, new resolution or temporarily absent thread isn't a new PR.
local refreshed = vim.deepcopy(snapshot)
refreshed.pr.head_oid, refreshed.threads[1].resolved = "next", true
state.set_github_snapshot(id, refreshed)
assert(state.github_addressed(id, "THREAD_1"))
assert(state.set_github_addressed(id, "THREAD_1", false))
assert(state.github_snapshot(id).threads[1].resolved and save().githubAddressed == nil)
assert(state.set_github_addressed(id, "THREAD_1", true))
table.remove(refreshed.threads, 1)
state.set_github_snapshot(id, refreshed)
assert(not state.github_addressed(id, "THREAD_1"))
rejected(id, "THREAD_1", false)
for _, field in ipairs({ "hostname", "repository_id", "id" }) do
  local other = vim.deepcopy(snapshot)
  other.pr[field] = "other"
  state.set_github_snapshot(id, other)
  assert(not state.github_addressed(id, "THREAD_1"))
  assert(state.set_github_addressed(id, "THREAD_2", true))
  restore(save())
  assert(state.github_addressed(id, "THREAD_2"))
end
local elsewhere = vim.deepcopy(snapshot)
elsewhere.root = vim.env.AGENT_REVIEW_TEST_TMP .. "/other-checkout"
state.set_github_snapshot(id, elsewhere)
assert(not state.github_addressed(id, "THREAD_1"))
rejected(id, "THREAD_1", true)
state.set_github_snapshot(id, snapshot)
local second = assert(review.session.create("Same checkout"))
state.set_github_snapshot(second.id, snapshot)
assert(not state.github_addressed(second.id, "THREAD_1"))
assert(state.github_addressed(id, "THREAD_1") and not state.github_addressed(id, "THREAD_2"))
assert(review.session.activate(id))
state.set_github_snapshot(second.id, nil)
assert(review.github.clear_cache())
rejected(id, "THREAD_1", false)
local cleared = save()
assert(not read():find("THREAD_1", 1, true) and not read():find("Published comment", 1, true))
restore(prior)
restore(cleared)
assert(not state.github_addressed(id, "THREAD_1") and state.get(note.id).body == note.body)
state.set_github_snapshot(id, snapshot)
assert(review.session.clear() == 1)
state.clear()
assert(state.github_addressed(id, "THREAD_1"))

-- Isolation holds even if a feedback context reuses the same session ID.
local buf = vim.api.nvim_create_buf(false, true)
local directory = vim.env.AGENT_REVIEW_TEST_TMP .. "/feedback"
local feedback = assert(contexts.attach(buf, { feedbackDirectory = directory }))
assert(feedback.sessions.create({ id = id, workspace = session.workspace, root = session.root }))
feedback.state.set_github_snapshot(id, snapshot)
assert(not feedback.state.github_addressed(id, "THREAD_1"))
assert(not feedback.state.set_github_addressed(id, "THREAD_1", true))
feedback.state.set_github_snapshot(id, nil)
local draft = directory .. "/annotations.json"
assert(feedback.persistence.save_now())
local original = read(draft)
assert(vim.json.decode(original).githubAddressed == nil)
vim.fn.writefile({ vim.json.encode(marked) }, draft, "b")
assert(not feedback.persistence.load() and not feedback.persistence.save_now())
assert(not feedback.state.github_addressed(id, "THREAD_1"))
vim.fn.writefile({ original }, draft, "b")
assert(feedback.persistence.load() and contexts.release(feedback))
assert(state.github_addressed(id, "THREAD_1"))

-- Bad metadata leaves both private data and the last good marker set intact.
restore(marked)
local digest = next(marked.githubAddressed[id])
for _, invalid in ipairs({ vim.NIL, false, {}, { unknown = { [digest] = true } },
    { [id] = { bad = true } }, { [id] = { [digest] = false } }, { [id] = {} } }) do
  local corrupt = vim.deepcopy(marked)
  corrupt.githubAddressed = invalid
  local contents = vim.json.encode(corrupt)
  vim.fn.writefile({ contents }, path, "b")
  assert(not persistence.load())
  rejected(id, "THREAD_1", false)
  assert(state.github_addressed(id, "THREAD_1") and state.get(note.id).body == note.body)
  assert(not persistence.save_now() and read() == contents)
end
restore(marked)
assert(state.set_github_addressed(id, "THREAD_1", false))
assert(save().githubAddressed == nil)
