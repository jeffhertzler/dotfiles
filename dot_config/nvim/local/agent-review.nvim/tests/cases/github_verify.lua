local review = require("agent_review")
vim.cmd("edit " .. vim.fn.fnameescape(vim.env.AGENT_REVIEW_TEST_FILE))
assert(#review.github.current().threads == 4)
assert(review.github.current().threads[1].messages[2].reply_to == "COMMENT_1")
assert(review.annotation.list()[1].body == "private note survives a restart")
local fixtures = dofile(vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/tests/github_fixture.lua")
local loaded
review.github.refresh({ runner = fixtures.runner(fixtures.load()), picker = false }, function(ok, err)
  assert(ok, err); loaded = true
end)
assert(vim.wait(2000, function() return loaded end, 10))
assert(#review.github.current().threads == 4 and #review.annotation.list() == 1)
