-- Public-interface discovery tests. Git/gh are the only injected boundary.
local function pr(number, base, head, branch, host)
  host = host or "github.com"
  base, head, branch = base or "example/project", head or "example/project", branch or "topic"
  return { number = number, title = "Review " .. number, state = "OPEN", headRefName = branch,
    url = "https://" .. host .. "/" .. base .. "/pull/" .. number,
    repository = { nameWithOwner = base, url = "https://" .. host .. "/" .. base },
    headRepository = { nameWithOwner = head, url = "https://" .. host .. "/" .. head } }
end
local function page(nodes, more, cursor, total, repo, host)
  repo, host = repo or "example/project", host or "github.com"
  return { data = { repository = { nameWithOwner = repo, url = "https://" .. host .. "/" .. repo,
    ref = { associatedPullRequests = { nodes = nodes, totalCount = total or #nodes,
      pageInfo = { hasNextPage = more or false, endCursor = cursor or vim.NIL } } } } } }
end
local function fixture(options)
  options = options or {}
  local requests, killed = {}, false
  local function runner(argv, opts, done)
    assert(opts.cwd == (options.cwd or "/fixture"), "commands must use the captured cwd")
    assert(opts.text == true)
    local response
    if argv[1] == "git" then
      if argv[2] == "symbolic-ref" then
        response = { code = 0, stdout = "refs/heads/" .. (options.branch or "topic") .. "\n" }
      elseif argv[2] == "config" then
        assert(argv[3] == "--null" and argv[4] == "--list", "git config must be read-only")
        response = { code = 0, stdout = options.config or "branch.topic.remote\norigin\0branch.topic.merge\nrefs/heads/topic\0" }
      elseif argv[2] == "remote" and argv[3] == "-v" then
        response = { code = 0, stdout = options.remotes or "origin\tgit@github.com:example/project.git (fetch)\norigin\tgit@github.com:example/project.git (push)\n" }
      else error("Unexpected/mutating git command: " .. vim.inspect(argv)) end
      if options.git then response = options.git(argv, response) end
    else
      assert(argv[1] == "gh" and argv[2] == "api" and argv[3] == "graphql", "only read-only gh API queries")
      local fields, host = {}, nil
      for i, arg in ipairs(argv) do
        if arg == "--hostname" then host = argv[i + 1] end
        local key, value = arg:match("^([%w_]+)=(.*)$")
        if key then fields[key] = value end
      end
      assert(fields.query and not fields.query:find("mutation", 1, true))
      assert(host == (options.host or "github.com") and opts.env.GH_HOST == host)
      assert(fields.owner .. "/" .. fields.name == (options.repo or "example/project"), "wrong head repository")
      assert(fields.ref == "refs/heads/" .. (options.head_branch or options.branch or "topic"), "wrong head branch")
      requests[#requests + 1] = fields
      if options.gh then response = options.gh(fields, #requests)
      else response = { code = 0, stdout = vim.json.encode((options.pages or { page({ pr(7) }) })[#requests]) } end
    end
    if options.hold then options.hold[#options.hold + 1] = function() done(response) end
    else vim.schedule(function() done(response) end) end
    return { kill = function() killed = true end }
  end
  return runner, requests, function() return killed end
end
local function discover(options, input)
  local runner, requests = fixture(options)
  local delivered, candidates, failure = 0, nil, nil
  local handle = require("agent_review.github_discovery").new({ runner = runner }).discover(input or { cwd = "/fixture" }, function(result, err)
    delivered, candidates, failure = delivered + 1, result, err
  end)
  assert(type(handle.cancel) == "function")
  assert(vim.wait(2000, function() return delivered > 0 end, 5), "discovery did not finish")
  assert(delivered == 1)
  return candidates, failure, requests
end

local candidates, failure = discover()
assert(candidates, failure)
assert(vim.deep_equal(candidates, { { url = "https://github.com/example/project/pull/7", title = "Review 7",
  number = 7, hostname = "github.com", repository = "example/project", head_repository = "example/project", head_branch = "topic" } }))

-- One head branch can have PRs against several bases; return all for explicit choice.
candidates, failure = discover({ pages = {
  page({ pr(7) }, true, "NEXT", 2),
  page({ pr(8, "other/project") }, false, nil, 2),
}, gh = function(fields)
  if not fields.cursor then return { code = 0, stdout = vim.json.encode(page({ pr(7) }, true, "NEXT", 2)) } end
  assert(fields.cursor == "NEXT")
  return { code = 0, stdout = vim.json.encode(page({ pr(8, "other/project") }, false, nil, 2)) }
end })
assert(candidates, failure)
assert(#candidates == 2 and candidates[2].repository == "other/project" and candidates[2].number == 8)

-- An association or matching branch name is not proof of the PR's head fork.
candidates, failure = discover({ pages = { page({ pr(3, "example/project", "stranger/project"),
  pr(4, "example/project", "example/project", "different"), pr(7) }) } })
assert(candidates, failure)
assert(#candidates == 1 and candidates[1].number == 7, "must match the exact head repository AND remote branch")

local fork_remotes = "upstream\thttps://github.com/example/project.git (fetch)\nupstream\thttps://github.com/example/project.git (push)\n"
  .. "personal\tgit@github.com:contributor/project.git (fetch)\npersonal\tgit@github.com:contributor/project.git (push)\n"
-- Explicit triangular-workflow push configuration identifies the fork, not main upstream.
candidates, failure = discover({ config = "branch.topic.remote\nupstream\0branch.topic.merge\nrefs/heads/main\0branch.topic.pushRemote\npersonal\0",
  remotes = fork_remotes, repo = "contributor/project", pages = { page({ pr(9, "example/project", "contributor/project") }, false, nil, 1, "contributor/project") } })
assert(candidates, failure)
assert(#candidates == 1 and candidates[1].head_repository == "contributor/project")

local function fails(options, input, pattern)
  local result, err = discover(options, input)
  assert(result == nil and type(err) == "string" and err ~= "", "must reject incomplete/unsafe discovery")
  if pattern then assert(err:lower():find(pattern:lower(), 1, true), err) end
end
local incomplete = pr(7)
incomplete.title = nil
fails({ pages = { page({ incomplete }) } }, nil, "title")

-- Every returned identity is validated, including associations that will be filtered out.
for _, change in ipairs({
  function(n) n.url = "https://github.com/stranger/project/pull/7" end,
  function(n) n.url = "https://wrong.example/example/project/pull/7" end,
  function(n) n.number = 7.5 end,
  function(n) n.number = vim.NIL end,
  function(n) n.repository = vim.NIL end,
  function(n) n.headRepository = vim.NIL end,
  function(n) n.headRepository.url = "https://wrong.example/example/project" end,
  function(n) n.headRefName = vim.NIL end,
  function(n) n.state = nil end,
  function(n) n.state = "CLOSED" end,
}) do
  local node = pr(7)
  change(node)
  fails({ pages = { page({ node }) } })
end
for _, change in ipairs({
  function(p) p.errors = { { message = "permission denied" } } end,
  function(p) p.data = nil end,
  function(p) p.data.repository = vim.NIL end,
  function(p) p.data.repository.nameWithOwner = "stranger/project" end,
  function(p) p.data.repository.ref = nil end,
  function(p) p.data.repository.ref.associatedPullRequests.nodes = vim.NIL end,
  function(p) p.data.repository.ref.associatedPullRequests.pageInfo = nil end,
  function(p) p.data.repository.ref.associatedPullRequests.pageInfo.hasNextPage = nil end,
  function(p) p.data.repository.ref.associatedPullRequests.pageInfo.endCursor = "" end,
  function(p) p.data.repository.ref.associatedPullRequests.totalCount = nil end,
  function(p) p.data.repository.ref.associatedPullRequests.totalCount = 2 end,
  function(p) p.data.repository.ref.associatedPullRequests.totalCount = -1 end,
}) do
  local response = page({ pr(7) })
  change(response)
  fails({ pages = { response } })
end
fails({ gh = function() return { code = 0, stdout = "not json" } end })
for _, message in ipairs({ "authentication required", "HTTP 403: rate limit exceeded", "network unavailable" }) do
  fails({ gh = function() return { code = 1, stderr = message } end }, nil, message)
end
fails({ pages = { page({ pr(7) }, true, nil, 2) } }, nil, "cursor")
fails({ pages = { page({ pr(7) }, true, "", 2) } }, nil, "cursor")
fails({ pages = { page({ pr(7) }, true, "SAME", 3), page({ pr(8) }, true, "SAME", 3) } }, nil, "cursor")
fails({ pages = { page({ pr(7) }, true, "NEXT", 2), page({ pr(8) }, false, nil, 3) } }, nil, "changed")
fails({ pages = { page({ pr(7) }, true, "NEXT", 2) }, gh = function(_, index)
  if index == 1 then return { code = 0, stdout = vim.json.encode(page({ pr(7) }, true, "NEXT", 2)) } end
  return { code = 1, stderr = "second-page network failure" }
end }, nil, "second-page")
fails({ pages = { page({ pr(7) }, true, "FIRST", 2), page({ pr(7) }, true, "SECOND", 2) } }, nil, "progress")
local changed = pr(7)
changed.title = "Changed while reading"
fails({ pages = { page({ pr(7) }, true, "NEXT", 1), page({ changed }, false, nil, 1) } }, nil, "changed")
candidates, failure = discover({ pages = { page({ pr(7) }, true, "NEXT", 1), page({ pr(7) }, false, nil, 1) } })
assert(candidates and #candidates == 1, failure) -- Identical page-boundary duplicates do not duplicate candidates.
candidates, failure = discover({ pages = { page({}) } })
assert(candidates and #candidates == 0, failure)
local unpushed = page({})
unpushed.data.repository.ref = vim.NIL
candidates, failure = discover({ pages = { unpushed } })
assert(candidates and #candidates == 0, failure)

-- A renamed local branch discovers its configured upstream ref, not the local name.
candidates, failure = discover({ branch = "LocalTopic", head_branch = "remote-topic",
  config = "branch.LocalTopic.remote\norigin\0branch.LocalTopic.merge\nrefs/heads/remote-topic\0",
  pages = { page({ pr(7, nil, nil, "remote-topic") }) } })
assert(candidates and candidates[1].head_branch == "remote-topic", failure)
-- remote.pushDefault is used when branch.pushRemote is absent; branch setting takes precedence.
for _, config in ipairs({
  "branch.topic.remote\nupstream\0branch.topic.merge\nrefs/heads/main\0remote.pushDefault\npersonal\0",
  "branch.topic.remote\nupstream\0branch.topic.merge\nrefs/heads/main\0remote.pushDefault\nupstream\0branch.topic.pushRemote\npersonal\0",
}) do
  candidates, failure = discover({ config = config, remotes = fork_remotes, repo = "contributor/project",
    pages = { page({ pr(9, "example/project", "contributor/project") }, false, nil, 1, "contributor/project") } })
  assert(candidates and candidates[1].head_repository == "contributor/project", failure)
end
-- With no configured binding, one unique remote repository is safe; several forks are not.
candidates, failure = discover({ config = "" })
assert(candidates and #candidates == 1, failure)
fails({ config = "", remotes = fork_remotes }, nil, "ambiguous")
fails({ config = "branch.topic.remote\nmissing\0branch.topic.merge\nrefs/heads/topic\0" }, nil, "remote")
fails({ config = "branch.topic.remote\n.\0branch.topic.merge\nrefs/heads/topic\0" }, nil, "local-only")
fails({ config = "branch.topic.remote\norigin\0branch.topic.merge\nrefs/tags/topic\0" }, nil, "branch")
fails({ config = "branch.topic.pushRemote\norigin\0remote.origin.push\nrefs/heads/topic:refs/heads/other\0" }, nil, "refspec")
fails({ config = "branch.topic.remote\nupstream\0branch.topic.merge\nrefs/heads/topic\0branch.topic.pushRemote\npersonal\0push.default\nupstream\0",
  remotes = fork_remotes }, nil, "safe head")
fails({ remotes = "origin\t/tmp/local.git (fetch)\n" }, nil, "URL")
fails({}, { cwd = "relative" }, "absolute")
fails({}, { cwd = "/fixture", hostname = "wrong.example" }, "hostname")
fails({ git = function(argv, response)
  if argv[2] == "symbolic-ref" then return { code = 1, stderr = "Detached HEAD" } end
  return response
end }, nil, "detached")
fails({ git = function(argv, response)
  if argv[2] == "symbolic-ref" then return { code = 0, stdout = "" } end
  return response
end }, nil, "branch")
fails({ git = function(argv, response)
  if argv[2] == "config" then return { code = 128, stderr = "not a git repository" } end
  return response
end }, nil, "not a git repository")

-- Enterprise hostname is inferred from the head remote and carried on every candidate.
candidates, failure = discover({ host = "ghe.example", remotes = "origin\tssh://git@ghe.example/example/project.git (fetch)\n",
  pages = { page({ pr(11, nil, nil, nil, "ghe.example") }, false, nil, 1, nil, "ghe.example") } },
  { cwd = "/fixture", hostname = "GHE.EXAMPLE" })
assert(candidates and candidates[1].hostname == "ghe.example", failure)

-- SSH ports select the API hostname, not a hostname:port gh auth context.
candidates, failure = discover({ host = "ghe.example", remotes = "origin\tssh://git@ghe.example:2222/example/project.git (fetch)\n",
  pages = { page({ pr(11, nil, nil, nil, "ghe.example") }, false, nil, 1, nil, "ghe.example") } })
assert(candidates and candidates[1].hostname == "ghe.example", failure)

candidates, failure = discover({ config = "", host = "ghe.example",
  remotes = "public\thttps://github.com/example/project.git (fetch)\npublic\thttps://github.com/example/project.git (push)\nenterprise\thttps://ghe.example/example/project.git (fetch)\nenterprise\thttps://ghe.example/example/project.git (push)\n",
  pages = { page({ pr(11, nil, nil, nil, "ghe.example") }, false, nil, 1, nil, "ghe.example") } }, { cwd = "/fixture", hostname = "ghe.example" })
assert(candidates and candidates[1].hostname == "ghe.example", failure)
fails({}, { cwd = "/fixture", hostname = "https://ghe.example" }, "hostname")

-- Multiple configured upstream branches are not a safe single head binding.
fails({ config = "branch.topic.remote\norigin\0branch.topic.merge\nrefs/heads/one\0branch.topic.merge\nrefs/heads/topic\0" }, nil, "multiple")

-- An unsupported/local remote cannot be silently ignored to infer the wrong head fork.
fails({ config = "", remotes = "local\t/tmp/local.git (fetch)\norigin\thttps://github.com/example/project.git (fetch)\n" }, nil, "remote")

local split_remote = "origin\thttps://github.com/example/project.git (fetch)\norigin\thttps://github.com/contributor/project.git (push)\n"
fails({ remotes = split_remote }, nil, "push")
fails({ config = "", remotes = "local\t/tmp/local path.git (fetch)\norigin\thttps://github.com/example/project.git (fetch)\n" }, nil, "remote")

-- Capture the original invocation even if the caller reuses/mutates its options table.
local input = { cwd = "/fixture", hostname = "github.com" }
local captured, captured_error
local captured_runner = fixture()
require("agent_review.github_discovery").new({ runner = captured_runner }).discover(input, function(result, err)
  captured, captured_error = result, err
end)
input.cwd, input.hostname = "/changed", "wrong.example"
assert(vim.wait(2000, function() return captured ~= nil or captured_error ~= nil end, 5))
assert(captured, captured_error)

for _, stage in ipairs({ 1, 4, 5 }) do
  for _, queued_delivery in ipairs({ false, true }) do
    local pending = {}
    local runner, _, killed = fixture({ hold = pending, pages = {
      page({ pr(7) }, true, "NEXT", 2), page({ pr(8) }, false, nil, 2),
    } })
    local deliveries = 0
    local handle = require("agent_review.github_discovery").new({ runner = runner }).discover({ cwd = "/fixture" }, function()
      deliveries = deliveries + 1
    end)
    for i = 1, stage - 1 do
      assert(pending[i], "expected pending command")
      pending[i]()
      assert(vim.wait(1000, function() return pending[i + 1] ~= nil end, 5))
    end
    if queued_delivery then pending[stage]() end
    handle.cancel()
    handle.cancel() -- Idempotent and late-result suppression even after kill fails to stop a process.
    if not queued_delivery then pending[stage]() end
    vim.wait(30, function() return false end, 5)
    assert(killed() and deliveries == 0, "cancellation must kill the active read and suppress late delivery")
    assert(#pending == stage, "cancelled discovery must not start another read")
  end
end
local failed, start_error, returned = nil, nil, false
require("agent_review.github_discovery").new({ runner = function() error("executable unavailable") end }).discover({ cwd = "/fixture" }, function(result, err)
  assert(returned, "even startup failures must deliver asynchronously")
  failed, start_error = result == nil, err
end)
returned = true
assert(vim.wait(1000, function() return failed end, 5))
assert(start_error:find("executable unavailable", 1, true))

-- More than a first-page limit: all 101 candidates reach the caller.
local first_page = {}
for number = 1, 100 do first_page[#first_page + 1] = pr(number) end
candidates, failure = discover({ pages = { page(first_page, true, "PAGE_2", 101), page({ pr(101) }, false, nil, 101) } })
assert(candidates and #candidates == 101 and candidates[101].number == 101, failure)

-- Real temporary repositories exercise config casing, resolved insteadOf remotes,
-- renamed upstream branches, nested cwd, and branch/tag ambiguity without network.
local root = assert(vim.env.AGENT_REVIEW_TEST_TMP)
vim.fn.mkdir(root, "p")
local function git(cwd, args)
  local command = vim.list_extend({ "git" }, args)
  local result = vim.system(command, { cwd = cwd, text = true, env = { GIT_CONFIG_GLOBAL = "/dev/null", GIT_CONFIG_NOSYSTEM = "1" } }):wait()
  assert(result.code == 0, result.stderr)
  return result.stdout
end
local repo = root .. "/repo"
vim.fn.mkdir(repo .. "/nested", "p")
git(repo, { "init", "--initial-branch=LocalTopic" })
git(repo, { "-c", "user.name=Discovery Test", "-c", "user.email=discovery@example.invalid", "commit", "--allow-empty", "-m", "fixture" })
git(repo, { "tag", "LocalTopic" })
git(repo, { "config", "url.https://github.com/.insteadOf", "fixture:" })
git(repo, { "remote", "add", "personal", "fixture:contributor/project.git" })
git(repo, { "remote", "add", "upstream", "https://github.com/example/project.git" })
git(repo, { "config", "branch.LocalTopic.remote", "personal" })
git(repo, { "config", "branch.LocalTopic.merge", "refs/heads/remote-topic" })
local before_head, before_status = git(repo, { "rev-parse", "HEAD" }), git(repo, { "status", "--porcelain=v1" })
local real_fixture = fixture({ cwd = repo .. "/nested", repo = "contributor/project", head_branch = "remote-topic",
  pages = { page({ pr(12, "example/project", "contributor/project", "remote-topic") }, false, nil, 1, "contributor/project") } })
local complete, real_candidates, real_error
local function real_runner(argv, opts, callback)
  if argv[1] == "git" then
    opts.env = { GIT_CONFIG_GLOBAL = "/dev/null", GIT_CONFIG_NOSYSTEM = "1" }
    return vim.system(argv, opts, callback)
  end
  return real_fixture(argv, opts, callback)
end
require("agent_review.github_discovery").new({ runner = real_runner }).discover({ cwd = repo .. "/nested" }, function(result, err)
  complete, real_candidates, real_error = true, result, err
end)
assert(vim.wait(2000, function() return complete end, 5))
assert(real_candidates and real_candidates[1].number == 12 and real_candidates[1].head_branch == "remote-topic", real_error)
assert(git(repo, { "rev-parse", "HEAD" }) == before_head and git(repo, { "status", "--porcelain=v1" }) == before_status,
  "discovery must preserve repository HEAD/index/worktree")
-- Detach the fixture HEAD directly: no checkout, fetch, or working-file changes.
vim.fn.writefile({ vim.trim(before_head) }, repo .. "/.git/HEAD")
complete, real_candidates, real_error = false, nil, nil
require("agent_review.github_discovery").new({ runner = real_runner }).discover({ cwd = repo .. "/nested" }, function(result, err)
  complete, real_candidates, real_error = true, result, err
end)
assert(vim.wait(2000, function() return complete end, 5))
assert(real_candidates == nil and real_error:lower():find("detached", 1, true), real_error)
