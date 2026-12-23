local root = assert(vim.env.AGENT_REVIEW_TEST_TMP)
vim.fn.mkdir(root .. "/.git", "p")
vim.fn.writefile({ "one", "two", "three" }, root .. "/sample.lua")
vim.cmd.edit(vim.fn.fnameescape(root .. "/sample.lua"))
local review = require("agent_review")
local fixture = dofile(vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/tests/github_fixture.lua")
local data = fixture.load()
local source = vim.api.nvim_get_current_buf()
local note = assert(review.annotation.add({ body = "private note" }))
local picker
package.loaded.snacks = { picker = function(opts) picker = opts end }
local function refresh()
  local done
  review.github.open("https://github.com/example/project/pull/7", { runner = fixture.runner(data) }, function(ok, err)
    assert(ok, err); done = true
  end)
  assert(vim.wait(3000, function() return done end, 10))
end
local function key(k) vim.api.nvim_feedkeys(vim.keycode(k), "mx", false) end
local function body() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n") end
local function rpc(operation, payload)
  return require("agent_review.rpc").dispatch({ operation = operation, payload = payload })
end
local sent, guard
require("agent_bridge").send = function(message, opts)
  assert(opts.context_kind == "github_triage" and opts.submit == false and opts.switch_to_target)
  sent, guard = message, opts.before_send
  assert(guard())
  return true
end
refresh()
assert(picker.actions.pi_triage and picker.actions.pi_report)
picker.actions.pi_triage({ close = function() end })
local initial = rpc("github.report")
assert(initial.ok and not initial.assessment.report and #initial.token == 64)
assert(sent:find(initial.token, 1, true) and sent:find(vim.v.servername, 1, true))
assert(not sent:find("private note") and not sent:find("original error") and not sent:find("Preserve errors"))
refresh()
local notify, warning = vim.notify, nil
vim.notify = function(msg) warning = msg end
assert(not guard(), "a changed snapshot must invalidate a pending paste")
vim.notify = notify
assert(warning:find("changed"))
vim.cmd("AgentReview github report")
assert(vim.b.agent_review_github.report and body():find("No Pi report yet"))
key("t")
assert(guard())
local buf = vim.api.nvim_get_current_buf()
local payload = { schemaVersion = 1, token = initial.token, summary = "One error path needs attention.", items = {
  { section = "settled", title = "Context", detail = "See both comments.", sources = { "DISCUSSION_1", "REVIEW_1" } },
  { section = "attention", title = "Keep the cause", detail = "Wrap the error.", sources = { "THREAD_1" } },
} }
assert(not rpc("github.report.save", { schemaVersion = 1 }).ok)
assert(not rpc("github.report", { all = true }).ok)
assert(not rpc("github.report.save", vim.tbl_extend("force", payload, { token = "wrong" })).ok)
assert(not rpc("github.report").assessment.report)

-- Run the real CLI against only this disposable test editor. Processing RPC
-- while we wait exercises the actual JSON wire format, not a mock dispatch.
local cli = vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/../../../../dot_local/bin/executable_agent-review"
local function call(args, input)
  local command = { "bash", cli, "--server", vim.v.servername, "github" }
  local result
  vim.system(vim.list_extend(command, args), { text = true, stdin = input }, function(r) result = r end)
  assert(vim.wait(4000, function() return result ~= nil end, 10), "CLI timed out")
  assert(result.code == 0, result.stderr .. result.stdout)
  return vim.json.decode(result.stdout)
end
assert(call({ "report" }).token == initial.token)
local published = call({ "show", "THREAD_1" })
assert(published.token == initial.token and #published.threads[1].messages == 2)
assert(call({ "report", "--stdin" }, vim.json.encode(payload)).ok)
assert(vim.wait(1000, function() return body():find("Keep the cause") end, 10))
assert(vim.api.nvim_get_current_buf() == buf and not vim.bo.modifiable)
assert(body():find("1 open thread") and body():find("Needs attention") < body():find("Settled"))
assert(not body():find("private note") and not review.payload({ all = true }):find("Keep the cause"))
assert(rpc("github.report").assessment.report.summary == payload.summary)
assert(not rpc("github.list").assessment and not rpc("github.show", { ids = { "THREAD_1" } }).assessment)
key("<CR>")
assert(vim.b.agent_review_github.thread_id == "THREAD_1" and body():find("Agreed."))
key("q")
assert(vim.api.nvim_get_current_buf() == source)
refresh()
assert(vim.b.agent_review_github.report and not body():find("Previous assessment"))
refresh()
assert(vim.b.agent_review_github.report, "refresh from the report must keep the original owner")
vim.fn.search("See both comments")
key("<CR>")
assert(picker.title == "Report sources" and #picker.items == 2)
for _, row in ipairs(picker.items) do assert(row.thread.id == "DISCUSSION_1" or row.thread.id == "REVIEW_1") end
local comments = data.ReviewDiscussion[1].data.repository.pullRequest.comments
local extra = vim.deepcopy(comments.nodes[1])
extra.id, extra.body, extra.createdAt = "NEW_REQUEST", "Please add a test.", "2026-12-23T11:00:00Z"
comments.nodes[2], comments.totalCount = extra, 2
refresh()
assert(body():find("Changed since Pi reviewed") and body():find("Previous assessment"))
assert(body():find(extra.body, 1, true) < body():find("Previous assessment"))
assert(not rpc("github.report.save", payload).ok, "stale report cannot overwrite the previous assessment")
key("<CR>")
assert(vim.b.agent_review_github.thread_id == extra.id and body():find(extra.body, 1, true))
key("q")
vim.cmd("AgentReview github report")
key("l")
assert(#picker.items == 5 and not picker.title:find("Report sources"))
assert(vim.api.nvim_get_current_buf() == source)
vim.b.pi_feedback = { feedbackDirectory = root .. "/feedback" }
assert(not rpc("github.report").ok and not rpc("github.report.save", payload).ok)
vim.b.pi_feedback = nil
assert(review.annotation.list({ all = true })[1].id == note.id)
