-- Selected query/field mapping and asynchronous gh handling adapted from
-- Atlas.nvim fb40953462ff922c1084f1338072588c6e0eb0bf. See ATLAS_ATTRIBUTION.md.
-- This module has no mutation operations and owns no private annotation state.
local M = {}
local reads = require("agent_review.github_request")
local function object(value) return type(value) == "table" and value or {} end
local function value(item) return item ~= vim.NIL and item or nil end
local function text(item) return type(item) == "string" and item:find("%S") ~= nil end
local published_states = { APPROVED = true, CHANGES_REQUESTED = true, COMMENTED = true, DISMISSED = true }
local MESSAGE = [[id databaseId body url createdAt updatedAt author{login __typename}
  viewerCanUpdate viewerCanDelete]]
local queries = {
  ReviewPR = [[query ReviewPR($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){
    id pullRequest(number:$number){id number title url baseRefOid headRefOid headRepository{nameWithOwner}}}}]],
  ReviewThreads = [[query ReviewThreads($owner:String!,$name:String!,$number:Int!,$cursor:String){
    repository(owner:$owner,name:$name){pullRequest(number:$number){reviewThreads(first:100,after:$cursor){
    totalCount pageInfo{hasNextPage endCursor} nodes{id isResolved isOutdated viewerCanResolve resolvedBy{login}
    subjectType diffSide startDiffSide path line startLine originalLine originalStartLine}}}}}]],
  ReviewMessages = [[query ReviewMessages($id:ID!,$cursor:String){node(id:$id){... on PullRequestReviewThread{
    comments(first:100,after:$cursor){totalCount pageInfo{hasNextPage endCursor} nodes{]] .. MESSAGE .. [[
    replyTo{id} commit{oid} originalCommit{oid} pullRequestReview{id state}}}}}}]],
  ReviewDiscussion = [[query ReviewDiscussion($owner:String!,$name:String!,$number:Int!,$cursor:String){
    repository(owner:$owner,name:$name){pullRequest(number:$number){comments(first:100,after:$cursor){
    totalCount pageInfo{hasNextPage endCursor} nodes{]] .. MESSAGE .. [[}}}}}]],
  ReviewSummaries = [[query ReviewSummaries($owner:String!,$name:String!,$number:Int!,$cursor:String){
    repository(owner:$owner,name:$name){pullRequest(number:$number){reviews(first:100,after:$cursor){
    totalCount pageInfo{hasNextPage endCursor} nodes{id body url state submittedAt updatedAt commit{oid}
    author{login __typename}}}}}}]],
}

local function parse_url(url)
  if type(url) ~= "string" then return nil, "Use an explicit https://HOST/OWNER/REPO/pull/NUMBER URL" end
  local host, owner, name, number = url:match("^https://([%w%.%-]+)/([%w_.%-]+)/([%w_.%-]+)/pull/(%d+)/?$")
  if not host or tonumber(number) < 1 then return nil, "Invalid pull request URL" end
  return { hostname = host:lower(), repository = owner .. "/" .. name, owner = owner, name = name, number = tonumber(number) }
end

local function timestamp(item)
  if type(item) ~= "string" then return false end
  local suffix = item:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%d(.*)$")
  if not suffix then return false end
  local zone = suffix:gsub("^%.%d+", "")
  return zone == "Z" or zone:match("^[+-]%d%d:%d%d$") ~= nil
end

local function message(node)
  assert(type(node.body) == "string", "Invalid GitHub message")
  if node.replyTo ~= nil and node.replyTo ~= vim.NIL then
    assert(text(object(node.replyTo).id), "missing reply identity")
  end
  local author = object(node.author)
  return {
    id = node.id, database_id = value(node.databaseId), body = node.body, url = value(node.url),
    author = { login = value(author.login) or "[deleted]", kind = value(author.__typename) or "Unknown" },
    created_at = value(node.createdAt) or value(node.submittedAt), updated_at = value(node.updatedAt),
    review_id = value(object(node.pullRequestReview).id), review_state = value(object(node.pullRequestReview).state),
    reply_to = value(object(node.replyTo).id), commit = value(object(node.commit).oid),
    original_commit = value(object(node.originalCommit).oid),
    permissions = { update = node.viewerCanUpdate == true, delete = node.viewerCanDelete == true },
  }
end

-- runner(argv, vim.system options, callback) -> process with kill().
function M.new(opts)
  opts = opts or {}
  local runner = opts.runner or vim.system
  local client = {}
  function client.discover(options, callback)
    return require("agent_review.github_discovery").new({ runner = runner }).discover(options, callback)
  end
  function client.map(snapshot, callback)
    return require("agent_review.github_mapping").prepare(snapshot, callback)
  end
  function client.load(url, options, callback)
    options = options or {}
    local identity, err = parse_url(url)
    local command, done, handle = reads.new(runner, options, callback)
    if not identity then
      vim.schedule(function() done(nil, err) end)
      return handle
    end
    local function request(operation, variables, consume)
      local argv = { "gh", "api", "graphql", "--hostname", identity.hostname, "-f", "query=" .. queries[operation] }
      if operation ~= "ReviewMessages" then
        vim.list_extend(argv, { "-f", "owner=" .. identity.owner, "-f", "name=" .. identity.name,
          "-F", "number=" .. identity.number })
      end
      for key, item in pairs(variables or {}) do vim.list_extend(argv, { "-f", key .. "=" .. item }) end
      command(argv, { GH_HOST = identity.hostname, GH_PROMPT_DISABLED = "1" }, function(stdout)
        local ok, decoded = pcall(vim.json.decode, stdout)
        if not ok or type(decoded) ~= "table" or decoded.errors ~= nil then
          local reason = type(decoded) == "table" and vim.inspect(decoded.errors) or "invalid JSON"
          done(nil, "GitHub returned invalid or partial data: " .. reason)
          return
        end
        consume(object(decoded.data))
      end)
    end
    local function pr(data)
      local repo = object(data.repository)
      local raw = repo.pullRequest
      assert(type(raw) == "table", "pull request unavailable or inaccessible")
      return raw, repo
    end
    local function pages(operation, field, variables, completed)
      local collect = reads.collection(field, function(node)
        assert(type(node) == "table" and text(node.id), "invalid remote identity")
        return node.id
      end)
      local function page(cursor)
        local args = vim.tbl_extend("force", {}, variables or {}, cursor and { cursor = cursor } or {})
        request(operation, args, function(data)
          local raw = operation == "ReviewMessages" and object(data.node) or pr(data)
          local next_cursor, nodes = collect(raw[field])
          if next_cursor then page(next_cursor) else completed(nodes) end
        end)
      end
      page()
    end
    -- Inline comments and summaries are read separately. Only an explicit
    -- PENDING review can be omitted; missing or conflicting evidence fails the read.
    local review_states = {}
    local function published(review)
      assert(type(review) == "table", "missing review visibility")
      assert(text(review.id), "missing review identity")
      local state = review.state
      assert(state == "PENDING" or published_states[state], "invalid review visibility")
      assert(not review_states[review.id] or review_states[review.id] == state, "review changed while loading; refresh again")
      review_states[review.id] = state
      return state ~= "PENDING"
    end
    local snapshot = { pr = vim.deepcopy(identity), threads = {} }
    local function finish()
      request("ReviewPR", {}, function(raw_data)
        local raw, repo = pr(raw_data)
        assert(raw.id == snapshot.pr.id and repo.id == snapshot.pr.repository_id
          and raw.headRefOid == snapshot.pr.head_oid and raw.baseRefOid == snapshot.pr.base_oid,
          "PR revisions changed while loading; refresh again")
        snapshot.completed_at = os.date("!%Y-%m-%dT%H:%M:%SZ")
        done(snapshot)
      end)
    end
    local function summaries()
      pages("ReviewSummaries", "reviews", {}, function(nodes)
        for _, node in ipairs(nodes) do
          if published(node) then
            assert(timestamp(node.submittedAt), "missing or invalid submittedAt for published review")
            local msg = message(node)
            snapshot.threads[#snapshot.threads + 1] = { id = node.id, kind = "review", review_state = node.state,
              url = msg.url, messages = { msg } }
          else
            assert(node.submittedAt == nil or node.submittedAt == vim.NIL, "unexpected submittedAt for pending review")
          end
        end
        finish()
      end)
    end
    local function discussion()
      pages("ReviewDiscussion", "comments", {}, function(nodes)
        for _, node in ipairs(nodes) do
          local msg = message(node)
          snapshot.threads[#snapshot.threads + 1] = { id = node.id, kind = "discussion", url = msg.url, messages = { msg } }
        end
        summaries()
      end)
    end
    request("ReviewPR", {}, function(data)
      local raw, repo = pr(data)
      assert(text(raw.id) and text(repo.id) and text(raw.headRefOid) and text(raw.baseRefOid), "missing revision identity")
      local returned = assert(parse_url(raw.url), "missing PR URL")
      assert(returned.hostname == identity.hostname and returned.repository:lower() == identity.repository:lower()
        and returned.number == identity.number and raw.number == identity.number and text(raw.title), "PR identity mismatch")
      snapshot.pr.id, snapshot.pr.repository_id = raw.id, repo.id
      snapshot.pr.title, snapshot.pr.url = raw.title, raw.url
      snapshot.pr.head_oid, snapshot.pr.base_oid = raw.headRefOid, raw.baseRefOid
      snapshot.pr.head_repository = value(object(raw.headRepository).nameWithOwner)
      pages("ReviewThreads", "reviewThreads", {}, function(nodes)
        local index = 0
        local function next_thread()
          index = index + 1
          local node = nodes[index]
          if not node then discussion(); return end
          assert(type(node.isResolved) == "boolean", "missing or invalid thread isResolved")
          assert(type(node.isOutdated) == "boolean", "missing or invalid thread isOutdated")
          assert(node.subjectType == "LINE" or node.subjectType == "FILE", "missing or invalid thread subjectType")
          assert(text(node.path), "missing thread path")
          if node.subjectType == "LINE" then
            assert(node.diffSide == "LEFT" or node.diffSide == "RIGHT", "missing or invalid thread diffSide")
          end
          pages("ReviewMessages", "comments", { id = node.id }, function(comments)
            assert(#comments > 0, "review thread has no comments")
            local messages = {}
            for _, comment in ipairs(comments) do
              if published(comment.pullRequestReview) then
                messages[#messages + 1] = message(comment)
              end
            end
            if #messages > 0 then
              snapshot.threads[#snapshot.threads + 1] = {
                id = node.id, kind = node.subjectType == "FILE" and "file" or "inline", messages = messages,
                resolved = node.isResolved, outdated = node.isOutdated,
                resolved_by = value(object(node.resolvedBy).login), permissions = { resolve = node.viewerCanResolve == true },
                url = messages[1].url,
                location = { path = value(node.path), side = node.diffSide == "LEFT" and "old" or node.diffSide == "RIGHT" and "new" or nil,
                  start_side = value(node.startDiffSide), line = value(node.line), start_line = value(node.startLine),
                  original_line = value(node.originalLine), original_start_line = value(node.originalStartLine) },
              }
            end
            next_thread()
          end)
        end
        next_thread()
      end)
    end)
    return handle
  end
  return client
end
return M
