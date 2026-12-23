-- UI orchestration captures the ordinary checkout/session before async work.
local M = {}
local pending, prepared = {}, {}
local function notify(message, level) vim.notify(message, level or vim.log.levels.WARN, { title = "Agent Review" }) end
local scope = require("agent_review.scope")
local function current(opts, create)
  opts = opts or {}
  local contexts = require("agent_review.context")
  if contexts.metadata(opts.bufnr) then return nil, "GitHub review is unavailable in Pi feedback buffers" end
  local store = contexts.ordinary()
  local session, context
  if opts.session_id then
    session = store.sessions.get(opts.session_id)
  else
    local workspace
    workspace, context = scope.github(opts.bufnr, opts.winid)
    if not workspace then return nil, "Open a project file or :cd into a Git checkout first" end
    session = store.sessions.current(workspace)
    if not session and create then
      session = store.sessions.create({
        workspace = workspace, root = context.root, backend = context.backend,
        file = not context.root and context.path or nil,
        base_revision = context.base_revision, target_revision = context.target_revision,
      })
    end
  end
  if not session then return nil, "No active review session; use :AgentReview github open first" end
  return { store = store, session = session, from_directory = context and context.from_directory }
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
  if opts.picker ~= false and (vim.b.agent_review_github or {}).report then
    if not require("agent_review.github_report_ui").leave() then
      if callback then callback(false, "Reopen the current review before refreshing") end
      return
    end
  end
  local origin, err = current(opts, true)
  if not origin then
    if callback then callback(false, err) else notify(err) end
    return nil
  end
  local session, store = origin.session, origin.store
  local owner_win, owner_buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  local id = session.id
  if pending[id] then pending[id].cancel() end
  -- One handle owns discovery, PR selection, loading and revision mapping.
  -- A superseded callback must never dismiss its successor's notification.
  local handle, request, dismiss = {}, nil, nil
  pending[id] = handle
  local function progress(show)
    if show and not dismiss and opts.picker ~= false then
      dismiss = require("agent_review.github_ui").loading()
    elseif not show and dismiss then
      dismiss()
      dismiss = nil
    end
  end
  local function finish()
    if pending[id] == handle then pending[id] = nil end
    progress(false)
  end
  function handle.cancel()
    if pending[id] ~= handle then return end
    finish()
    if request then request.cancel() end
  end
  local function valid()
    if pending[id] ~= handle then return false end
    if origin.from_directory and scope.github(owner_buf, owner_win) ~= session.workspace then return false end
    return store.sessions.active(session.workspace) == session
  end
  local function failure(message)
    finish()
    if callback then callback(false, message) else notify(message .. "; cached comments retained", vim.log.levels.ERROR) end
  end
  local function load(selected_url)
    if not valid() then finish(); return end
    progress(true)
    request = require("agent_review.github").new({ runner = opts.runner }).load(selected_url,
      { cwd = session.root or vim.fs.dirname(session.file) }, function(snapshot, load_error)
      if pending[id] ~= handle then return end
      request = nil
      if not valid() then failure("Review session changed; result discarded"); return end
      if not snapshot then failure(load_error); return end
      snapshot.root = session.root
      local validated, invalid = require("agent_review.github_cache").validate({ [id] = snapshot }, { [id] = session })
      if not validated then failure(invalid); return end
      store.state.set_github_snapshot(id, validated[id])
      -- Discussion remains readable even when code objects/history are missing.
      local function ready()
        local active = valid()
        finish()
        if not active then return end
        require("agent_review.render").refresh_visible()
        if callback then callback(true) end
        if opts.picker ~= false and vim.api.nvim_get_current_win() == owner_win and vim.api.nvim_get_current_buf() == owner_buf
          and vim.fn.mode():sub(1, 1) == "n" then
          local status = store.state.github_reports()[id] and require("agent_review.github_report").inspect(id)
          if status and status.report then
            require("agent_review.github_report_ui").open(require("agent_review.github_handoff").bind(id, owner_win), status)
          else
            require("agent_review.picker").open({ _context = store, session = id, _scope = session.workspace })
          end
        end
      end
      if M.maps(id, ready) then ready() end
    end)
  end
  if url then load(url)
  else
    if not session.root then failure("PR discovery requires a Git checkout; use an explicit URL"); return nil end
    progress(true)
    request = require("agent_review.github").new({ runner = opts.runner }).discover({ cwd = session.root, hostname = opts.hostname }, function(candidates, discovery_error)
      if pending[id] ~= handle then return end
      request = nil
      if not valid() then failure("Review session changed; result discarded"); return end
      if not candidates then failure(discovery_error); return end
      if #candidates == 0 then failure("No published PR found for the current branch"); return end
      if #candidates == 1 then load(candidates[1].url); return end
      if vim.api.nvim_get_current_win() ~= owner_win or vim.api.nvim_get_current_buf() ~= owner_buf then
        failure("Editor focus changed; PR selection cancelled"); return
      end
      progress(false)
      vim.ui.select(candidates, { prompt = "Choose GitHub PR (multiple candidates)", format_item = function(candidate)
        return string.format("%s #%d — %s", candidate.repository, candidate.number, candidate.title)
      end }, function(choice)
        if not valid() then finish(); return end
        if choice then load(choice.url); return end
        finish()
        if callback then callback(false, "PR selection cancelled") end
      end)
    end)
  end
  return handle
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
  if pending[id] then pending[id].cancel() end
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
  if thread.finding then return "Review excerpt · outside diff · no GitHub resolution status" end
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

-- Keep the original session binding and the picker's filtered order for the
-- life of a discussion. Reading the next thread never opens a diff by itself.
local viewers = {}

function M.step(direction)
  if direction ~= 1 and direction ~= -1 then return false end
  local viewer = viewers[vim.api.nvim_get_current_buf()]
  local binding, sequence, anchor
  local handoff = require("agent_review.github_handoff")
  if viewer then
    binding, sequence, anchor = viewer.binding, viewer.sequence, viewer.thread
    if not handoff.valid(binding) then return false end
  else
    local origin, err = current()
    if not origin then notify(err); return false end
    binding = handoff.bind(origin.session.id)
    if not binding or not binding.snapshot then
      notify("No cached PR. Use :AgentReview github open first.")
      return false
    end
  end
  sequence = sequence or require("agent_review.github_reading").rows(binding.snapshot.threads)
  if #sequence == 0 then notify("No published discussions", vim.log.levels.INFO); return false end
  if viewer and #sequence == 1 then notify("Only one discussion in this list", vim.log.levels.INFO); return false end
  local at_cursor = not viewer and require("agent_review.render").github_threads_at_cursor()
  local index = direction == 1 and 0 or 1
  for i, thread in ipairs(sequence) do
    local same = anchor and thread.id == anchor.id and (not anchor.finding
      or (thread.finding and thread.finding.index == anchor.finding.index))
    if same or (at_cursor and at_cursor[thread.id]) then index = i; break end
  end
  local next_thread = sequence[(index - 1 + direction) % #sequence + 1]
  if viewer then
    vim.api.nvim_win_close(0, false)
    if vim.api.nvim_get_current_win() ~= binding.win or not handoff.valid(binding) then return false end
  end
  M.view(binding.snapshot, next_thread, {
    session_id = binding.id, winid = binding.win, binding = binding, sequence = sequence,
  })
  return true
end

function M.view(snapshot, thread, opts)
  opts = opts or {}
  local handoff = require("agent_review.github_handoff")
  local binding = opts.binding or handoff.bind(opts.session_id, opts.winid)
  local cached = opts.session_id and prepared[opts.session_id]
  local same_pr = cached and same_comparison(cached.snapshot.pr, snapshot.pr)
  local mapping = same_pr and cached.result and cached.result.threads[thread.id]
  local ui = require("agent_review.github_ui")
  local expanded = false
  local messages, cleaned, layout = ui.messages(thread)
  local addressed = require("agent_review.context").ordinary().state.github_addressed(opts.session_id, thread.id)
  local bufnr = vim.api.nvim_create_buf(false, true)
  local ns = vim.api.nvim_create_namespace("agent_review_github_view")
  local can_navigate = thread.kind == "inline" and (not mapping or mapping.mapped)
  local footer = thread.finding and "s: stage excerpt   a: whole review   d: details   Esc: close"
    or "s: stage   a: addressed   d: details   " .. (can_navigate and "Enter: go to code   " or "") .. "Esc: close"
  local win, resize, details
  local function show(show_details)
    details = show_details
    local lines, title, hints
    if details then
      local summary, refs = require("agent_review.github_details").build(snapshot, { thread },
        same_pr and cached.result, function() return addressed end)
      summary[#summary + 1] = ""
      lines = ui.detail_lines(vim.list_extend(summary, refs))
      if cleaned then
        vim.list_extend(lines, { "", "Original GitHub text", "" })
        local original = ui.messages(thread, true)
        vim.list_extend(lines, original)
      end
      title, hints = "Review details", "d: conversation   Esc: close"
    else
      title, hints = ui.subject(thread), footer
      if expanded then hints = "za: collapse   " .. footer end
      local status = M.thread_state(thread) .. (thread.outdated and " · outdated" or "")
      if addressed then status = status .. " · Local: addressed" end
      if thread.kind == "inline" and mapping and not mapping.mapped then status = status .. " · Unmapped" end
      lines = vim.list_extend(vim.list_extend({}, messages), { "", status })
    end
    vim.bo[bufnr].modifiable = true
    vim.api.nvim_buf_clear_namespace(bufnr, ns, 0, -1)
    vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, lines)
    vim.bo[bufnr].modifiable = false
    if details then
      ui.highlight_details(bufnr, ns, lines)
    else
      layout.marks[#lines] = "Comment"
      ui.highlight_messages(bufnr, ns, lines, layout)
    end
    if resize then resize(title, hints, lines) end
    return lines
  end
  local lines = show()
  vim.bo[bufnr].filetype, vim.bo[bufnr].bufhidden = "markdown", "wipe"
  vim.b[bufnr].agent_review_github = { session_id = opts.session_id, thread_id = thread.id, owner_win = opts.winid or vim.api.nvim_get_current_win(), expected_pr = vim.deepcopy(snapshot.pr) }
  win, resize = ui.popup(bufnr, ui.subject(thread), footer, lines)
  viewers[bufnr] = { binding = binding, sequence = opts.sequence, thread = thread }
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = bufnr, once = true, callback = function() viewers[bufnr] = nil end,
  })
  ui.details_key(bufnr, win, show)
  if layout.patch then
    vim.keymap.set("n", "za", function()
      if details then return end
      expanded = not expanded
      messages, cleaned, layout = ui.messages(thread, false, expanded)
      show(false)
      vim.api.nvim_win_set_cursor(win, { layout.patch, 0 })
      vim.cmd("normal! zt")
    end, { buffer = bufnr, desc = "Expand or collapse suggested patches" })
  end
  vim.keymap.set("n", "s", function() handoff.stage_threads(binding, { thread }) end,
    { buffer = bufnr, desc = "Stage this GitHub discussion for an agent" })
  vim.keymap.set("n", "a", function()
    if thread.finding and vim.fn.confirm("Toggle addressed locally for the entire review, including other findings?", "&Yes\n&No", 2) ~= 1 then return end
    local value = handoff.toggle(binding, thread.id)
    if value == nil then return end
    addressed = value
    local view = vim.fn.winsaveview()
    show(details)
    vim.fn.winrestview(view)
  end, { buffer = bufnr, desc = "Toggle addressed locally (no GitHub changes)" })
  if can_navigate then
    vim.keymap.set("n", "<CR>", "<Cmd>AgentReview github navigate<CR>", { buffer = bufnr, desc = "Go to reviewed code" })
  end
  return bufnr
end
return M
