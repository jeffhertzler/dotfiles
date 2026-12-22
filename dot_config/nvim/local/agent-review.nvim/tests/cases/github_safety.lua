local fixtures = dofile(vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/tests/github_fixture.lua")
vim.cmd("edit " .. vim.fn.fnameescape(vim.env.AGENT_REVIEW_TEST_FILE))
local review, rpc = require("agent_review"), require("agent_review.rpc")
local note = assert(review.annotation.add({ body = "private unpublished draft" }))
local sent = false
require("agent_bridge.transport").send = function() sent = true; error("remote loading must not stage feedback") end
local read_commands = 0
local fixture_runner = fixtures.runner(fixtures.load())
local function runner(...)
  read_commands = read_commands + 1
  return fixture_runner(...)
end
local ready
review.github.open("https://github.com/example/project/pull/7", { runner = runner, picker = false }, function(ok, err) assert(ok, err); ready = true end)
assert(vim.wait(3000, function() return ready end, 10))
local before = read_commands
local snapshot = review.github.current()
local remote_ids = { "github:THREAD_1", snapshot.pr.id, snapshot.pr.repository_id, "REVIEW_2" }
for _, thread in ipairs(snapshot.threads) do
  remote_ids[#remote_ids + 1] = thread.id
  for _, message in ipairs(thread.messages) do remote_ids[#remote_ids + 1] = message.id end
end
for _, id in ipairs(remote_ids) do
  local response = rpc.resolve({ ids = { id } })
  assert(not response.ok and response.error:find("read-only", 1, true), "raw remote identities cannot become local actionable IDs")
  local created = rpc.apply({ comments = { { id = id, body = "cannot shadow remote identity",
    target = { file = vim.env.AGENT_REVIEW_TEST_FILE, startLine = 1, endLine = 1, side = "working" } } } })
  assert(not created.ok and created.error:find("reserved", 1, true), "cached raw remote IDs are also reserved")
end
for _, operation in ipairs({ "resolve", "remove", "update" }) do
  local response = rpc.dispatch({ operation = operation, payload = operation == "update"
    and { updates = { { id = "github:THREAD_1", body = "cannot edit remote text" } } } or { ids = { "github:THREAD_1" } } })
  assert(not response.ok and response.error:find("read-only", 1, true), "v1 RPC must explain remote mutation rejection")
end
local applied = rpc.apply({ comments = { { id = "github:THREAD_1", body = "cannot shadow a remote thread",
  target = { file = vim.env.AGENT_REVIEW_TEST_FILE, startLine = 1, endLine = 1, side = "working" } } } })
assert(not applied.ok and applied.error:find("reserved", 1, true), "remote identity namespace must not become a private annotation")
assert(not review.annotation.resolve("github:THREAD_1"))
assert(not review.annotation.edit("github:THREAD_1", { body = "cannot edit" }))
assert(not review.annotation.remove("github:THREAD_1"))
assert(review.annotation.edit(note.id, { body = "edited private draft" }))
assert(review.annotation.resolve(note.id))
assert(review.annotation.reopen(note.id))
assert(review.github.current().threads[1].resolved == false and review.github.current().threads[1].messages[1].body == "Please keep the original error.")
assert(not review.payload({ all = true, include_resolved = true, include_stale = true }):find("original error", 1, true))
local remote_projection = { id = "github:THREAD_1", author = { kind = "forge", name = "reviewer" },
  body = "remote text must stay out of local feedback", target = note.target, remote = { id = "THREAD_1" }, status = "open", freshness = "fresh" }
local exported = assert(require("agent_review.export").build({ review.annotation.get(note.id), remote_projection }, { include_resolved = true, include_stale = true }))
assert(not exported:find("remote text", 1, true) and not exported:find("github:THREAD_1", 1, true), "the export boundary must reject accidental remote projections")
assert(read_commands == before and not sent, "local actions must make zero GitHub requests and zero agent sends")
vim.cmd("AgentReview github clear-cache")
assert(review.github.current() == nil and review.annotation.get(note.id).body == "edited private draft")
assert(require("agent_review.persistence").save_now())
assert(require("agent_review.persistence").reload())
assert(review.github.current() == nil and review.annotation.get(note.id))
local stored = table.concat(vim.fn.readfile(vim.env.NVIM_AGENT_REVIEW_STATE), "\n")
assert(not stored:find("COMMENT_1", 1, true) and not stored:find("original error", 1, true))
for _, id in ipairs(remote_ids) do
  local created = rpc.apply({ comments = { { id = id, body = "cannot recycle cleared remote identity",
    target = { file = vim.env.AGENT_REVIEW_TEST_FILE, startLine = 1, side = "working" } } } })
  assert(not created.ok and created.error:find("reserved", 1, true), "clearing cache and reloading must not unreserve " .. id)
end
assert(#review.annotation.list() == 1 and read_commands == before and not sent)
