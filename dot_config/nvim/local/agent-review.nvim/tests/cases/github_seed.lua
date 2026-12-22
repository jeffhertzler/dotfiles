local review = require("agent_review")
vim.cmd("edit " .. vim.fn.fnameescape(vim.env.AGENT_REVIEW_TEST_FILE))
assert(review.annotation.add({ body = "private note survives a restart" }))
local fixtures = dofile(vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/tests/github_fixture.lua")
local loaded
review.github.open("https://github.com/example/project/pull/7", { runner = fixtures.runner(fixtures.load()), picker = false }, function(ok, err)
  assert(ok, err); loaded = true
end)
assert(vim.wait(2000, function() return loaded end, 10))
assert(require("agent_review.persistence").save_now())
