local fixtures = dofile(vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/tests/github_fixture.lua")
local root = assert(vim.env.AGENT_REVIEW_TEST_TMP)
vim.fn.mkdir(root, "p")
local function git(...)
  local result = vim.system({ "git", "-C", root, ... }, { text = true }):wait()
  assert(result.code == 0, result.stderr)
  return vim.trim(result.stdout)
end
git("init", "-q")
git("config", "user.name", "Test")
git("config", "user.email", "test@example.com")
local file = root .. "/sample.lua"
vim.fn.writefile({ "first", "old", "last" }, file)
git("add", "."); git("commit", "-qm", "base")
local base = git("rev-parse", "HEAD")
vim.fn.writefile({ "first", "new", "last" }, file)
git("commit", "-qam", "head")
local head = git("rev-parse", "HEAD")
vim.cmd("edit " .. vim.fn.fnameescape(file))
local review = require("agent_review")
local picker, notifications = nil, {}
package.loaded.snacks = { picker = function(opts) picker = opts end }
local notify = vim.notify
vim.notify = function(text) notifications[#notifications + 1] = text end
local function load(data)
  local pr = data.ReviewPR[1].data.repository.pullRequest
  pr.baseRefOid, pr.headRefOid = base, head
  local ready
  review.github.open(pr.url, { runner = fixtures.runner(data) }, function(ok, err) assert(ok, err); ready = true end)
  assert(vim.wait(3000, function() return ready end, 10))
end
local empty = fixtures.load()
for operation, field in pairs({ ReviewThreads = "reviewThreads", ReviewSummaries = "reviews", ReviewDiscussion = "comments" }) do
  empty[operation][1].data.repository.pullRequest[field] = { nodes = {}, totalCount = 0, pageInfo = { hasNextPage = false, endCursor = vim.NIL } }
end
load(empty)
local confirmation = table.concat(notifications, "\n")
assert(not picker and confirmation:find("example/project #7", 1, true) and confirmation:find("Preserve errors", 1, true)
  and confirmation:find(review.github.current().completed_at, 1, true) and confirmation:find("No published", 1, true), confirmation)
local data = fixtures.load()
local reviews = data.ReviewSummaries[1].data.repository.pullRequest.reviews
local function add_review(id, state, body)
  local node = vim.deepcopy(reviews.nodes[1])
  node.id, node.state, node.body = id, state, body
  reviews.nodes[#reviews.nodes + 1] = node
  reviews.totalCount = #reviews.nodes
end
add_review("REVIEW_2", "COMMENTED", "")
add_review("BLANK", "COMMENTED", " \t\r\n")
add_review("SUMMARY", "COMMENTED", "One more thing")
add_review("APPROVAL", "APPROVED", "")
add_review("CHANGES", "CHANGES_REQUESTED", "")
load(data)
assert(#review.github.current().threads == 9, "retain the complete published snapshot")
local visible = {}
for _, row in ipairs(picker.items) do visible[row.thread.id] = row.thread end
assert(#picker.items == 7 and not visible.REVIEW_2 and not visible.BLANK)
assert(visible.SUMMARY and visible.APPROVAL and visible.CHANGES)
assert(visible.THREAD_1.messages[2].review_id == "REVIEW_2", "keep the inline reply")
load(fixtures.load())
assert(picker and #picker.items == 4 and picker.title == "Review · example/project #7 · 1 open thread")
assert(type(picker.preview) == "function" and not picker.layout.preset, "use the user's picker layout")
local preview = setmetatable({}, { __index = function() return function() end end })
function preview:set_lines(lines) self.text = table.concat(lines, "\n") end
picker.preview({ item = picker.items[1], preview = preview })
assert(preview.text:find("Preserve errors", 1, true) and preview.text:find("Refreshed ", 1, true))
vim.cmd("AgentReview list --all --origin=github")
local label = vim.inspect(picker.format(picker.items[2]))
assert(label:find("resolved", 1, true) and label:find("example/project #7", 1, true))
assert(label:find(vim.fn.fnamemodify(root, ":~"), 1, true))
assert(not review.github.current({ session_id = "nonexistent" }), "invalid explicit session must not silently select the current PR")
local persistence = require("agent_review.persistence")
assert(persistence.save_now())
local function open_after_restart()
  picker = nil
  assert(persistence.reload())
  vim.cmd("AgentReview list --state=unmapped")
  assert(not picker, "mapping in progress is not evidence that a thread is unmapped")
end
open_after_restart()
assert(vim.wait(3000, function() return picker ~= nil end, 10))
assert(#picker.items == 3)
for _, item in ipairs(picker.items) do assert(item.thread.id ~= "THREAD_1") end
local mapped
review.github.mapping("THREAD_1", {}, function(result, err) assert(not err, err); mapped = result end)
assert(mapped and mapped.mapped)
local session_id = review.session.current().id
open_after_restart()
vim.cmd("enew")
assert(vim.wait(3000, function() return require("agent_review.github_review").maps(session_id) ~= nil end, 10))
assert(not picker, "a deferred picker must not steal focus from another buffer")
vim.notify = notify
