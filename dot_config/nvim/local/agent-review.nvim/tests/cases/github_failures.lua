local fixtures = dofile(vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/tests/github_fixture.lua")
local github = require("agent_review.github")
local url = "https://github.com/example/project/pull/7"
local function load(runner, requested_url)
  local finished, result, failure
  github.new({ runner = runner }).load(requested_url or url, {}, function(snapshot, err)
    finished, result, failure = true, snapshot, err
  end)
  assert(vim.wait(2000, function() return finished end, 10))
  return result, failure
end

-- A failure on the second message page must not produce a usable snapshot.
local result, err = load(fixtures.runner(fixtures.load(), { transform = function(operation, cursor)
  if operation == "ReviewMessages" and cursor then return { code = 1, stderr = "rate limit exceeded" } end
end }))
assert(not result and err:find("rate limit", 1, true))

local incomplete = fixtures.load()
incomplete.ReviewThreads[2].data.repository.pullRequest.reviewThreads.pageInfo.endCursor = vim.NIL
incomplete.ReviewThreads[2].data.repository.pullRequest.reviewThreads.pageInfo.hasNextPage = true
result, err = load(fixtures.runner(incomplete))
assert(not result and err:find("pagination", 1, true))

local partial = fixtures.load()
partial.ReviewDiscussion[1].errors = { { message = "permission denied" } }
result, err = load(fixtures.runner(partial))
assert(not result and err:find("partial data", 1, true))

result, err = load(fixtures.runner(fixtures.load(), { transform = function() return { code = 0, stdout = "null" } end }))
assert(not result and err:find("invalid or partial data", 1, true))

local count = fixtures.load()
count.ReviewMessages.THREAD_1[1].data.node.comments.totalCount = 100
count.ReviewMessages.THREAD_1[2].data.node.comments.totalCount = 100
result, err = load(fixtures.runner(count))
assert(not result and err:find("incomplete", 1, true))

local pr_reads = 0
result, err = load(fixtures.runner(fixtures.load(), { transform = function(operation, _, _, response)
  if operation == "ReviewPR" then
    pr_reads = pr_reads + 1
    if pr_reads == 2 then
      local document = vim.json.decode(response.stdout)
      document.data.repository.pullRequest.headRefOid = "dddddddddddddddddddddddddddddddddddddddd"
      response.stdout = vim.json.encode(document)
    end
  end
end }))
assert(not result and err:find("revisions changed", 1, true))

local changing = fixtures.load()
changing.ReviewThreads[1].data.repository.pullRequest.reviewThreads.totalCount = 100
result, err = load(fixtures.runner(changing))
assert(not result and err:find("changed", 1, true), "changed collection counts must retain the old complete snapshot")

local large = fixtures.load()
local first_page, second_page = large.ReviewMessages.THREAD_1[1].data.node.comments, large.ReviewMessages.THREAD_1[2].data.node.comments
first_page.nodes, first_page.totalCount = {}, 101
second_page.nodes, second_page.totalCount = {}, 101
for index = 1, 100 do
  first_page.nodes[index] = { id = "M" .. index, body = "message " .. index, author = { login = "reviewer" },
    pullRequestReview = { id = "R", state = "COMMENTED" } }
end
second_page.nodes[1] = { id = "M101", body = "message 101", author = { login = "reviewer" }, pullRequestReview = { id = "R", state = "COMMENTED" } }
result, err = load(fixtures.runner(large))
assert(result and #result.threads[1].messages == 101 and result.threads[1].messages[101].body == "message 101", err)

local drafts = fixtures.load()
for _, page in ipairs(drafts.ReviewMessages.THREAD_1) do
  for _, msg in ipairs(page.data.node.comments.nodes) do msg.pullRequestReview = { id = "PENDING_1", state = "PENDING" } end
end
result, err = load(fixtures.runner(drafts))
assert(result and #result.threads == 3 and result.threads[1].id == "THREAD_2", err)

local invisible = fixtures.load()
invisible.ReviewMessages.THREAD_1[1].data.node.comments.nodes[1].pullRequestReview = vim.NIL
result, err = load(fixtures.runner(invisible))
assert(not result and err:find("visibility", 1, true))

-- A deleted author, unavailable location/commits and an empty submitted body are valid.
local optional = fixtures.load()
local line = optional.ReviewThreads[1].data.repository.pullRequest.reviewThreads.nodes[1]
line.isOutdated, line.line, line.startLine, line.originalLine = true, vim.NIL, vim.NIL, vim.NIL
local comment = optional.ReviewMessages.THREAD_1[1].data.node.comments.nodes[1]
comment.author, comment.commit, comment.originalCommit = vim.NIL, vim.NIL, vim.NIL
local reviews = optional.ReviewSummaries[1].data.repository.pullRequest.reviews.nodes
reviews[1].id, reviews[1].state, reviews[1].body = "APPROVAL", "APPROVED", ""
reviews[1].submittedAt, reviews[2].submittedAt = "2026-10-01T10:01:00.123+00:00", nil
optional.ReviewMessages.THREAD_1[2].data.node.comments.nodes[1].pullRequestReview.state = "DISMISSED"
result, err = load(fixtures.runner(optional))
assert(result and result.threads[1].outdated and not result.threads[1].resolved, err)
assert(result.threads[1].messages[2].review_state == "DISMISSED")
assert(result.threads[4].review_state == "APPROVED" and result.threads[4].messages[1].body == "")

-- An incomplete refresh is not evidence that a thread was reopened or a review disappeared.
local review = require("agent_review")
vim.cmd("edit " .. vim.fn.fnameescape(vim.env.AGENT_REVIEW_TEST_FILE))
assert(review.session.create("Incomplete refresh"))
local draft = assert(review.annotation.add({ body = "keep my draft" }))
local function apply_fixture(fixture, open_url)
  local success, failure
  local opts = { runner = fixtures.runner(fixture), picker = false }
  local function done(ok, reason) success, failure = ok, reason end
  if open_url then review.github.open(open_url, opts, done) else review.github.refresh(opts, done) end
  assert(vim.wait(2000, function() return success ~= nil end, 10))
  return success, failure
end
assert(apply_fixture(fixtures.load(), url))
local before = review.github.current()
assert(before.threads[2].resolved and before.threads[2].outdated)
local function rejected(reason, mutate)
  local data = fixtures.load()
  data.ReviewPR[1].data.repository.pullRequest.title = "Must not replace the cached PR"
  local thread = data.ReviewThreads[2].data.repository.pullRequest.reviewThreads.nodes[1]
  local comments = data.ReviewMessages.THREAD_2[1].data.node.comments
  local summaries = data.ReviewSummaries[1].data.repository.pullRequest.reviews.nodes
  mutate(thread, comments, summaries)
  local ok, failure = apply_fixture(data)
  assert(vim.deep_equal(review.github.current(), before), reason .. ": incomplete refresh replaced the good snapshot")
  assert(not ok and failure:find(reason, 1, true), failure or reason)
  assert(review.annotation.get(draft.id).body == "keep my draft")
end
rejected("isResolved", function(t) t.isResolved = nil end)
rejected("isOutdated", function(t) t.isOutdated = vim.NIL end)
rejected("isResolved", function(t) t.isResolved = "false" end)
rejected("subjectType", function(t) t.subjectType = nil end)
rejected("path", function(t) t.path = vim.NIL end)
rejected("diffSide", function(t) t.subjectType, t.diffSide = "LINE", nil end)
rejected("comments", function(_, c) c.totalCount, c.nodes = 0, {} end)
rejected("identity", function(_, c) c.nodes[1].id = "" end)
rejected("identity", function(_, c) c.nodes[1].replyTo = {} end)
rejected("identity", function(_, c) c.nodes[1].pullRequestReview.id = nil end)
rejected("visibility", function(_, c) c.nodes[1].pullRequestReview.state = "UNKNOWN" end)
rejected("changed", function(_, c) c.nodes[1].pullRequestReview.state = "PENDING" end)
rejected("visibility", function(_, _, r) r[1].state = nil end)
rejected("visibility", function(_, _, r) r[1].state = "UNKNOWN" end)
rejected("submittedAt", function(_, _, r) r[1].submittedAt = nil end)
rejected("submittedAt", function(_, _, r) r[1].submittedAt = vim.NIL end)
rejected("submittedAt", function(_, _, r) r[1].submittedAt = "" end)
rejected("submittedAt", function(_, _, r) r[1].submittedAt = true end)
rejected("submittedAt", function(_, _, r) r[1].submittedAt = "not a timestamp" end)
rejected("submittedAt", function(_, _, r) r[2].submittedAt = r[1].submittedAt end)

local persistence = require("agent_review.persistence")
assert(persistence.save_now())
assert(persistence.reload())
assert(vim.deep_equal(review.github.current(), before))
assert(review.annotation.get(draft.id).body == "keep my draft")

local called = false
local request = github.new({ runner = fixtures.runner(fixtures.load()) }).load(url, {}, function() called = true end)
request.cancel()
vim.wait(100)
assert(not called, "cancelled requests must not deliver late results")

result, err = load(function() error("invalid URLs must not invoke gh") end, "https://github.com/example/project/pull/7;echo-danger")
assert(not result and err:find("Invalid", 1, true))

local enterprise = fixtures.load()
enterprise.ReviewPR[1].data.repository.pullRequest.url = "https://git.example.com/example/project/pull/7"
result, err = load(fixtures.runner(enterprise, { hostname = "git.example.com" }), "https://git.example.com/example/project/pull/7")
assert(result and result.pr.hostname == "git.example.com", err)
