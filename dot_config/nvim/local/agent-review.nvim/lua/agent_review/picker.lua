local M = {}
local reading = require("agent_review.github_reading")

local function format_location(annotation)
  local target = annotation.target
  local side = ({ old = "~", new = "+", working = " " })[target.side] or " "
  local state_icon = annotation.status == "resolved" and "✓"
    or annotation.freshness == "stale" and "!"
    or annotation.freshness == "reanchored" and "↪"
    or " "
  local range
  if target.start_col then
    range = string.format("%d:%d", target.start_line, target.start_col)
    if target.start_line ~= target.end_line or target.start_col ~= target.end_col then
      range = range .. string.format("-%d:%d", target.end_line, target.end_col)
    end
  else
    range = tostring(target.start_line)
    if target.start_line ~= target.end_line then
      range = range .. "-" .. target.end_line
    end
  end
  return string.format("%s%s %s:%s", state_icon, side, target.file, range)
end

local function navigate(tabpage, annotation)
  if annotation.target.side == "working" then
    local path = annotation.root and (annotation.root .. "/" .. annotation.target.file) or annotation.target.file
    vim.cmd("edit " .. vim.fn.fnameescape(path))
    vim.api.nvim_win_set_cursor(0, {
      annotation.target.start_line,
      math.max(0, (annotation.target.start_col or 1) - 1),
    })
    return
  end

  local ok, lifecycle = pcall(require, "codediff.ui.lifecycle")
  if not ok or not lifecycle.get_session(tabpage) then
    return
  end

  local original_buf, modified_buf = lifecycle.get_buffers(tabpage)
  local original_win, modified_win = lifecycle.get_windows(tabpage)
  local side = annotation.target.side
  local bufnr = side == "old" and original_buf or modified_buf
  local winid = side == "old" and original_win or modified_win

  if lifecycle.get_layout(tabpage) == "inline" and side == "old" then
    return
  end
  if not (winid and vim.api.nvim_win_is_valid(winid) and bufnr and vim.api.nvim_buf_is_valid(bufnr)) then
    return
  end

  local context = require("agent_review.target").context_for_buffer(bufnr)
  if not context or context.path ~= annotation.target.file then
    return
  end

  vim.api.nvim_set_current_win(winid)
  vim.api.nvim_win_set_cursor(winid, {
    annotation.target.start_line,
    math.max(0, (annotation.target.start_col or 1) - 1),
  })
end

-- A cold cache has no mapping verdict yet. Only the unmapped filter needs
-- to wait; ordinary browsing remains available while local Git reads run.
local request = 0
local function waiting_for_maps(context, opts, owner_win, active_session)
  local token, owner_buf = request, vim.api.nvim_get_current_buf()
  local pending, captured = 0, {}
  local function ready()
    pending = pending - 1
    if pending ~= 0 or request ~= token or context.closed
      or vim.api.nvim_get_current_win() ~= owner_win or vim.api.nvim_get_current_buf() ~= owner_buf
      or vim.fn.mode():sub(1, 1) ~= "n" then return end
    if active_session and context.sessions.current(active_session.workspace) ~= active_session then return end
    for id, snapshot in pairs(captured) do
      if context.state.github_snapshot(id) ~= snapshot then return end
    end
    M.open(opts)
  end
  for id, snapshot in pairs(context.state.github_snapshots()) do
    if opts.all or id == opts.session then
      captured[id] = snapshot
      if not require("agent_review.github_review").maps(id, ready) then pending = pending + 1 end
    end
  end
  return pending > 0
end

function M.open(opts)
  request = request + 1
  if type(opts) == "number" then
    opts = { tabpage = opts }
  end
  opts = vim.tbl_extend("force", {}, opts or {})
  if opts.origin == "github" and (vim.b.agent_review_github or {}).report then
    if not require("agent_review.github_report_ui").leave() then return end
  end
  local context = require("agent_review.context").for_operation(opts)
  if context.closed then return end
  local origin = { _context = context }
  opts._context = context
  opts.tabpage = opts.tabpage or vim.api.nvim_get_current_tabpage()
  local tabpage = opts.tabpage
  local owner_win = opts.winid or vim.api.nvim_get_current_win()
  local scope = require("agent_review.scope")
  local sessions = context.sessions
  -- false pins the absence of a workspace too. Never infer it from picker focus.
  if opts._scope == nil then
    if opts.all then
      opts._scope = false
    elseif opts.origin == "local" or context ~= require("agent_review.context").ordinary() then
      opts._scope = opts.scope or scope.current(opts.bufnr) or false
    else
      opts._scope = opts.scope or scope.github(opts.bufnr, owner_win) or false
    end
  end
  local scope_key = opts._scope or nil
  local active_session = opts.session and sessions.get(opts.session)
    or (not opts.session and not opts.all and not opts.scope and scope_key and sessions.current(scope_key))
  if active_session then opts.session = active_session.id end
  local annotations = opts._reports and {} or opts.annotations
    or (opts.all and scope.list(nil, context))
    or (active_session and sessions.annotations(active_session.id))
    or (opts.scope and scope.list(scope_key, context))
    or {}
  if opts.origin and opts.origin ~= "local" and opts.origin ~= "github" then
    vim.notify("Origin must be local or github", vim.log.levels.WARN, { title = "Agent Review" }); return
  end
  if opts.state == "unmapped" and opts.origin ~= "local"
    and waiting_for_maps(context, opts, owner_win, active_session) then return end
  local items, has_threads, bindings = {}, false, {}
  local unresolved = 0
  for _, annotation in ipairs(annotations) do
    if opts.origin ~= "github" and (not opts.state or opts.state == annotation.status) then
      table.insert(items, {
        annotation = annotation,
        text = string.format("[Private] %s  %s", format_location(annotation), annotation.body:gsub("\n", " ")),
      })
    end
  end
  if opts.origin ~= "local" then
    for session_id, stored in pairs(context.state.github_snapshots()) do
      if opts.all or session_id == opts.session then
        bindings[session_id] = require("agent_review.github_handoff").bind(session_id, owner_win)
        local snapshot = vim.deepcopy(stored)
        local github = require("agent_review.github_review")
        local mapped = github.maps(session_id)
        local checkout = opts.all and (snapshot.root or sessions.get(session_id).file) or nil
        local origin_label = checkout and string.format("GitHub %s #%d · %s", snapshot.pr.repository, snapshot.pr.number, checkout) or "GitHub"
        local rows, reports = reading.rows(snapshot.threads, opts.all or opts.state or opts.thread_ids, opts.report_sources)
        if opts._reports then rows = reports end
        local recent_comment
        for _, thread in ipairs(rows) do
          local mapping = mapped and mapped.threads[thread.id]
          local has_location = mapping and mapping.mapped
          local state_label = github.thread_state(thread)
          local mapping_label = not mapped and thread.kind == "inline" and "checking location"
            or (has_location and "mapped" or "unmapped")
          local addressed = context.state.github_addressed(session_id, thread.id)
          local matches = not opts.state or (opts.state == "unmapped" and not has_location)
            or (opts.state == "addressed" and addressed) or (opts.state == "unaddressed" and not addressed)
            or (opts.state == "outdated" and thread.outdated)
            or opts.state == state_label
          local first = thread.messages[1]
          if matches and (not opts.thread_ids or opts.thread_ids[thread.id]) then
            has_threads = true
            if thread.resolved == false then unresolved = unresolved + 1 end
            local location = thread.location and thread.location.path or ""
            if thread.kind == "inline" then
              local line = thread.location and (thread.location.line or thread.location.original_line)
              if line then location = location .. ":" .. line end
              if opts.thread_ids and thread.location then location = (thread.location.side or "") .. " " .. location end
              state_label = state_label .. " · " .. mapping_label
            end
            if addressed then state_label = state_label .. " · addressed locally" end
            local replies = #thread.messages - 1
            local count = replies > 0 and (" +" .. replies .. (replies == 1 and " reply" or " replies")) or ""
            local label = string.format("[%s · %s%s]", origin_label, state_label, thread.outdated and " · outdated" or "")
            local byline = first.author.login .. count
            if location ~= "" then byline = location .. " · " .. byline end
            local body = thread.finding and thread.finding.title or reading.body(first)
            body = require("agent_review.github_ui").display_body(body)
            local summary = vim.trim(body:gsub("%s+", " "))
            local subject = opts.thread_ids and location ~= "" and location
              or reading.label(thread, location, summary, github.thread_state(thread))
            local status = label:sub(2, -2):gsub(" · checking location", "")
            local item = { snapshot = snapshot, thread = thread, session_id = session_id,
              subject = subject, replies = count, summary = summary, status = status, addressed = addressed,
              activity = reading.activity(thread), checkout = checkout,
              text = label .. " " .. byline .. "  " .. (thread.finding and thread.finding.path .. " " or "") .. summary }
            -- PR-level comments have no reply links. Show the preceding
            -- same-day comment for context in the preview, not the selection.
            if thread.kind == "discussion" and not thread.report and item.activity then
              if recent_comment and recent_comment.activity:sub(1, 10) == item.activity:sub(1, 10) then
                recent_comment.earlier = thread
              end
              recent_comment = item
            end
            items[#items + 1] = item
          end
        end
        if not opts._reports and #reports > 0 then
          local latest = reports[1]
          local date = reading.date(reading.activity(latest))
          local recent = date ~= "" and (" · " .. date .. " " .. latest.report:lower()) or ""
          items[#items + 1] = { reports = reports, text = "▸ Approvals and reports (" .. #reports .. ")" .. recent }
        end
      end
    end
  end
  local snapshot = opts.origin ~= "local" and opts.session and context.state.github_snapshot(opts.session)
  local remote_title = snapshot and string.format("GitHub · %s #%d — %s · Refreshed %s",
    snapshot.pr.repository, snapshot.pr.number, snapshot.pr.title:gsub("%c", " "), snapshot.completed_at)
  if #items == 0 then
    if remote_title then
      local message = #snapshot.threads == 0 and "No published discussion" or "No matching discussion"
      vim.notify(remote_title .. "\n" .. message, vim.log.levels.INFO, { title = "Agent Review" })
    end
    return
  end
  local function remote_readonly(item)
    if item and item.reports then return true end
    if item and item.thread then
      vim.notify("GitHub discussions are read-only; use private annotations for local feedback", vim.log.levels.WARN, { title = "Agent Review" })
      return true
    end
    return false
  end
  local function open_item(item)
    if item.reports then
      if require("agent_review.github_handoff").valid(bindings[opts.session]) then
        M.open(vim.tbl_extend("force", opts, { _reports = true, title = "Approvals and reports" }))
      end
    elseif item.thread then
      local sequence = {}
      for _, row in ipairs(items) do
        if row.thread and row.session_id == item.session_id then sequence[#sequence + 1] = row.thread end
      end
      require("agent_review.github_review").view(item.snapshot, item.thread,
        { session_id = item.session_id, winid = owner_win, binding = bindings[item.session_id], sequence = sequence })
    else navigate(tabpage, item.annotation) end
  end

  local function stage_threads(picker)
    if context.closed then return end
    local threads, session_id = {}, nil
    for _, row in ipairs(picker:selected({ fallback = true })) do
      if not row.thread or (session_id and session_id ~= row.session_id) then
        vim.notify("Select only GitHub discussions from one session; nothing staged", vim.log.levels.WARN)
        return
      end
      session_id = row.session_id
      threads[#threads + 1] = row.thread
    end
    if not session_id then return end
    picker:close()
    require("agent_review.github_handoff").stage_threads(bindings[session_id], threads)
  end

  local ok, snacks = pcall(require, "snacks")
  if ok then
    local ui = require("agent_review.github_ui")
    local function format(item)
      if item.reports then return { { item.text, "Title" } } end
      if not item.thread then return { { item.text } } end
      local headline = reading.headline(item.thread, item.summary)
      -- In a side-by-side layout long paths and state labels can consume the
      -- entire list pane. Lead with the finding; the preview has the full path.
      local lead = not item.checkout and not opts.thread_ids and (item.thread.finding
        or (item.thread.location and item.thread.resolved and headline ~= ""))
      local chunks = {}
      local date = reading.date(item.activity)
      if date ~= "" then chunks[#chunks + 1] = { date .. "  ", "Comment" } end
      if item.thread.finding and lead then chunks[#chunks + 1] = { "excerpt  ", "Comment" } end
      if not lead then chunks[#chunks + 1] = { item.subject, "SnacksPickerFile" } end
      if item.checkout then
        local pr = item.snapshot.pr
        local checkout = vim.fn.fnamemodify(item.checkout, ":~")
        chunks[#chunks + 1] = { string.format("  %s #%d · %s", pr.repository, pr.number, checkout), "Comment" }
      end
      if item.thread.resolved then chunks[#chunks + 1] = { lead and "resolved" or " resolved", "DiagnosticOk" } end
      if item.addressed then chunks[#chunks + 1] = { " ✓", "DiagnosticOk" } end
      if item.thread.outdated then chunks[#chunks + 1] = { " outdated", "DiagnosticWarn" } end
      if item.replies ~= "" and not lead then chunks[#chunks + 1] = { item.replies, "Comment" } end
      chunks[#chunks + 1] = { (lead and item.thread.finding and "" or "  ") .. headline }
      if lead then
        chunks[#chunks + 1] = { "  " .. (item.thread.finding and item.thread.finding.short or item.subject) .. item.replies, "SnacksPickerFile" }
      end
      return chunks
    end
    local binding = snapshot and has_threads and bindings[opts.session]
    local function report_action(picker, action)
      if context.closed then return end
      picker:close()
      require("agent_review.github_report_ui")[action](binding)
    end
    local function hints(layout)
      local box = layout.layout
      if box.box == "vertical" and box.min_height then
        box.min_height = math.min(box.min_height, math.max(1, vim.o.lines - 6))
      end
      if box.box == "horizontal" and box[1] and box[1].box then box = box[1] end
      box.footer = binding and " Enter: open  g: code  s: stage  t: triage PR  p: report "
        or " Enter: open   g: code   Tab: select   s: stage "
      box.footer_pos = "center"
    end
    local title = snapshot and ("Review · " .. snapshot.pr.repository .. " #" .. snapshot.pr.number)
    if title and not opts.state and not opts.thread_ids and not opts._reports then
      title = title .. " · " .. unresolved .. (unresolved == 1 and " open thread" or " open threads")
    end
    snacks.picker({
      title = opts.title
        or title
        or (opts.all and "All review annotations")
        or (active_session and active_session.name)
        or "Review annotations",
      items = items,
      format = has_threads and format or "text",
      preview = has_threads and ui.preview or nil,
      focus = "list",
      on_show = has_threads and function(picker)
        -- Resolving the current PR while browsing must use the window that
        -- opened this picker, not an arbitrary visible code buffer.
        for _, pane in ipairs({ picker.list, picker.input }) do
          vim.b[pane.win.buf].agent_review_picker_owner = owner_win
          if binding then vim.b[pane.win.buf].agent_review_picker_session = binding.id end
        end
      end or nil,
      layout = has_threads and { config = hints } or { preset = "select", preview = false },
      actions = {
        stage_threads = has_threads and stage_threads or nil,
        pi_report = binding and function(picker) report_action(picker, "open") end or nil,
        pi_triage = binding and function(picker) report_action(picker, "triage") end or nil,
        navigate_code = function(picker, item)
          if item and item.reports then return end
          if item and item.thread and item.thread.finding then
            vim.notify("Review excerpts have no verified inline location", vim.log.levels.INFO, { title = "Agent Review" })
            return
          end
          picker:close()
          if item and not context.closed then
            if item.thread then require("agent_review").github.navigate(item.thread.id, { session_id = item.session_id, winid = owner_win, expected_pr = item.snapshot.pr })
            else navigate(tabpage, item.annotation) end
          end
        end,
        toggle_resolved = function(picker, item)
          if remote_readonly(item) then return end
          picker:close()
          if item and not context.closed then
            local review = require("agent_review")
            if item.annotation.status == "resolved" then
              review.annotation.reopen(item.annotation.id, origin)
            else
              review.annotation.resolve(item.annotation.id, origin)
            end
            vim.schedule(function()
              M.open(opts)
            end)
          end
        end,
        edit_annotation = function(picker, item)
          if remote_readonly(item) then return end
          picker:close()
          if item and not context.closed then
            require("agent_review").annotation.edit(item.annotation.id, origin)
          end
        end,
        remove_annotation = function(picker, item)
          if remote_readonly(item) then return end
          picker:close()
          if item and not context.closed and require("agent_review").annotation.remove(item.annotation.id, origin) then
            vim.schedule(function()
              if context.closed then return end
              local remaining = active_session and sessions.annotations(active_session.id) or scope.list(scope_key, context)
              if #remaining > 0 then
                M.open(opts)
              end
            end)
          end
        end,
      },
      win = {
        list = {
          keys = {
            d = { "remove_annotation", desc = "Remove annotation" },
            e = { "edit_annotation", desc = "Edit annotation" },
            r = { "toggle_resolved", desc = "Resolve or reopen annotation" },
            g = { "navigate_code", desc = "Navigate verified code location" },
            s = has_threads and { "stage_threads", desc = "Stage selected GitHub discussions for an agent" } or nil,
            ["<leader>rgp"] = binding and { "pi_report", desc = "Read Pi review report" } or nil,
            ["<leader>rgt"] = binding and { "pi_triage", desc = "Stage PR triage request" } or nil,
            p = binding and { "pi_report", desc = "Read Pi review report" } or nil,
            t = binding and { "pi_triage", desc = "Ask Pi to triage the whole PR" } or nil,
          },
        },
      },
      confirm = function(picker, item)
        picker:close()
        if item and not context.closed then
          open_item(item)
        end
      end,
    })
    return
  end

  vim.ui.select(items, {
    prompt = snapshot and ("Review · " .. snapshot.pr.repository .. " #" .. snapshot.pr.number) or "Review annotations",
    format_item = function(item)
      return item.text
    end,
  }, function(choice)
    if choice and not context.closed then
      open_item(choice)
    end
  end)
end

function M.sessions(opts)
  opts = vim.tbl_extend("force", {}, opts or {})
  local context = require("agent_review.context").for_operation(opts)
  if context.closed then return end
  opts._context = context
  local store = context.sessions
  local workspace = opts.workspace or require("agent_review.scope").current(opts.bufnr)
  if not workspace then
    return
  end
  opts.workspace = workspace
  opts.tabpage = opts.tabpage or vim.api.nvim_get_current_tabpage()
  local function open_session(session)
    M.open({ _context = context, scope = workspace, tabpage = opts.tabpage,
      session = session.id, title = session.name })
  end
  local available = store.list(workspace, { include_archived = true })
  if #available == 0 then
    return
  end

  local active = store.current(workspace)
  local items = {}
  for _, session in ipairs(available) do
    local counts = store.counts(session.id)
    local marker = session.status == "archived" and "□" or (active and active.id == session.id and "●" or "○")
    table.insert(items, {
      session = session,
      text = string.format(
        "%s %s  %d open · %d resolved · %d stale  [%s → %s]",
        marker,
        session.name,
        counts.open,
        counts.resolved,
        counts.stale,
        session.base_revision or "working",
        session.target_revision or "WORKING"
      ),
    })
  end

  local ok, snacks = pcall(require, "snacks")
  if ok then
    snacks.picker({
      title = opts.title or "Review sessions",
      items = items,
      format = "text",
      focus = "list",
      layout = { preset = "select", preview = false },
      actions = {
        toggle_archive = function(picker, item)
          picker:close()
          if item and not context.closed then
            if item.session.status == "archived" then
              store.activate(item.session.id)
            else
              store.archive(item.session.id)
            end
            require("agent_review.render").refresh_visible()
            vim.schedule(function()
              M.sessions(opts)
            end)
          end
        end,
      },
      win = {
        list = {
          keys = {
            a = { "toggle_archive", desc = "Archive or restore session" },
          },
        },
      },
      confirm = function(picker, item)
        picker:close()
        if item and not context.closed then
          store.activate(item.session.id)
          require("agent_review.render").refresh_visible()
          open_session(item.session)
        end
      end,
    })
    return
  end

  vim.ui.select(items, {
    prompt = "Review sessions",
    format_item = function(item)
      return item.text
    end,
  }, function(choice)
    if choice and not context.closed then
      store.activate(choice.session.id)
      require("agent_review.render").refresh_visible()
      open_session(choice.session)
    end
  end)
end

function M.workspaces(opts)
  opts = opts or {}
  local context = require("agent_review.context").for_operation(opts)
  if context.closed then return end
  local tabpage = opts.tabpage or vim.api.nvim_get_current_tabpage()
  local groups = require("agent_review.scope").groups(context)
  local function open_workspace(group)
    M.sessions({ _context = context, tabpage = tabpage, workspace = group.key, title = group.label })
  end
  if #groups == 0 then
    return
  end

  local items = {}
  for _, group in ipairs(groups) do
    table.insert(items, {
      group = group,
      text = string.format("%s  %d open · %d resolved · %d stale", group.label, group.open, group.resolved, group.stale),
    })
  end

  local ok, snacks = pcall(require, "snacks")
  if ok then
    snacks.picker({
      title = "Review workspaces",
      items = items,
      format = "text",
      focus = "list",
      layout = { preset = "select", preview = false },
      confirm = function(picker, item)
        picker:close()
        if item and not context.closed then
          open_workspace(item.group)
        end
      end,
    })
    return
  end

  vim.ui.select(items, {
    prompt = "Review workspaces",
    format_item = function(item)
      return item.text
    end,
  }, function(choice)
    if choice and not context.closed then
      open_workspace(choice.group)
    end
  end)
end

return M
