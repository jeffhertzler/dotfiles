-- Current-branch PR discovery is read-only and independent of review state/UI.
-- Configured push remote wins over upstream; otherwise require a unique head
-- repository. Ambiguous/custom mappings fail rather than guessing a fork.
-- Ref associations are paginated and then filtered by exact head repo + branch.
local M = {}
local reads = require("agent_review.github_request")
local QUERY = [[query DiscoverBranchPRs($owner:String!,$name:String!,$ref:String!,$cursor:String){
  repository(owner:$owner,name:$name){nameWithOwner url ref(qualifiedName:$ref){
    associatedPullRequests(first:100,after:$cursor,states:OPEN){totalCount
      pageInfo{hasNextPage endCursor} nodes{url title number state headRefName
        repository{nameWithOwner url} headRepository{nameWithOwner url}}}}}}]]

local function remote_url(url)
  local host, repo = url:match("^git@([%w.%-]+):([%w_.%-]+/[%w_.%-]+)$")
  if not host then host, repo = url:match("^https://([%w.%-]+)/([%w_.%-]+/[%w_.%-]+)/?$") end
  if not host then host, repo = url:match("^ssh://git@([%w.%-]+)/([%w_.%-]+/[%w_.%-]+)/?$") end
  if not host then host, repo = url:match("^ssh://git@([%w.%-]+):%d+/([%w_.%-]+/[%w_.%-]+)/?$") end
  if not host then return nil end
  return { hostname = host:lower(), repository = repo:gsub("%.git$", "") }
end
local function repository(raw, hostname)
  assert(type(raw) == "table" and type(raw.nameWithOwner) == "string"
    and raw.nameWithOwner:match("^[%w_.%-]+/[%w_.%-]+$"), "Missing repository identity")
  assert(type(raw.url) == "string" and raw.url:match("^https://"), "Missing repository URL")
  local identity = remote_url(raw.url)
  assert(identity and identity.hostname == hostname and identity.repository:lower() == raw.nameWithOwner:lower(),
    "GitHub repository URL/identity mismatch")
  return raw.nameWithOwner
end
local function candidate(node, hostname)
  assert(type(node) == "table", "Invalid PR node")
  assert(type(node.title) == "string", "Missing PR title")
  assert(type(node.number) == "number" and node.number >= 1 and node.number % 1 == 0, "Invalid PR number")
  assert(node.state == "OPEN", "Missing or changed PR state; retry discovery")
  assert(type(node.headRefName) == "string" and node.headRefName ~= "", "Missing PR head branch")
  local base, head = repository(node.repository, hostname), repository(node.headRepository, hostname)
  local host, repo, number
  if type(node.url) == "string" then
    host, repo, number = node.url:match("^https://([%w.%-]+)/([%w_.%-]+/[%w_.%-]+)/pull/(%d+)/?$")
  end
  assert(host and host:lower() == hostname and repo:lower() == base:lower() and tonumber(number) == node.number,
    "GitHub PR URL/identity mismatch")
  return { url = node.url, title = node.title, number = node.number, hostname = hostname,
    repository = base, head_repository = head, head_branch = node.headRefName }
end
local function config_values(text)
  local values = {}
  for record in text:gmatch("([^%z]+)%z") do
    local key, value = record:match("^([^\n]+)\n(.*)$")
    key, value = key or record, value or ""
    local section, subsection, field = key:match("^([^.]+)%.(.*)%.([^.]+)$")
    key = section and (section:lower() .. "." .. subsection .. "." .. field:lower()) or key:lower()
    if section and section:lower() == "branch" and field:lower() == "merge" and values[key] ~= nil then
      values[key] = false -- branch.merge is multivalued, unlike last-value-wins config.
    else
      values[key] = value
    end
  end
  return values
end
local function binding(branch, config, text, hostname)
  local upstream = config["branch." .. branch .. ".remote"]
  local merge = config["branch." .. branch .. ".merge"]
  assert(merge ~= false, "Multiple branch upstream refs are ambiguous; use an explicit PR URL")
  local push = config["branch." .. branch .. ".pushremote"] or config["remote.pushdefault"]
  local name, direction = push or upstream, push and "push" or "fetch"
  local head_branch = branch
  if push then
    assert(not config["remote." .. push .. ".push"], "Custom push refspecs are ambiguous; use an explicit PR URL")
    if push == upstream and config["push.default"] ~= "current" and config["push.default"] ~= "matching" then
      head_branch = assert(merge and merge:match("^refs/heads/(.+)$"), "Upstream must be a branch")
    elseif config["push.default"] == "upstream" or config["push.default"] == "nothing" then
      error("Push configuration does not identify a safe head branch; use an explicit PR URL")
    end
  elseif upstream then
    assert(upstream ~= ".", "Local-only upstream does not identify a GitHub head repository")
    head_branch = assert(merge and merge:match("^refs/heads/(.+)$"), "Upstream must be a branch")
  end
  local selected, key, matched = nil, nil, {}
  for line in text:gmatch("[^\n]+") do
    local remote, url, kind = line:match("^(%S+)%s+(.-)%s+%((%w+)%)$")
    assert(remote and (kind == "fetch" or kind == "push"), "Invalid git remote metadata")
    if kind == direction and (not name or remote == name) then
      local identity = remote_url(url)
      assert(identity, "Unsupported remote URL; configure branch upstream/pushRemote or use an explicit PR URL")
      if identity and (not hostname or identity.hostname == hostname) then
        local next_key = identity.hostname .. "/" .. identity.repository:lower()
        assert(not key or key == next_key, "Ambiguous head repository; configure branch upstream/pushRemote or use a PR URL")
        selected, key = identity, next_key
        matched[remote] = true
      elseif name and hostname then
        error("Requested hostname does not match the configured head remote")
      end
    end
  end
  assert(selected, "No supported GitHub head remote; configure branch upstream/pushRemote or use a PR URL")
  for line in text:gmatch("[^\n]+") do
    local remote, url, kind = line:match("^(%S+)%s+(.-)%s+%((%w+)%)$")
    if matched[remote] and kind ~= direction then
      local other = remote_url(url)
      local same = other and other.hostname == selected.hostname and other.repository:lower() == selected.repository:lower()
      if not push then
        assert(same, "Fetch/push repositories differ; configure branch.pushRemote or use an explicit PR URL")
      elseif push == upstream and head_branch ~= branch and config["push.default"] ~= "upstream" then
        assert(same, "Renamed upstream with a different push repository is ambiguous; use an explicit PR URL")
      end
    end
  end
  selected.head_branch = head_branch
  return selected
end

-- runner(argv, vim.system options, callback) -> process with kill().
-- discover({ cwd = ABS_PATH, hostname = optional }, callback) -> { cancel = fn }.
-- callback runs on the main loop with a complete sorted list (possibly empty),
-- or nil + error. repository is the PR base; head_repository is its source fork.
-- Cancellation suppresses delivery, including already-queued command callbacks.
function M.new(opts)
  local runner = (opts or {}).runner or vim.system
  local client = {}
  function client.discover(options, callback)
    options = options or {}
    options = { cwd = options.cwd, hostname = options.hostname }
    local command, done, handle = reads.new(runner, options, callback)
    if type(options.cwd) ~= "string" or options.cwd:sub(1, 1) ~= "/" then
      vim.schedule(function() done(nil, "Discovery requires an absolute cwd") end)
      return handle
    end
    if options.hostname ~= nil and (type(options.hostname) ~= "string" or not options.hostname:match("^[%w.%-]+$")) then
      vim.schedule(function() done(nil, "Discovery hostname must be a hostname, not a URL") end)
      return handle
    end
    command({ "git", "symbolic-ref", "--quiet", "HEAD" }, nil, function(stdout)
      local branch = assert(vim.trim(stdout):match("^refs/heads/(.+)$"), "Detached HEAD or no current branch")
      command({ "git", "config", "--null", "--list" }, nil, function(raw_config)
        local config = config_values(raw_config)
        command({ "git", "remote", "-v" }, nil, function(remotes)
          local identity = binding(branch, config, remotes, options.hostname and options.hostname:lower())
          local owner, name = identity.repository:match("^([^/]+)/([^/]+)$")
          local argv = { "gh", "api", "graphql", "--hostname", identity.hostname,
            "-f", "query=" .. QUERY, "-f", "owner=" .. owner, "-f", "name=" .. name,
            "-f", "ref=refs/heads/" .. identity.head_branch }
          local collect = reads.collection("associatedPullRequests", function(node)
            local item = candidate(node, identity.hostname)
            return item.repository:lower() .. "/" .. item.number, item
          end)
          local function page(cursor)
            local args = vim.list_extend(vim.deepcopy(argv), cursor and { "-f", "cursor=" .. cursor } or {})
            command(args, { GH_HOST = identity.hostname, GH_PROMPT_DISABLED = "1" }, function(json)
              local data = vim.json.decode(json)
              assert(type(data) == "table" and data.errors == nil, "GitHub returned invalid or partial data")
              assert(type(data.data) == "table" and type(data.data.repository) == "table", "GitHub repository unavailable or inaccessible")
              local raw_repo = data.data.repository
              assert(repository(raw_repo, identity.hostname):lower() == identity.repository:lower(), "Head repository identity changed")
              if raw_repo.ref == vim.NIL and not cursor then done({}); return end -- Unpushed/missing remote branch.
              assert(type(raw_repo.ref) == "table", "Missing remote branch data")
              local next_cursor, associated = collect(raw_repo.ref.associatedPullRequests)
              if next_cursor then page(next_cursor); return end
              local candidates = vim.tbl_filter(function(item)
                return item.head_repository:lower() == identity.repository:lower() and item.head_branch == identity.head_branch
              end, associated)
              table.sort(candidates, function(a, b)
                if a.repository:lower() == b.repository:lower() then return a.number < b.number end
                return a.repository:lower() < b.repository:lower()
              end)
              done(candidates)
            end)
          end
          page()
        end)
      end)
    end)
    return handle
  end
  return client
end
return M
