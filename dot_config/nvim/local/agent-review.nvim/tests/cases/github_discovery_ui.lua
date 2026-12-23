local fixtures = dofile(vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/tests/github_fixture.lua")
local root = vim.env.AGENT_REVIEW_TEST_TMP
vim.fn.mkdir(root, "p")
assert(vim.system({ "git", "init", "-q", root }, { text = true }):wait().code == 0)
vim.fn.writefile({ "draft target" }, root .. "/sample.lua")
vim.cmd("edit " .. vim.fn.fnameescape(root .. "/sample.lua"))
local review = require("agent_review")
local note = assert(review.annotation.add({ body = "keep composed private draft" }))
local session = review.session.current()
local fixture_runner = fixtures.runner(fixtures.load())
local loads = 0
local expected_root = root
local function runner(argv, opts, done)
  local response
  if argv[1] == "git" then
    assert(opts.cwd == expected_root, "discovery used the wrong checkout")
    if argv[2] == "symbolic-ref" then response = "refs/heads/topic\n"
    elseif argv[2] == "config" then response = "branch.topic.remote\norigin\0branch.topic.merge\nrefs/heads/topic\0"
    elseif argv[2] == "remote" then response = "origin\thttps://github.com/example/project.git (fetch)\norigin\thttps://github.com/example/project.git (push)\n"
    else error("unexpected Git discovery command") end
  else
    local query
    for _, value in ipairs(argv) do query = value:match("^query=(.*)") or query end
    if query and query:find("query DiscoverBranchPRs", 1, true) then
      local function pr(number)
        return { number = number, title = "Choose " .. number, state = "OPEN", headRefName = "topic",
          url = "https://github.com/example/project/pull/" .. number,
          repository = { nameWithOwner = "example/project", url = "https://github.com/example/project" },
          headRepository = { nameWithOwner = "example/project", url = "https://github.com/example/project" } }
      end
      response = vim.json.encode({ data = { repository = { nameWithOwner = "example/project", url = "https://github.com/example/project",
        ref = { associatedPullRequests = { totalCount = 2, nodes = { pr(7), pr(8) }, pageInfo = { hasNextPage = false, endCursor = vim.NIL } } } } } })
    else loads = loads + 1; return fixture_runner(argv, opts, done) end
  end
  vim.schedule(function() done({ code = 0, stdout = response }) end)
  return { kill = function() end }
end
local selected
local original_select = vim.ui.select
vim.ui.select = function(items, opts, callback) selected = { items = items, callback = callback, prompt = opts.prompt } end
local loaded, progress, opened
local real_snacks = package.loaded.snacks
package.loaded.snacks = {
  notifier = {
    notify = function(message, _, opts)
      assert(not progress and message == "Loading GitHub review…")
      assert(opts.timeout == false and opts.history == false)
      progress = {}
      opts.opts(progress)
      assert(progress.icon)
      return progress
    end,
    hide = function(id) assert(id and id == progress); progress = nil end,
  },
  picker = function()
    assert(not progress, "dismiss before opening the picker")
    opened = true
  end,
}
review.github.open(nil, { runner = runner }, function(ok, err) assert(ok, err); loaded = true end)
assert(progress, "show progress before the first discovery response")
assert(vim.wait(2000, function() return selected ~= nil end, 10))
assert(not progress, "no spinner while waiting for a PR choice")
assert(#selected.items == 2 and loads == 0 and review.github.current() == nil)
selected.callback(selected.items[1])
assert(progress, "resume progress after choosing a PR")
assert(vim.wait(4000, function() return loaded end, 10))
assert(opened and not progress)
local function delayed() return { kill = function() end } end
local first = review.github.refresh({ runner = delayed })
assert(progress)
local second = review.github.refresh({ runner = delayed })
first.cancel()
assert(progress, "late cancellation must not dismiss the newer request")
second.cancel()
assert(not progress)
local failed
review.github.refresh({ runner = function(_, _, done) done({ code = 1, stderr = "offline" }) end }, function(ok)
  assert(not ok and not progress)
  failed = true
end)
assert(vim.wait(2000, function() return failed end, 10))
package.loaded.snacks = real_snacks
assert(review.github.current().pr.number == 7 and review.annotation.get(note.id).body == "keep composed private draft")
local previous = review.github.current()
selected = nil
local cancelled
review.github.open(nil, { runner = runner, picker = false }, function(ok, err)
  assert(not ok and err:find("cancelled", 1, true)); cancelled = true
end)
assert(vim.wait(2000, function() return selected ~= nil end, 10))
selected.callback(nil)
assert(cancelled and vim.deep_equal(previous, review.github.current()))
selected = nil
review.github.open(nil, { runner = runner, picker = false })
assert(vim.wait(2000, function() return selected ~= nil end, 10))
local before = loads
review.session.create("Different session")
selected.callback(selected.items[1])
vim.wait(50)
assert(review.github.current() == nil and loads == before, "a delayed selection cannot load into a newly focused session")
review.session.activate(session.id)
assert(vim.deep_equal(previous, review.github.current()))

-- Branch discovery must not need an arbitrary open file. Use a nested
-- window-local cwd, even when a different checkout is visible in a split.
local code = vim.api.nvim_get_current_win()
local checkout = root .. "-dashboard"
assert(vim.system({ "git", "-C", root, "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
  "commit", "--allow-empty", "-qm", "base" }):wait().code == 0)
assert(vim.system({ "git", "-C", root, "worktree", "add", "-q", "-b", "topic", checkout }):wait().code == 0)
assert(vim.fn.getftype(checkout .. "/.git") == "file")
vim.fn.mkdir(checkout .. "/sub", "p")
vim.cmd("new")
local owner = vim.api.nvim_get_current_win()
local function lcd(dir) vim.cmd("lcd " .. vim.fn.fnameescape(dir)) end
lcd(checkout .. "/sub")
expected_root = checkout
local warnings, notify = {}, vim.notify
vim.notify = function(message) warnings[#warnings + 1] = message end
selected, loaded = nil, false
review.github.open(nil, { runner = runner, picker = false }, function(ok, err) assert(ok, err); loaded = true end)
assert(vim.wait(2000, function() return selected ~= nil end, 10), table.concat(warnings, "; "))
selected.callback(selected.items[1])
assert(vim.wait(4000, function() return loaded end, 10))
assert(review.github.current().root == checkout and #warnings == 0)
local dashboard_session = assert(require("agent_review.sessions").active("root:" .. checkout))
assert(dashboard_session.root == checkout and dashboard_session.id ~= session.id)
vim.bo.buftype, vim.bo.filetype = "nofile", "snacks_dashboard"
assert(review.github.current().root == checkout)
local picker, snacks = nil, package.loaded.snacks
package.loaded.snacks = { picker = function(opts) picker = opts end }
vim.cmd("AgentReview list")
assert(picker and picker.items[1].session_id == dashboard_session.id)
picker = nil
vim.cmd("AgentReview list --origin=github")
assert(picker and picker.items[1].session_id == dashboard_session.id)
picker.confirm({ close = function() end }, picker.items[1])
local staged
require("agent_bridge").send = function(_, opts)
  assert(opts.before_send() and not opts.submit)
  staged = true
end
vim.api.nvim_feedkeys("s", "mx", false)
assert(staged, "the discussion must use the dashboard owner's local cwd")
vim.api.nvim_win_call(owner, function() lcd(root) end)
staged = false
vim.api.nvim_feedkeys("s", "mx", false)
assert(not staged, "cwd change must invalidate the selection")
vim.cmd("close")
package.loaded.snacks = snacks
lcd(checkout)
loaded = false
review.github.refresh({ runner = runner, picker = false }, function(ok, err) assert(ok, err); loaded = true end)
assert(vim.wait(4000, function() return loaded end, 10))
assert(review.github.current().root == checkout)
assert(review.github.clear_cache() and not review.github.current())
selected = nil
review.github.open(nil, { runner = runner, picker = false })
assert(vim.wait(2000, function() return selected ~= nil end, 10))
local loaded_before_switch = loads
lcd(root)
selected.callback(selected.items[1])
assert(loads == loaded_before_switch, "a pending PR choice must not survive a checkout change")
lcd(vim.fs.dirname(checkout))
warnings = {}
review.github.open(nil, { runner = runner })
assert(#warnings == 1 and warnings[1]:find("Git checkout", 1, true), vim.inspect(warnings))
-- nvim . opens Oil. Its displayed directory can differ from :pwd, and a
-- non-local Oil adapter must not fall back to the local working directory.
lcd(root)
local oil, dir = package.loaded.oil, checkout .. "/sub/"
local oil_buf = vim.api.nvim_get_current_buf()
vim.api.nvim_buf_set_name(oil_buf, "oil://" .. dir)
vim.bo.buftype, vim.bo.filetype = "acwrite", "oil"
package.loaded.oil = { get_current_dir = function(buf) assert(buf == oil_buf); return dir end }
selected, warnings = nil, {}
review.github.open(nil, { runner = runner, picker = false })
assert(#warnings == 0, table.concat(warnings, "; "))
assert(vim.wait(2000, function() return selected ~= nil end, 10))
selected.callback(selected.items[1])
assert(vim.wait(4000, function() return review.github.current() ~= nil end, 10))
assert(review.github.current().root == checkout)
dir = nil
assert(not review.github.current(), "remote Oil must not expose the local PR")
package.loaded.oil = oil
vim.notify = notify
vim.cmd("close")
assert(vim.api.nvim_get_current_win() == code and review.github.current().root == root)
lcd(checkout)
assert(review.github.current().root == root, "a real file takes precedence over the window cwd")
vim.ui.select = original_select
