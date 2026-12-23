local M = {}

local render = require("agent_review.render")
local contexts = require("agent_review.context")
local target_util = require("agent_review.target")

-- The v1 wire contract addresses code files, not feedback buffers. All IDs,
-- session IDs, and `all` queries belong to the ordinary store, regardless of
-- focus. Retain its instances rather than the current-buffer proxies.
local store = contexts.ordinary()
local state = store.state
local sessions = store.sessions

local valid_kinds = { note = true, question = true, suggestion = true, issue = true, praise = true }
local valid_sides = { working = true, old = true, new = true, file = true, hunk = true }
local valid_statuses = { open = true, acknowledged = true, resolved = true, stale = true }

local function failure(message, index, field)
  return {
    ok = false,
    error = message,
    index = index,
    field = field,
  }
end

local function positive_integer(value)
  return type(value) == "number" and value >= 1 and value % 1 == 0
end

local function normalized_root(root)
  if root == nil then
    return nil
  end
  return vim.fs.normalize(vim.fn.fnamemodify(root, ":p")):gsub("/$", "")
end

local function normalized_file(file, root)
  file = vim.fs.normalize(file)
  if root and vim.startswith(file, root .. "/") then
    return file:sub(#root + 2)
  end
  return file
end

local function code_context(bufnr)
  if contexts.metadata(bufnr) then return nil end
  return target_util.context_for_buffer(bufnr)
end

local function default_context()
  local current = code_context(vim.api.nvim_get_current_buf())
  if current and current.path then return current end

  -- Match UI target discovery, but never infer code defaults from feedback.
  -- No visible code target means no default session, not all code sessions.
  local best, latest = nil, -1
  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(winid) then
      local bufnr = vim.api.nvim_win_get_buf(winid)
      local candidate = code_context(bufnr)
      if candidate and candidate.path then
        local info = vim.fn.getbufinfo(bufnr)[1]
        local lastused = info and info.lastused or 0
        if lastused > latest then
          best, latest = candidate, lastused
        end
      end
    end
  end
  return best
end

local function current_session()
  local context = default_context()
  if not context or not context.path then
    return nil
  end
  local workspace = require("agent_review.scope").key(context.root, context.path)
  return sessions.current(workspace)
end

local function find_target_buffer(annotation)
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(bufnr) then
      local context = code_context(bufnr)
      local same_revision = annotation.target.side == "working"
        or (context and annotation.revision.selected_expression == context.selected_revision)
      if context
        and (context.root or "") == (annotation.root or "")
        and context.path == annotation.target.file
        and context.side == annotation.target.side
        and same_revision then
        return bufnr
      end
    end
  end

  if annotation.target.side ~= "working" then
    return nil
  end
  local path = annotation.root and (annotation.root .. "/" .. annotation.target.file) or annotation.target.file
  path = vim.fs.normalize(vim.fn.fnamemodify(path, ":p"))
  if vim.fn.filereadable(path) ~= 1 then
    return nil
  end
  local existing = vim.fn.bufnr(path)
  if existing >= 0 and contexts.metadata(existing) then return nil end
  local bufnr = existing >= 0 and existing or vim.fn.bufadd(path)
  vim.fn.bufload(bufnr)
  local cleanup = existing < 0 and function()
    pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
  end or nil
  return bufnr, cleanup
end

local function validate_comment(comment, index, defaults, batch_ids)
  if type(comment) ~= "table" then
    return nil, failure("comment must be an object", index)
  end
  if comment.id ~= nil and (type(comment.id) ~= "string" or comment.id == "" or comment.id:find("%s")) then
    return nil, failure("id must be a non-empty string without whitespace", index, "id")
  end
  if state.is_github_id(comment.id) then
    return nil, failure("Remote IDs are reserved for read-only GitHub records", index, "id")
  end
  if comment.id and (batch_ids[comment.id] or state.get(comment.id)) then
    return nil, failure("annotation id already exists: " .. comment.id, index, "id")
  end
  if type(comment.body) ~= "string" or vim.trim(comment.body) == "" then
    return nil, failure("body must be a non-empty string", index, "body")
  end
  if #comment.body > 100000 then
    return nil, failure("body exceeds 100000 bytes", index, "body")
  end

  local wire_target = comment.target
  if type(wire_target) ~= "table" then
    return nil, failure("target must be an object", index, "target")
  end
  if type(wire_target.file) ~= "string" or wire_target.file == "" or wire_target.file:find("%z") then
    return nil, failure("target.file must be a non-empty path", index, "target.file")
  end

  local side = wire_target.side or "working"
  if not valid_sides[side] then
    return nil, failure("unsupported target.side: " .. tostring(side), index, "target.side")
  end
  local start_line = wire_target.startLine
  local end_line = wire_target.endLine or start_line
  if not positive_integer(start_line) then
    return nil, failure("target.startLine must be a positive integer", index, "target.startLine")
  end
  if not positive_integer(end_line) or end_line < start_line then
    return nil, failure("target.endLine must be an integer at or after startLine", index, "target.endLine")
  end

  local start_col = wire_target.startCol
  local end_col = wire_target.endCol
  if (start_col == nil) ~= (end_col == nil) then
    return nil, failure("target.startCol and target.endCol must be provided together", index, "target")
  end
  if start_col ~= nil then
    if not positive_integer(start_col) or not positive_integer(end_col) then
      return nil, failure("target columns must be positive integers", index, "target")
    end
    if start_line == end_line and end_col < start_col then
      return nil, failure("target.endCol must be at or after startCol on one line", index, "target.endCol")
    end
  end
  local encoding = wire_target.columnEncoding or "utf-8-byte"
  if encoding ~= "utf-8-byte" then
    return nil, failure("only utf-8-byte columns are currently supported", index, "target.columnEncoding")
  end

  local kind = comment.kind or "note"
  local status = comment.status or "open"
  if not valid_kinds[kind] then
    return nil, failure("unsupported kind: " .. tostring(kind), index, "kind")
  end
  if not valid_statuses[status] then
    return nil, failure("unsupported status: " .. tostring(status), index, "status")
  end

  local root_value = comment.root or defaults.root
  if root_value ~= nil and type(root_value) ~= "string" then
    return nil, failure("root must be a path string", index, "root")
  end
  local root = normalized_root(root_value)
  local revision = comment.revision or {}
  if type(revision) ~= "table" then
    return nil, failure("revision must be an object", index, "revision")
  end
  local selected_revision = revision.selectedExpression or (side == "working" and "WORKING" or nil)
  if side ~= "working" and (type(selected_revision) ~= "string" or selected_revision == "") then
    return nil, failure("non-working targets require revision.selectedExpression", index, "revision.selectedExpression")
  end

  local author_name = type(comment.author) == "table" and comment.author.name or defaults.author
  if type(author_name) ~= "string" or author_name == "" then
    return nil, failure("author name must be a non-empty string", index, "author.name")
  end

  local requested_session = comment.sessionId or defaults.session_id
  if requested_session ~= nil and (type(requested_session) ~= "string" or requested_session == "") then
    return nil, failure("sessionId must be a non-empty string", index, "sessionId")
  end

  local now = os.date("!%Y-%m-%dT%H:%M:%SZ")
  local annotation = {
    id = comment.id,
    _requested_session_id = requested_session,
    author = {
      kind = "agent",
      name = author_name,
    },
    body = vim.trim(comment.body),
    kind = kind,
    status = status,
    freshness = "fresh",
    root = root,
    host = "rpc",
    revision = {
      backend = revision.backend or defaults.backend,
      base_expression = revision.baseExpression,
      target_expression = revision.targetExpression,
      selected_expression = selected_revision,
    },
    target = {
      file = normalized_file(wire_target.file, root),
      side = side,
      start_line = start_line,
      start_col = start_col,
      end_line = end_line,
      end_col = end_col,
      selection = start_col and "character" or "line",
      column_encoding = encoding,
    },
    anchor = type(comment.anchor) == "table" and vim.deepcopy(comment.anchor) or nil,
    created_at = now,
    updated_at = now,
  }

  if requested_session then
    local session = sessions.get(requested_session)
    if not session then
      return nil, failure("session not found: " .. requested_session, index, "sessionId")
    end
    if session.workspace ~= require("agent_review.scope").for_annotation(annotation) then
      return nil, failure("session does not match the annotation workspace", index, "sessionId")
    end
  end

  local bufnr, cleanup_buffer = find_target_buffer(annotation)
  if bufnr then
    local line_count = vim.api.nvim_buf_line_count(bufnr)
    if end_line > line_count then
      if cleanup_buffer then cleanup_buffer() end
      return nil, failure("target line range exceeds the loaded buffer", index, "target.endLine")
    end
    if start_col then
      local start_text = vim.api.nvim_buf_get_lines(bufnr, start_line - 1, start_line, false)[1] or ""
      local end_text = vim.api.nvim_buf_get_lines(bufnr, end_line - 1, end_line, false)[1] or ""
      if start_col > #start_text + 1 or end_col > #end_text + 1 then
        if cleanup_buffer then cleanup_buffer() end
        return nil, failure("target column range exceeds the loaded buffer", index, "target")
      end
    end
  end
  if not annotation.anchor and bufnr then
    annotation.anchor = target_util.anchor_for_buffer(bufnr, annotation.target)
  end
  if cleanup_buffer then
    cleanup_buffer()
  end
  if comment.id then
    batch_ids[comment.id] = true
  end
  return annotation
end

local function serialize(annotation)
  return {
    id = annotation.id,
    sessionId = annotation.session_id,
    author = vim.deepcopy(annotation.author),
    body = annotation.body,
    kind = annotation.kind,
    status = annotation.status,
    freshness = annotation.freshness,
    root = annotation.root,
    revision = {
      backend = annotation.revision.backend,
      baseExpression = annotation.revision.base_expression,
      targetExpression = annotation.revision.target_expression,
      selectedExpression = annotation.revision.selected_expression,
    },
    target = {
      file = annotation.target.file,
      side = annotation.target.side,
      startLine = annotation.target.start_line,
      startCol = annotation.target.start_col,
      endLine = annotation.target.end_line,
      endCol = annotation.target.end_col,
      columnEncoding = annotation.target.column_encoding,
    },
    anchor = vim.deepcopy(annotation.anchor),
    createdAt = annotation.created_at,
    updatedAt = annotation.updated_at,
  }
end

function M.apply(payload)
  if type(payload) ~= "table" then
    return failure("payload must be an object")
  end
  if payload.schemaVersion ~= nil and payload.schemaVersion ~= 1 then
    return failure("unsupported schemaVersion: " .. tostring(payload.schemaVersion), nil, "schemaVersion")
  end
  if not vim.islist(payload.comments) or #payload.comments == 0 then
    return failure("comments must be a non-empty array", nil, "comments")
  end
  if #payload.comments > 500 then
    return failure("a batch may contain at most 500 comments", nil, "comments")
  end

  local context = default_context()
  local defaults = {
    root = payload.root or (context and context.root),
    backend = payload.backend or (context and context.backend) or "files",
    author = payload.author or "agent",
    session_id = payload.sessionId,
  }
  local pending = {}
  local batch_ids = {}
  for index, comment in ipairs(payload.comments) do
    local annotation, err = validate_comment(comment, index, defaults, batch_ids)
    if not annotation then
      return err
    end
    table.insert(pending, annotation)
  end

  local ids = {}
  for _, annotation in ipairs(pending) do
    local session, session_err = sessions.assign(annotation, annotation._requested_session_id)
    if not session then
      return failure(session_err)
    end
    annotation._requested_session_id = nil
    state.add(annotation)
    table.insert(ids, annotation.id)
  end
  render.refresh_visible()
  return { ok = true, count = #ids, ids = ids }
end

local function validate_ids(payload)
  if type(payload) ~= "table" or not vim.islist(payload.ids) or #payload.ids == 0 then
    return nil, failure("ids must be a non-empty array", nil, "ids")
  end
  if #payload.ids > 500 then
    return nil, failure("a batch may contain at most 500 ids", nil, "ids")
  end

  local annotations = {}
  local seen = {}
  for index, id in ipairs(payload.ids) do
    if type(id) ~= "string" or id == "" then
      return nil, failure("id must be a non-empty string", index, "ids")
    end
    if seen[id] then
      return nil, failure("duplicate id in batch: " .. id, index, "ids")
    end
    local annotation = state.get(id)
    if not annotation then
      return nil, failure(state.is_github_id(id)
        and "GitHub records are read-only; v1 RPC only mutates private annotations"
        or ("annotation not found: " .. id), index, "ids")
    end
    seen[id] = true
    table.insert(annotations, annotation)
  end
  return annotations
end

function M.update(payload)
  if type(payload) ~= "table" or not vim.islist(payload.updates) or #payload.updates == 0 then
    return failure("updates must be a non-empty array", nil, "updates")
  end
  if #payload.updates > 500 then
    return failure("a batch may contain at most 500 updates", nil, "updates")
  end

  local pending = {}
  local seen = {}
  for index, update in ipairs(payload.updates) do
    if type(update) ~= "table" then
      return failure("update must be an object", index, "updates")
    end
    if type(update.id) ~= "string" or update.id == "" then
      return failure("update.id must be a non-empty string", index, "id")
    end
    if seen[update.id] then
      return failure("duplicate id in batch: " .. update.id, index, "id")
    end
    local annotation = state.get(update.id)
    if not annotation then
      return failure(state.is_github_id(update.id)
        and "GitHub records are read-only; v1 RPC only mutates private annotations"
        or ("annotation not found: " .. update.id), index, "id")
    end
    if update.body == nil and update.kind == nil and update.status == nil then
      return failure("update must include body, kind, or status", index, "updates")
    end

    if update.body ~= nil and type(update.body) ~= "string" then
      return failure("body must be a string", index, "body")
    end
    local body = update.body ~= nil and vim.trim(update.body) or annotation.body
    local kind = update.kind ~= nil and update.kind or annotation.kind
    local status = update.status ~= nil and update.status or annotation.status
    if body == "" or #body > 100000 then
      return failure("body must contain between 1 and 100000 bytes", index, "body")
    end
    if type(kind) ~= "string" or not valid_kinds[kind] then
      return failure("unsupported kind: " .. tostring(kind), index, "kind")
    end
    if type(status) ~= "string" or not valid_statuses[status] then
      return failure("unsupported status: " .. tostring(status), index, "status")
    end

    seen[update.id] = true
    table.insert(pending, { annotation = annotation, body = body, kind = kind, status = status })
  end

  local ids = {}
  local now = os.date("!%Y-%m-%dT%H:%M:%SZ")
  for _, update in ipairs(pending) do
    update.annotation.body = update.body
    update.annotation.kind = update.kind
    update.annotation.status = update.status
    update.annotation.updated_at = now
    table.insert(ids, update.annotation.id)
  end
  state.changed()
  render.refresh_visible()
  return { ok = true, count = #ids, ids = ids }
end

function M.resolve(payload)
  local annotations, err = validate_ids(payload)
  if not annotations then
    return err
  end

  local ids = {}
  local now = os.date("!%Y-%m-%dT%H:%M:%SZ")
  for _, annotation in ipairs(annotations) do
    annotation.status = "resolved"
    annotation.updated_at = now
    table.insert(ids, annotation.id)
  end
  state.changed()
  render.refresh_visible()
  return { ok = true, count = #ids, ids = ids }
end

function M.remove(payload)
  local annotations, err = validate_ids(payload)
  if not annotations then
    return err
  end

  local ids = {}
  for _, annotation in ipairs(annotations) do
    state.remove(annotation.id)
    table.insert(ids, annotation.id)
  end
  for _, annotation in ipairs(annotations) do
    render.remove(annotation)
  end
  return { ok = true, count = #ids, ids = ids }
end

function M.refresh()
  vim.cmd("checktime")
  local seen = {}
  for _, winid in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_win_is_valid(winid) then
      local bufnr = vim.api.nvim_win_get_buf(winid)
      if not seen[bufnr] and not contexts.metadata(bufnr) then
        seen[bufnr] = true
        render.revalidate_buffer(bufnr)
      end
    end
  end
  store.persistence.schedule_save()
  return { ok = true, count = #state.list() }
end

function M.list(payload)
  payload = payload or {}
  local source
  if payload.all then
    source = state.list()
  elseif payload.sessionId then
    source = sessions.annotations(payload.sessionId)
  else
    local session = current_session()
    source = session and sessions.annotations(session.id) or {}
  end
  local comments = {}
  for _, annotation in ipairs(source) do
    table.insert(comments, serialize(annotation))
  end
  return { ok = true, schemaVersion = 1, comments = comments }
end

function M.context()
  local context = default_context()
  local session = current_session()
  return {
    ok = true,
    schemaVersion = 1,
    server = vim.v.servername,
    session = session and {
      id = session.id,
      name = session.name,
      status = session.status,
      baseRevision = session.base_revision,
      targetRevision = session.target_revision,
    } or vim.NIL,
    current = context and {
      root = context.root,
      backend = context.backend,
      file = context.path,
      side = context.side,
      selectedRevision = context.selected_revision,
    } or vim.NIL,
  }
end

-- Unlike private annotation defaults, GitHub reads never search other windows.
-- A discussion viewer must still belong to its owner's active checkout and PR.
local function github_source()
  local bufnr = vim.api.nvim_get_current_buf()
  if contexts.metadata(bufnr) then return nil, "GitHub review is unavailable in Pi feedback buffers" end
  local viewer = vim.b[bufnr].agent_review_github
  local picker_session = vim.b[bufnr].agent_review_picker_session
  if viewer ~= nil then
    if type(viewer) ~= "table" or not positive_integer(viewer.owner_win)
      or not vim.api.nvim_win_is_valid(viewer.owner_win)
      or vim.api.nvim_win_get_tabpage(viewer.owner_win) ~= vim.api.nvim_get_current_tabpage() then
      return nil, "GitHub discussion owner is no longer available"
    end
    bufnr = vim.api.nvim_win_get_buf(viewer.owner_win)
  end
  local workspace, context = require("agent_review.scope").github(bufnr, viewer and viewer.owner_win)
  if not workspace then return nil, "Open the checkout with the active review session" end
  local session = sessions.active(workspace)
  if not session or session.status ~= "active" or session.workspace ~= workspace or session.root ~= context.root
    or (viewer and viewer.session_id ~= session.id) or (picker_session and picker_session ~= session.id) then
    return nil, "No matching active review session for this checkout"
  end
  local snapshot = state.github_snapshot(session.id)
  if not snapshot or snapshot.root ~= session.root then return nil, "No cached PR for this session and checkout" end
  if viewer and (not vim.deep_equal(viewer.expected_pr, snapshot.pr)
    or (not viewer.report and not vim.iter(snapshot.threads):any(function(thread) return thread.id == viewer.thread_id end))) then
    return nil, "Cached PR changed; reopen the GitHub discussion"
  end
  return { id = session.id, snapshot = snapshot }
end

local function github_thread(origin, thread, full)
  local location = thread.location
  local result = {
    id = thread.id, kind = thread.kind, author = vim.deepcopy(thread.messages[1].author),
    url = thread.url or origin.snapshot.pr.url, messageCount = #thread.messages, reviewState = thread.review_state,
    resolved = thread.resolved, resolvedBy = thread.resolved_by, outdated = thread.outdated,
    addressed = state.github_addressed(origin.id, thread.id) == true,
    location = location and {
      path = location.path, side = location.side, startSide = location.start_side,
      line = location.line, startLine = location.start_line,
      originalLine = location.original_line, originalStartLine = location.original_start_line,
    },
  }
  if full then
    result.messages = {}
    for _, message in ipairs(thread.messages) do
      result.messages[#result.messages + 1] = {
        id = message.id, author = vim.deepcopy(message.author), url = message.url, body = message.body,
        createdAt = message.created_at, updatedAt = message.updated_at, replyTo = message.reply_to,
        reviewId = message.review_id, reviewState = message.review_state,
        commit = message.commit, originalCommit = message.original_commit,
      }
    end
  end
  return result
end

local function github_request(request)
  local full = request.operation == "github.show"
  local payload = request.payload
  if payload == nil then payload = vim.empty_dict() end
  if type(payload) ~= "table" or vim.islist(payload) then return failure("payload must be an object") end
  for key in pairs(request) do
    if key ~= "operation" and key ~= "payload" and key ~= "schemaVersion" then
      return failure("unsupported GitHub request field", nil, key)
    end
  end
  if request.operation == "github.report.save" then
    if request.schemaVersion ~= nil and request.schemaVersion ~= 1 then return failure("unsupported schemaVersion") end
    local origin, err = github_source()
    if not origin then return failure(err) end
    local ok, reason = require("agent_review.github_report").save(origin.id, payload)
    if not ok then return failure(reason) end
    vim.schedule(function() require("agent_review.github_report_ui").saved(origin.id, origin.snapshot) end)
    return { ok = true, schemaVersion = 1, sessionId = origin.id, token = payload.token }
  end
  for key in pairs(payload) do
    if key ~= "schemaVersion" and not (full and key == "ids") then
      return failure("unsupported GitHub payload field", nil, key)
    end
  end
  if (request.schemaVersion ~= nil and request.schemaVersion ~= 1)
    or (payload.schemaVersion ~= nil and payload.schemaVersion ~= 1) then
    return failure("unsupported schemaVersion", nil, "schemaVersion")
  end
  if full and (not vim.islist(payload.ids) or #payload.ids == 0 or #payload.ids > 500) then
    return failure("ids must be an array of 1 to 500 thread IDs", nil, "ids")
  end

  local origin, err = github_source()
  if not origin then return failure(err) end
  local snapshot = origin.snapshot
  local source = snapshot.threads
  if full then
    local by_id = {}
    for _, thread in ipairs(source) do by_id[thread.id] = thread end
    source = {}
    local seen = {}
    for index, id in ipairs(payload.ids) do
      if type(id) ~= "string" or id == "" or id:find("[%s%c]") or id:sub(1, 1) == "-" then
        return failure("invalid GitHub thread ID", index, "ids")
      end
      if seen[id] then return failure("duplicate GitHub thread ID", index, "ids") end
      if not by_id[id] then return failure("GitHub thread not found in this session", index, "ids") end
      seen[id], source[index] = true, by_id[id]
    end
  end
  local threads = {}
  for index, thread in ipairs(source) do threads[index] = github_thread(origin, thread, full) end
  local pr = snapshot.pr
  local comparison = type(snapshot.comparison) == "table" and snapshot.comparison or nil
  local status, reason = require("agent_review.github_report").inspect(origin.id)
  if not status then return failure(reason) end
  return {
    ok = true, schemaVersion = 1, origin = "github", sessionId = origin.id, root = snapshot.root,
    token = status.token, assessment = request.operation == "github.report" and status or nil,
    cached = true, completedAt = snapshot.completed_at,
    pr = {
      hostname = pr.hostname, repository = pr.repository, repositoryId = pr.repository_id,
      id = pr.id, number = pr.number, title = pr.title, url = pr.url, headRepository = pr.head_repository,
      baseOid = pr.base_oid, headOid = pr.head_oid,
    },
    comparison = comparison and {
      baseOid = comparison.base_oid, headOid = comparison.head_oid, unavailableReason = comparison.unavailable_reason,
    },
    threads = threads,
  }
end

function M.dispatch(request)
  if type(request) ~= "table" then
    return failure("request must be an object")
  end
  if request.operation == "apply" then
    return M.apply(request.payload or request)
  elseif request.operation == "update" then
    return M.update(request.payload or request)
  elseif request.operation == "resolve" then
    return M.resolve(request.payload or request)
  elseif request.operation == "remove" then
    return M.remove(request.payload or request)
  elseif request.operation == "refresh" then
    return M.refresh()
  elseif request.operation == "list" then
    return M.list(request.payload or {})
  elseif request.operation == "context" then
    return M.context()
  elseif request.operation == "github.list" or request.operation == "github.show"
    or request.operation == "github.report" or request.operation == "github.report.save" then
    return github_request(request)
  end
  return failure("unsupported operation: " .. tostring(request.operation), nil, "operation")
end

return M
