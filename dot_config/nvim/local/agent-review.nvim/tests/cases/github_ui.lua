local file = assert(vim.env.AGENT_REVIEW_TEST_FILE)
vim.cmd("edit " .. vim.fn.fnameescape(file))
local review = require("agent_review")
local note = assert(review.annotation.add({ body = "private durable note" }))
local session = review.session.current()
local fixtures = dofile(vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/tests/github_fixture.lua")
local runner = fixtures.runner(fixtures.load())
local loaded
review.github.open("https://github.com/example/project/pull/7", { runner = runner, picker = false }, function(ok, err)
  assert(ok, err); loaded = true
end)
assert(vim.wait(2000, function() return loaded end, 10))
assert(review.github.current().pr.title == "Preserve errors")
assert(#review.annotation.list({ all = true }) == 1)
assert(not review.payload({ all = true }):find("original error", 1, true))
assert(#require("agent_review.rpc").list({ all = true }).comments == 1)

local picker
package.loaded.snacks = { picker = function(options) picker = options end }
vim.cmd("AgentReview list")
assert(picker and #picker.items == 5, "existing picker combines private note and four published threads")
local item = picker.items[2]
assert(item.thread.id == "THREAD_1" and item.text:find("GitHub", 1, true))
local owner, source = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
local function open_thread() picker.confirm({ close = function() end }, item) end
open_thread()
local viewer = vim.api.nvim_get_current_buf()
assert(not vim.bo[viewer].modifiable)
local text = table.concat(vim.api.nvim_buf_get_lines(viewer, 0, -1, false), "\n")
assert(text:find("reviewer", 1, true) and text:find("checks[bot]", 1, true))
assert(text:find("Agreed.", 1, true) and text:find("Unmapped", 1, true))
assert(not text:find("unpublished", 1, true))
assert(not require("agent_review.rpc").resolve({ ids = { "github:THREAD_1" } }).ok)
for _, key in ipairs({ "<Esc>", "q" }) do
  local popup = vim.api.nvim_get_current_win()
  vim.api.nvim_feedkeys(vim.keycode(key), "mx", false)
  assert(not vim.api.nvim_win_is_valid(popup), key .. " did not dismiss the selected discussion")
  assert(vim.api.nvim_get_current_win() == owner and vim.api.nvim_get_current_buf() == source)
  if key == "<Esc>" then open_thread() end
end
assert(require("agent_review.persistence").save_now())
assert(require("agent_review.persistence").reload())
assert(review.session.current().id == session.id)
assert(#review.github.current().threads == 4)
assert(review.annotation.get(note.id).body == "private durable note")

local failed
review.github.refresh({ runner = function(_, _, done)
  vim.schedule(function() done({ code = 1, stderr = "offline" }) end)
  return { kill = function() end }
end, picker = false }, function(ok, err)
  assert(not ok and err:find("offline", 1, true)); failed = true
end)
assert(vim.wait(2000, function() return failed end, 10))
assert(#review.github.current().threads == 4, "failed refresh preserves complete cache")
assert(review.annotation.get(note.id))
vim.cmd("AgentReview list --origin=github --state=resolved")
assert(#picker.items == 1 and picker.items[1].thread.id == "THREAD_2")
review.session.clear()
assert(#review.annotation.list({ all = true }) == 0)
assert(#review.github.current().threads == 4, "local clear is not a remote cache mutation")
