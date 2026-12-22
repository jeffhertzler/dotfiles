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
local function runner(argv, opts, done)
  local response
  if argv[1] == "git" then
    assert(opts.cwd == root)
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
local loaded
review.github.open(nil, { runner = runner, picker = false }, function(ok, err) assert(ok, err); loaded = true end)
assert(vim.wait(2000, function() return selected ~= nil end, 10))
assert(#selected.items == 2 and loads == 0 and review.github.current() == nil)
selected.callback(selected.items[1])
assert(vim.wait(4000, function() return loaded end, 10))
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
vim.ui.select = original_select
