-- UI orchestration captures the ordinary checkout/session before async work.
local M = {}
local pending, generations, prepared = {}, {}, {}
local function notify(message, level) vim.notify(message, level or vim.log.levels.WARN, { title = "Agent Review" }) end
local function current(opts)
  opts = opts or {}
  local contexts = require("agent_review.context")
  if contexts.metadata(opts.bufnr) then return nil, "GitHub review is unavailable in Pi feedback buffers" end
  local store = contexts.ordinary()
  local workspace = require("agent_review.scope").current(opts.bufnr)
  local session
  if opts.session_id then session = store.sessions.get(opts.session_id)
  else session = store.sessions.current(workspace) end
  if not session then return nil, "Open a code buffer with a review session first" end
  return { store = store, session = session }
end

function M.current(opts)
  local origin = current(opts)
  if not origin then return nil end
  return vim.deepcopy(origin.store.state.github_snapshot(origin.session.id))
end

-- Runtime projections are not annotations and are never persisted/exported.
-- Cached snapshots are rebuilt after restart and after explicit refresh.
function M.maps(session_id, callback)
  local store = require("agent_review.context").ordinary()
  local snapshot = store.state.github_snapshot(session_id)
  if not snapshot then return nil end
  local entry = prepared[session_id]
  if entry and entry.snapshot == snapshot then
    if entry.result then return entry.result end
    if callback then entry.waiting[#entry.waiting + 1] = callback end
    return nil
  end
  if entry and entry.request then entry.request.cancel() end
  entry = { snapshot = snapshot, waiting = callback and { callback } or {} }
  prepared[session_id] = entry
  entry.request = require("agent_review.github").new().map(snapshot, function(result)
    if store.state.github_snapshot(session_id) ~= snapshot or prepared[session_id] ~= entry then return end
    entry.result, entry.request = result, nil
    snapshot.comparison = { base_oid = result.base_oid, head_oid = result.head_oid, unavailable_reason = result.reason }
    store.state.changed()
    for _, done in ipairs(entry.waiting) do done(result) end
    entry.waiting = {}
  end)
  return nil
end

function M.open(url, opts, callback)
  opts = opts or {}
  local origin, err = current(opts)
  if not origin and not opts.session_id and not require("agent_review.context").metadata(opts.bufnr) then
    local session = require("agent_review").session.create()
    if session then origin, err = current(opts) end
  end
  if not origin then
    if callback then callback(false, err) else notify(err) end
    return nil
  end
  local session, store = origin.session, origin.store
  local owner_win, owner_buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  local id = session.id
  generations[id] = (generations[id] or 0) + 1
  local generation = generations[id]
  if pending[id] then pending[id].cancel() end
  local function valid()
    local active = store.sessions.current(session.workspace)
    return generations[id] == generation and active and active.id == id
  end
  local function failure(message)
    if callback then callback(false, message) else notify(message .. "; cached comments retained", vim.log.levels.ERROR) end
  end
  local function load(selected_url)
    if not valid() then return end
    pending[id] = require("agent_review.github").new({ runner = opts.runner }).load(selected_url,
      { cwd = session.root or vim.fs.dirname(session.file) }, function(snapshot, load_error)
      if generations[id] ~= generation then return end
      pending[id] = nil
      if not valid() then failure("Review session changed; result discarded"); return end
      if not snapshot then failure(load_error); return end
      snapshot.root = session.root
      local validated, invalid = require("agent_review.github_cache").validate({ [id] = snapshot }, { [id] = session })
      if not validated then failure(invalid); return end
      store.state.set_github_snapshot(id, validated[id])
      -- Discussion remains readable even when code objects/history are missing.
      local function ready()
        if not valid() then return end
        require("agent_review.render").refresh_visible()
        if callback then callback(true) end
        if opts.picker ~= false and vim.api.nvim_get_current_win() == owner_win and vim.api.nvim_get_current_buf() == owner_buf
          and vim.fn.mode():sub(1, 1) == "n" then
          require("agent_review.picker").open({ _context = store, session = id, _scope = session.workspace })
        end
      end
      if M.maps(id, ready) then ready() end
    end)
  end
  if url then load(url)
  else
    if not session.root then failure("PR discovery requires a Git checkout; use an explicit URL"); return nil end
    pending[id] = require("agent_review.github").new({ runner = opts.runner }).discover({ cwd = session.root, hostname = opts.hostname }, function(candidates, discovery_error)
      if generations[id] ~= generation then return end
      pending[id] = nil
      if not valid() then failure("Review session changed; result discarded"); return end
      if not candidates then failure(discovery_error); return end
      if #candidates == 0 then failure("No published PR found for the current branch"); return end
      if #candidates == 1 then load(candidates[1].url); return end
      if vim.api.nvim_get_current_win() ~= owner_win or vim.api.nvim_get_current_buf() ~= owner_buf then
        failure("Editor focus changed; PR selection cancelled"); return
      end
      vim.ui.select(candidates, { prompt = "Choose GitHub PR (multiple candidates)", format_item = function(candidate)
        return string.format("%s #%d — %s", candidate.repository, candidate.number, candidate.title)
      end }, function(choice)
        if not valid() then return end
        if choice then load(choice.url)
        elseif callback then callback(false, "PR selection cancelled") end
      end)
    end)
  end
  return { cancel = function()
    if generations[id] ~= generation then return end
    generations[id] = generation + 1
    if pending[id] then pending[id].cancel(); pending[id] = nil end
  end }
end

function M.refresh(opts, callback)
  local snapshot = M.current(opts)
  if not snapshot then
    local err = "No cached PR in the active review session; use :AgentReview github open [URL]"
    if callback then callback(false, err) else notify(err) end
    return nil
  end
  return M.open(snapshot.pr.url, opts, callback)
end

function M.clear_cache(opts)
  local origin, err = current(opts)
  if not origin then notify(err); return false end
  local id = origin.session.id
  generations[id] = (generations[id] or 0) + 1
  if pending[id] then pending[id].cancel(); pending[id] = nil end
  if prepared[id] and prepared[id].request then prepared[id].request.cancel() end
  prepared[id] = nil
  origin.store.state.set_github_snapshot(id, nil)
  require("agent_review.render").refresh_visible()
  return true
end

function M.mapping(thread_id, opts, callback)
  local origin, err = current(opts)
  local snapshot = origin and origin.store.state.github_snapshot(origin.session.id)
  if not snapshot then if callback then callback(nil, err or "No cached PR") end; return end
  local function done(result)
    if origin.store.state.github_snapshot(origin.session.id) ~= snapshot then
      callback(nil, "PR changed; mapping discarded"); return
    end
    local mapping = result.threads[thread_id]
    if mapping then callback(vim.deepcopy(mapping)) else callback(nil, "GitHub thread not found") end
  end
  local result = M.maps(origin.session.id, done)
  if result then done(result) end
end

local function same_comparison(a, b)
  return a.hostname == b.hostname and a.repository_id == b.repository_id and a.id == b.id
    and a.head_oid == b.head_oid and a.base_oid == b.base_oid
end

function M.navigate(thread_id, opts, callback)
  opts = opts or {}
  local origin, err = current(opts)
  local snapshot = origin and origin.store.state.github_snapshot(origin.session.id)
  local winid = opts.winid or vim.api.nvim_get_current_win()
  local owner_buf = vim.api.nvim_win_is_valid(winid) and vim.api.nvim_win_get_buf(winid)
  local owner_tick = owner_buf and vim.api.nvim_buf_get_changedtick(owner_buf)
  local finished, invalidated, unsubscribe, session
  local function done(ok, message)
    if finished then return end
    finished = true
    if unsubscribe then unsubscribe() end
    if callback then callback(ok, message) elseif not ok then notify(message) end
  end
  if not origin then done(false, err); return end
  local function valid(allow_refreshed)
    local cached = origin.store.state.github_snapshot(origin.session.id)
    return not invalidated and origin.session.status ~= "archived"
      and origin.store.sessions.current(origin.session.workspace) == origin.session
      and (cached == snapshot or (allow_refreshed and cached and same_comparison(cached.pr, snapshot.pr)))
  end
  if not valid() then
    done(false, "Switch to this session first (restores it if archived): :AgentReview session switch " .. origin.session.id)
    return
  end
  if not snapshot then done(false, "No cached PR"); return end
  if opts.expected_pr and not same_comparison(snapshot.pr, opts.expected_pr) then
    done(false, "PR changed; reopen the discussion before navigating"); return
  end
  local function open(result)
    if finished then return end
    if not valid() then done(false, "Review session or PR changed; navigation cancelled"); return end
    local mapping = result.threads[thread_id]
    if not mapping or not mapping.mapped then done(false, mapping and mapping.reason or "GitHub thread not found"); return end
    if not vim.api.nvim_win_is_valid(winid) or vim.api.nvim_win_get_buf(winid) ~= owner_buf
      or vim.api.nvim_buf_get_changedtick(owner_buf) ~= owner_tick
      or vim.api.nvim_get_current_win() ~= (opts.viewer_win or winid) then
      done(false, "PR or editor focus changed; navigation cancelled"); return
    end
    local ok, diff = pcall(require, "agent_diff")
    if not ok then done(false, "Agent Diff is unavailable; discussion is still readable"); return end
    if opts.viewer_win and vim.api.nvim_win_is_valid(opts.viewer_win) then vim.api.nvim_win_close(opts.viewer_win, false) end
    vim.api.nvim_set_current_win(winid)
    -- Closing an old-side split returns to the surviving modified window.
    local previous = diff.get_session()
    local host = previous and previous.original_win == winid and previous.modified_win or winid
    local function owns_view(candidate)
      local function showing(win, buf)
        return vim.api.nvim_win_is_valid(win) and vim.api.nvim_win_get_buf(win) == buf
      end
      return candidate.host_win == host and showing(host, candidate.modified_buf or candidate.return_buf)
        and (not candidate.original_win or showing(candidate.original_win, candidate.original_buf))
        and vim.fn.mode():sub(1, 1) == "n"
    end
    local locations = require("agent_review.github_mapping")
    local targets = require("agent_review.target")
    session = diff.open_changeset({ root = snapshot.root, files = mapping.historical
        and { { path = mapping.path, old_path = mapping.old_path, status = "M" } } or result.files,
      original_revision = mapping.base_oid, modified_revision = mapping.head_oid,
      focus_file = mapping.path, git_options = locations.read_options(),
      layout = opts.layout or (mapping.target.side == "old" and "side-by-side" or "inline"), explorer = false,
      display_guard = function(candidate)
        -- The first jump belongs to one snapshot. Later file paging can
        -- survive a comments-only refresh of the same immutable comparison.
        local paging = candidate.modified_buf ~= nil
        return (paging or not finished) and valid(paging) and owns_view(candidate)
      end })
    if not session then done(false, "Could not open the PR revision view"); return end
    local attempts, generation = 0, session.generation
    local function positioned()
      if finished then return end
      if session.load_error then done(false, session.load_error); return end
      if diff.get_session() ~= session or not valid() or session.generation ~= generation then
        done(false, "Diff, review session or PR changed; navigation cancelled"); return
      end
      local focus = vim.api.nvim_get_current_win()
      if (focus ~= session.modified_win and focus ~= session.original_win) or not owns_view(session) then
        done(false, "Editor focus changed; navigation cancelled"); return
      end
      local old_inline = mapping.target.side == "old" and session.layout == "inline"
      local target_win = mapping.target.side == "old" and session.original_win or session.modified_win
      local bufnr = mapping.target.side == "old" and session.original_buf or session.modified_buf
      if old_inline and session.original_buf and session.modified_buf then
        local original_context = targets.context_for_buffer(session.original_buf)
        local original = original_context and locations.projection(session.original_buf, original_context)
        local modified = locations.projection(session.modified_buf, targets.context_for_buffer(session.modified_buf))
        local adapter = require("agent_review.agent_diff")
        if session.diff_result.hit_timeout then done(false, "Inline alignment timed out; use a split revision view"); return end
        local descriptor = original and original.project(mapping) and adapter.aligned(session, original, modified)
          and adapter.old_line_descriptor(session.diff_result, mapping.target.start_line,
            vim.api.nvim_buf_line_count(session.modified_buf))
        if descriptor then target_win, bufnr = session.modified_win, session.modified_buf end
        if descriptor and target_win and vim.api.nvim_win_is_valid(target_win) then
          vim.api.nvim_set_current_win(target_win); vim.api.nvim_win_set_cursor(target_win, { descriptor.row + 1, 0 })
          require("agent_review.render").refresh_visible(); done(true); return
        end
      elseif target_win and vim.api.nvim_win_is_valid(target_win) and bufnr and vim.api.nvim_buf_is_valid(bufnr) then
        local context = targets.context_for_buffer(bufnr)
        local target = context and locations.project(mapping, bufnr, context)
        if target then
          vim.api.nvim_set_current_win(target_win); vim.api.nvim_win_set_cursor(target_win, { target.start_line, 0 })
          require("agent_review.render").refresh_visible(); done(true); return
        end
      end
      attempts = attempts + 1
      if attempts >= 150 then done(false, "Revision view could not be verified; thread remains unmapped in this view")
      else vim.defer_fn(positioned, 20) end
    end
    positioned()
  end
  -- A replaced/cleared snapshot can cancel a cold mapping without a callback.
  unsubscribe = origin.store.state.on_change(function()
    if not valid() then
      invalidated = true
      if not session then vim.schedule(function() done(false, "Review session or PR changed; navigation cancelled") end) end
    end
  end)
  local result = M.maps(origin.session.id, open)
  if result then open(result) end
end

function M.thread_state(thread)
  if thread.kind == "inline" or thread.kind == "file" then
    return thread.resolved and "resolved" or "open"
  end
  if thread.kind == "review" then return "review " .. (thread.review_state or "submitted") end
  return "PR discussion"
end

function M.thread()
  local origin, err = current()
  if not origin then notify(err); return false end
  local id = origin.session.id
  local ids = require("agent_review.render").github_threads_at_cursor()
  local snapshot = origin.store.state.github_snapshot(id)
  local match
  for _, thread in ipairs(snapshot and snapshot.threads or {}) do
    if ids[thread.id] then
      if match then
        require("agent_review.picker").open({ session = id, origin = "github", thread_ids = ids,
          title = "GitHub threads on this line" })
        return true
      end
      match = thread
    end
  end
  if not match then
    notify("No GitHub thread on this line. Use :AgentReview list --origin=github to browse discussions.", vim.log.levels.INFO)
    return false
  end
  M.view(snapshot, match, { session_id = id })
  return true
end

function M.view(snapshot, thread, opts)
  opts = opts or {}
  local cached = opts.session_id and prepared[opts.session_id]
  local same_pr = cached and same_comparison(cached.snapshot.pr, snapshot.pr)
  local mapping = same_pr and cached.result and cached.result.threads[thread.id]
  local mapping_label = same_pr and not cached.result and "Checking local revision…"
    or mapping and mapping.mapped and ("Mapped to " .. mapping.selected_oid .. (mapping.historical and " (original file snapshot)" or ""))
    or ("Unmapped: " .. (mapping and mapping.reason or "local revision check unavailable"))
  local lines = {
    string.format("# GitHub · %s #%d — %s", snapshot.pr.repository, snapshot.pr.number, snapshot.pr.title), "",
    "State: " .. M.thread_state(thread) .. (thread.outdated and " · outdated" or ""),
  }
  if thread.location then
    local location = thread.location
    lines[#lines + 1] = string.format("Location: %s · %s · %s–%s (original %s–%s)",
      location.path or "unknown", location.side or "unknown", tostring(location.start_line or location.line or "file"),
      tostring(location.line or "file"), tostring(location.original_start_line or location.original_line or "file"),
      tostring(location.original_line or "file"))
  end
  for _, msg in ipairs(thread.messages) do
    vim.list_extend(lines, { "", "## " .. msg.author.login .. " · " .. (msg.created_at or "unknown time"), "" })
    vim.list_extend(lines, vim.split(msg.body, "\n", { plain = true }))
    if msg.url then lines[#lines + 1] = msg.url end
  end
  vim.list_extend(lines, { "", "## Review details", "PR: " .. snapshot.pr.url, "Thread: " .. (thread.url or snapshot.pr.url),
    "Last complete refresh: " .. snapshot.completed_at, mapping_label,
    "Base tip: " .. snapshot.pr.base_oid, "Head: " .. snapshot.pr.head_oid })
  if snapshot.comparison and snapshot.comparison.base_oid then lines[#lines + 1] = "Comparison merge base: " .. snapshot.comparison.base_oid end
  for _, msg in ipairs(thread.messages) do
    lines[#lines + 1] = msg.author.login .. " · Remote ID: " .. msg.id
    if msg.commit then lines[#lines + 1] = "Commit: " .. msg.commit end
    if msg.original_commit then lines[#lines + 1] = "Original commit: " .. msg.original_commit end
  end
  local bufnr = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
  vim.bo[bufnr].filetype, vim.bo[bufnr].bufhidden, vim.bo[bufnr].modifiable = "markdown", "wipe", false
  vim.b[bufnr].agent_review_github = { session_id = opts.session_id, thread_id = thread.id, owner_win = opts.winid or vim.api.nvim_get_current_win(), expected_pr = vim.deepcopy(snapshot.pr) }
  local width = math.max(1, math.min(100, vim.o.columns - 4))
  local height = math.max(1, math.min(#lines, vim.o.lines - 6))
  local can_navigate = thread.kind == "inline" and (not mapping or mapping.mapped)
  local win = vim.api.nvim_open_win(bufnr, true, { relative = "editor", style = "minimal", border = "rounded",
    title = " GitHub discussion ", width = width, height = height,
    footer = can_navigate and " q / Esc: close   Enter: go to code " or " q / Esc: close ",
    row = math.max(0, math.floor((vim.o.lines - height) / 2) - 1), col = math.max(0, math.floor((vim.o.columns - width) / 2)) })
  for _, key in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", key, function() vim.api.nvim_win_close(win, false) end,
      { buffer = bufnr, nowait = true, desc = "Close GitHub discussion" })
  end
  if can_navigate then
    vim.keymap.set("n", "<CR>", "<Cmd>AgentReview github navigate<CR>", { buffer = bufnr, desc = "Go to reviewed code" })
  end
  return bufnr
end
return M
