local fixtures = dofile(vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/tests/github_fixture.lua")
local review = require("agent_review")
vim.cmd("edit " .. vim.fn.fnameescape(vim.env.AGENT_REVIEW_TEST_FILE))
local first = assert(review.session.create("PR review"))
local callbacks = {}
local real_runner = fixtures.runner(fixtures.load())
local function slow_runner(command, opts, done)
  callbacks[#callbacks + 1] = function() real_runner(command, opts, done) end
  return { kill = function() end }
end
local completed, err
review.github.open("https://github.com/example/project/pull/7", { runner = slow_runner, picker = false }, function(ok, failure)
  completed, err = ok, failure
end)
local second = assert(review.session.create("Other task"))
-- Session switches cannot import even a fully successful late response.
review.github.open("https://github.com/example/project/pull/7", { runner = real_runner, picker = false }, function(ok) assert(ok) end)
assert(vim.wait(2000, function() return review.github.current() ~= nil end, 10))
-- Deliver a complete snapshot through the paused external command runner.
local index = 1
while index <= #callbacks do
  callbacks[index]()
  vim.wait(30)
  index = index + 1
end
assert(completed == false and err:find("session changed", 1, true))
assert(review.github.current().pr.id == "PR_1")
assert(review.session.activate(first.id))
assert(review.github.current() == nil)
assert(review.session.activate(second.id))

-- A superseded refresh must not erase the new complete result.
review.github.refresh({ runner = slow_runner, picker = false })
local loaded = false
review.github.refresh({ runner = real_runner, picker = false }, function(ok) assert(ok); loaded = true end)
assert(vim.wait(2000, function() return loaded end, 10))
callbacks[#callbacks]()
vim.wait(50)
assert(#review.github.current().threads == 4)

-- Merely focusing a feedback snapshot never redirects remote cache access.
vim.b.pi_feedback = { feedbackDirectory = vim.env.AGENT_REVIEW_TEST_TMP .. "/feedback" }
assert(review.github.current() == nil)
local rejected
review.github.open("https://github.com/example/project/pull/7", { runner = function() error("must not call gh") end }, function(ok, failure)
  assert(not ok and failure:find("Pi feedback", 1, true)); rejected = true
end)
assert(rejected)
vim.b.pi_feedback = nil
assert(#review.github.current().threads == 4)
