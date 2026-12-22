local fixtures = dofile(vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/tests/github_fixture.lua")
local client = require("agent_review.github").new({ runner = fixtures.runner(fixtures.load()) })
local snapshot, err
client.load("https://github.com/example/project/pull/7", {}, function(result, failure)
  snapshot, err = result, failure
end)
assert(vim.wait(2000, function() return snapshot ~= nil or err ~= nil end, 10))
assert(snapshot, err)

local root = assert(vim.env.AGENT_REVIEW_TEST_TMP)
local function checkout(name)
  local path = root .. "/" .. name
  vim.fn.mkdir(path .. "/.git", "p")
  vim.fn.writefile({ "one", "two", "three" }, path .. "/sample.lua")
  return path
end
snapshot.root = checkout("first")
local other_root = checkout("second")
snapshot.comparison = { base_oid = string.rep("d", 40), head_oid = snapshot.pr.head_oid }
vim.cmd("edit " .. vim.fn.fnameescape(snapshot.root .. "/sample.lua"))
local owner, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
local rpc = require("agent_review.rpc")
local store = require("agent_review.context").ordinary()
local state, sessions = store.state, store.sessions
local function read(operation, payload)
  local system = vim.system
  vim.system = function() error("cache reads must not run gh or prepare local mappings") end
  local unsubscribe = state.on_change(function() error("RPC read changed review state") end)
  local response = rpc.dispatch({ operation = operation, payload = payload })
  unsubscribe()
  vim.system = system
  return response
end
local function list() return read("github.list", { schemaVersion = 1 }) end
local function show(...) return read("github.show", { schemaVersion = 1, ids = { ... } }) end
local function rejected(response)
  assert(response.ok == false and response.error and not response.threads and not response.pr, vim.inspect(response))
end
rejected(list())
local note = assert(require("agent_review").annotation.add({ body = "private note" }))
local session = assert(sessions.current())
rejected(show("THREAD_1"))
state.set_github_snapshot(session.id, snapshot)
assert(state.set_github_addressed(session.id, "THREAD_1", true))

local summary = list()
assert(summary.ok and summary.schemaVersion == 1 and summary.origin == "github" and summary.cached)
assert(summary.sessionId == session.id and summary.root == snapshot.root and summary.completedAt == snapshot.completed_at)
assert(summary.pr.url == snapshot.pr.url and summary.pr.repositoryId == "REPO_1")
assert(summary.pr.baseOid == snapshot.pr.base_oid and summary.pr.headOid == snapshot.pr.head_oid)
assert(summary.comparison.baseOid == snapshot.comparison.base_oid and #summary.threads == 4)
local first, second = summary.threads[1], summary.threads[2]
assert(first.id == "THREAD_1" and first.kind == "inline" and first.messageCount == 2)
assert(first.author.login == "reviewer" and first.url == snapshot.threads[1].url)
assert(first.location.path == "sample.lua" and first.location.side == "new" and first.location.startLine == 2
  and first.location.line == 3 and first.location.originalLine == 3)
assert(first.addressed == true and first.resolved == false and first.outdated == false)
assert(second.kind == "file" and second.resolved and second.outdated and second.addressed == false)
assert(second.author.login == "[deleted]" and not second.location.line)
assert(summary.threads[3].kind == "discussion" and not summary.threads[3].location)
assert(summary.threads[4].reviewState == "CHANGES_REQUESTED")
local compact = vim.json.encode(summary)
assert(not compact:find('"messages"') and not compact:find('"body"') and not compact:find("private note"))

local result = show("REVIEW_1", "THREAD_1")
assert(result.ok and result.schemaVersion == 1 and #result.threads == 2)
assert(result.threads[1].id == "REVIEW_1" and result.threads[1].messages[1].body == "Please address the error handling.")
local thread = result.threads[2]
assert(thread.id == first.id and thread.addressed and #thread.messages == 2)
local message, reply = thread.messages[1], thread.messages[2]
assert(message.id == "COMMENT_1" and message.author.login == "reviewer" and message.createdAt == "2026-10-01T10:00:00Z")
assert(message.commit == summary.pr.headOid and message.originalCommit == string.rep("c", 40))
assert(reply.replyTo == message.id and reply.author.kind == "Bot" and reply.reviewId == "REVIEW_2")
assert(reply.url == snapshot.threads[1].messages[2].url and reply.body == "Agreed. $(touch /tmp/do-not-execute)")
local encoded = vim.json.encode(result)
assert(not encoded:find("draft") and not encoded:find("Thanks for looking!") and not encoded:find("private note"))
first.author.login, thread.location.line, reply.author.login = "changed", 42, "changed"
assert(vim.deep_equal(snapshot, state.github_snapshot(session.id)), "wire results must not alias cached records")
local private = read("list", { all = true })
assert(#private.comments == 1 and private.comments[1].id == note.id and not private.threads)
assert(not vim.json.encode(read("context")):find("PR_1"))

for _, payload in ipairs({ false, vim.NIL, { schemaVersion = 2 }, { all = true }, { ids = {} }, { sessionId = session.id } }) do
  rejected(read("github.list", payload))
end
for _, payload in ipairs({ vim.NIL, {}, { schemaVersion = 1 }, { ids = {} }, { ids = "THREAD_1" }, { ids = { foo = true } },
  { ids = { "THREAD_1" }, all = true }, { ids = { "THREAD_1" }, sessionId = session.id } }) do
  rejected(read("github.show", payload))
end
rejected(rpc.dispatch({ operation = "github.list", sessionId = session.id }))
rejected(rpc.dispatch({ operation = "github.list", schemaVersion = 2 }))
for _, invalid in ipairs({ 1, false, vim.NIL, "", "\n", "--all", "THREAD_1", "THREAD_1\nTHREAD_2", "COMMENT_2", note.id, "missing" }) do
  local response = show("THREAD_1", invalid)
  rejected(response)
  assert(response.index == 2 and response.field == "ids")
end
local oversized = read("github.show", { ids = vim.fn.range(1, 501) })
rejected(oversized)
assert(oversized.field == "ids" and not oversized.index)
rejected(read("github.resolve", { ids = { "THREAD_1" } }))

-- No fallback to another visible code window, even in this checkout.
vim.cmd("split")
vim.cmd("enew")
rejected(list())
vim.cmd("close")
vim.b.pi_feedback = { feedbackDirectory = root .. "/feedback" }
rejected(list())
rejected(show("THREAD_1"))
vim.b.pi_feedback = nil

-- The same PR/thread IDs may be cached in multiple sessions and checkouts.
local viewer = require("agent_review.github_review").view(snapshot, snapshot.threads[1], { session_id = session.id })
assert(list().sessionId == session.id and show("THREAD_1").threads[1].addressed)
vim.b[buf].pi_feedback = { feedbackDirectory = root .. "/feedback" }
rejected(list())
vim.b[buf].pi_feedback = nil
local other_buf = vim.fn.bufadd(other_root .. "/sample.lua")
vim.fn.bufload(other_buf)
local other = assert(sessions.create({ workspace = "root:" .. other_root, root = other_root }))
local replacement = vim.deepcopy(snapshot)
replacement.root = other_root
replacement.threads[1].messages[1].body = "other checkout"
state.set_github_snapshot(other.id, replacement)
vim.api.nvim_win_set_buf(owner, other_buf)
rejected(show("THREAD_1"))
vim.api.nvim_win_set_buf(owner, buf)
state.set_github_snapshot(session.id, replacement)
rejected(list())
replacement.root = snapshot.root
replacement.pr.head_oid = string.rep("f", 40)
state.set_github_snapshot(session.id, replacement)
rejected(show("THREAD_1"))
replacement.pr, replacement.threads = snapshot.pr, {}
replacement.comparison = { unavailable_reason = "Missing merge base" }
state.set_github_snapshot(session.id, replacement)
rejected(list()) -- viewer's thread vanished during a comments-only refresh
state.set_github_snapshot(session.id, snapshot)
local newer = assert(sessions.create({ workspace = session.workspace, root = session.root }))
state.set_github_snapshot(newer.id, snapshot)
rejected(list())
rejected(show("THREAD_1"))
assert(vim.api.nvim_get_current_buf() == viewer)
vim.api.nvim_win_close(0, true)
assert(list().sessionId == newer.id and not show("THREAD_1").threads[1].addressed)
assert(sessions.archive(newer.id))
rejected(list()) -- do not auto-activate a different session on a read
assert(sessions.activate(session.id))
assert(show("THREAD_1").threads[1].addressed)
state.set_github_snapshot(session.id, replacement)
local empty = list()
assert(empty.ok and vim.json.encode(empty.threads) == "[]" and empty.comparison.unavailableReason == "Missing merge base")
