-- Presentation shared by the picker preview, discussion and demo handoff.
local M = {}

-- Snacks redraws dynamic icons on its own refresh timer. Keep the transient
-- notice out of history and dismiss only this request's notification.
function M.loading()
  local snacks = package.loaded.snacks
  local notifier = snacks and snacks.notifier
  if not notifier then return end
  local frames = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
  local id = notifier.notify("Loading GitHub review…", vim.log.levels.INFO, {
    title = "Agent Review", timeout = false, history = false,
    opts = function(notice)
      notice.icon = frames[math.floor(vim.uv.now() / 80) % #frames + 1]
    end,
  })
  if id then return function() notifier.hide(id) end end
end

-- Display only: GitHub's source Markdown stays intact for RPC and handoff.
local function prose(text)
  local emoji = require("agent_review.gemoji")
  return (text:gsub("():([%w_+%-]+):", function(pos, name)
    if pos == 1 or text:sub(pos - 1, pos - 1) ~= "\\" then return emoji[name] end
  end))
end

function M.display_body(body, quoted_only)
  if not body:find(":[%w_+%-]+:") then return body end
  local fence
  return (body:gsub("[^\n]+", function(line)
    -- In the staging preview only quoted lines are GitHub comment text.
    if quoted_only and not vim.startswith(line, ">") then fence = nil; return line end
    local content = line:gsub("^> ?", "")
    local marker = content:match("^%s*(```+)") or content:match("^%s*(~~~+)")
    if fence then
      if marker and vim.startswith(marker, fence) and content:match("^%s*[`~]+%s*$") then fence = nil end
      return line
    end
    if marker then fence = marker; return line end
    if content:match("^    ") or content:match("^\t") then return line end
    local code
    return (line:gsub("(`*)([^`]*)", function(ticks, text)
      if ticks ~= "" then
        if not code then code = ticks elseif code == ticks then code = nil end
      end
      return ticks .. (code and text or prose(text))
    end))
  end))
end

local reading = require("agent_review.github_reading")

function M.subject(thread)
  if thread.finding then return "Review excerpt · " .. thread.finding.path end
  if thread.kind == "discussion" then return "PR discussion" end
  if thread.kind == "review" then return "Review · " .. (thread.review_state or "submitted"):lower():gsub("_", " ") end
  local loc = thread.location or {}
  local last = loc.line or loc.original_line
  local first = loc.line and (loc.start_line or loc.line) or loc.original_start_line
  local path = (loc.path or "File comment"):gsub("%c", " ")
  if not last then return path end
  return path .. ":" .. (first and first ~= last and first .. "–" or "") .. last .. (loc.side == "old" and " · old" or "")
end

-- Collapse only complete patch fences. Explanations and follow-up text
-- outside the fence stay visible; staging reads from the original selection.
local function append_body(lines, layout, body, expand)
  local source = vim.split(body, "\n", { plain = true })
  local fence, start, patch
  for _, line in ipairs(source) do
    local marker, language = line:match("^%s*(```+)%s*([%w_-]*)")
    if not marker then marker, language = line:match("^%s*(~~~+)%s*([%w_-]*)") end
    if fence then
      if marker and marker:sub(1, #fence) == fence and vim.trim(line) == marker then
        local count = #lines - start
        if patch and count >= 8 then
          layout.patch = layout.patch or start
          if not expand then
            for i = #lines, start, -1 do lines[i] = nil end
            line = "▸ Patch · " .. count .. " lines · za to expand"
            layout.marks[start] = "Special"
          end
        end
        fence = nil
      end
    elseif marker then
      fence, start = marker, #lines + 1
      patch = language == "diff" or language == "patch" or language == "suggestion"
    elseif line:match("^%s*>") then
      layout.marks[#lines + 1] = "Comment"
    elseif line == "Suggested fix" then
      layout.marks[#lines + 1] = "Title"
    end
    lines[#lines + 1] = line
  end
end

function M.messages(thread, original, expand)
  local lines, changed, fix = {}, false, nil
  local layout = { marks = {} }
  for i, msg in ipairs(thread.messages) do
    if i > 1 then lines[#lines + 1] = "" end
    local author = (i > 1 and "↳ " or "") .. "@" .. msg.author.login
    if not original then
      local severity = thread.finding and thread.finding.severity or reading.severity(msg)
      if severity and severity ~= "" then author = author .. " · " .. severity end
      local date = reading.date(msg.created_at)
      if date ~= "" then author = author .. " · " .. date .. " " .. msg.created_at:sub(12, 16) .. " UTC" end
    end
    layout.marks[#lines + 1] = "Identifier"
    lines[#lines + 1] = author
    local body = msg.body
    if not original then
      body = thread.finding and thread.finding.body or reading.body(msg)
      changed = changed or body ~= msg.body
      body = M.display_body(body)
      if i == 1 and #thread.messages > 1 then body, fix = reading.split_fix(msg, body) end
    end
    body = body:gsub("\r\n", "\n"):gsub("\n+$", "")
    if body == "" then body = not original and thread.report or "(No review text)" end
    append_body(lines, layout, body, original or expand)
  end
  if fix then
    lines[#lines + 1] = ""
    append_body(lines, layout, fix, expand)
  end
  return lines, changed or layout.patch ~= nil, layout
end

function M.highlight_messages(buf, ns, lines, layout)
  for row, group in pairs(layout.marks) do
    vim.api.nvim_buf_set_extmark(buf, ns, row - 1, 0, {
      end_col = #lines[row], hl_group = group, priority = 150,
    })
  end
end

local preview_ns = vim.api.nvim_create_namespace("agent_review_github_preview")
function M.preview(ctx)
  local row, preview = ctx.item, ctx.preview
  preview:reset()
  local buf = type(preview.win) == "table" and preview.win.buf
  if buf and not vim.api.nvim_buf_is_valid(buf) then return end
  preview:minimal()
  preview:wo({ wrap = true, linebreak = true })
  if row.reports then
    preview:set_title("Approvals and reports")
    local lines = { "Enter to browse", "" }
    for _, report in ipairs(row.reports) do
      local first = report.messages[1]
      local date = first.created_at and " · " .. first.created_at:sub(1, 10) or ""
      lines[#lines + 1] = report.report .. " · @" .. first.author.login .. date
    end
    preview:set_lines(lines)
  elseif row.thread then
    preview:set_title(M.subject(row.thread))
    local lines, _, layout = M.messages(row.thread)
    if layout.patch then
      for index, group in pairs(layout.marks) do
        if group == "Special" then lines[index] = lines[index]:gsub("za to expand", "Enter, then za") end
      end
    end
    if row.earlier then
      local earlier = M.messages(row.earlier)
      vim.list_extend(lines, { "", "Earlier PR comment · not selected", "" })
      layout.marks[#lines - 1] = "Comment"
      layout.marks[#lines + 1] = "Identifier"
      vim.list_extend(lines, earlier)
    end
    local refreshed = row.snapshot.completed_at:gsub("T", " "):gsub("Z$", " UTC")
    vim.list_extend(lines, { "", row.status, row.snapshot.pr.title:gsub("%c", " "), "Refreshed " .. refreshed })
    preview:set_lines(lines)
    if buf then M.highlight_messages(buf, preview_ns, lines, layout) end
  else
    preview:set_title("Private note")
    preview:set_lines(vim.split(row.annotation.body, "\n", { plain = true }))
  end
  if buf and row.thread then
    -- Render Markdown without attaching images from review text.
    local ok, markdown = pcall(require, "snacks.picker.util.markdown")
    if ok then markdown.render(buf, { images = false }); return end
  end
  preview:highlight({ ft = "markdown" })
end

-- One scrollable details view. Return to the original position even after
-- scrolling through a long list of references.
function M.details_key(buf, win, render, first)
  local original
  vim.keymap.set("n", "d", function()
    if original then
      render(false)
      vim.fn.winrestview(original)
      original = nil
    else
      original = vim.fn.winsaveview()
      render(true)
      vim.api.nvim_win_set_cursor(win, { first or 1, 0 })
      if first then vim.cmd("normal! zt") end
    end
  end, { buffer = buf, desc = "Toggle review details" })
end

-- Strip Markdown delimiters in the human views, not the actual Pi message.
function M.detail_lines(lines)
  local result = {}
  for _, line in ipairs(lines) do
    result[#result + 1] = line:gsub("^##?#? ", "")
  end
  return result
end

-- Highlight the labels separately so long IDs don't obscure the structure.
function M.highlight_details(buf, ns, lines, first)
  for i = first or 1, #lines do
    local line = lines[i]
    local label = line:match("^  (.-)  +")
    if not first and line == "Original GitHub text" then break end
    if label or line:match("^##") or (not first and line:match("^%S")) then
      vim.api.nvim_buf_set_extmark(buf, ns, i - 1, label and 2 or 0, {
        end_col = label and #label + 2 or #line, hl_group = label and "Identifier" or "Title",
      })
    end
  end
end

local function dimensions(title, footer, lines)
  local width = math.max(72, vim.fn.strdisplaywidth(footer) + 6)
  local limit = math.max(1, math.min(96, math.floor(vim.o.columns * 0.8)))
  local heights = {}
  for _, line in ipairs(lines) do
    local size = vim.fn.strdisplaywidth(line)
    width = math.max(width, size + 2)
    heights[#heights + 1] = size
    if #heights >= vim.o.lines then break end
  end
  width = math.min(width, limit)
  local rows = 0
  for _, size in ipairs(heights) do
    rows = rows + math.max(1, math.ceil(size / math.max(1, width - 2)))
  end
  local height = math.max(1, math.min(math.max(6, rows), math.floor(vim.o.lines * 0.75)))
  return { width = width, height = height, title = " " .. title .. " ", footer = " " .. footer .. " " }
end

local function center(opts)
  opts.relative = "editor"
  opts.row = math.max(0, math.floor((vim.o.lines - opts.height - 2) / 2))
  opts.col = math.max(0, math.floor((vim.o.columns - opts.width - 2) / 2))
  return opts
end

-- Keep one window and resize it as the user switches between short comments
-- and longer details. The native fallback supports vim.ui.select without Snacks.
function M.popup(buf, title, footer, lines)
  local opts = dimensions(title, footer, lines)
  opts.title_pos, opts.footer_pos = "center", "center"
  opts.border = vim.o.winborder ~= "" and vim.o.winborder or "rounded"
  local ok, snacks = pcall(require, "snacks")
  local win, float
  if ok and snacks.win then
    float = snacks.win.new(vim.tbl_extend("force", opts, {
      buf = buf, enter = true, show = false, keys = { q = false },
      zindex = (vim.api.nvim_win_get_config(0).zindex or 48) + 2,
      wo = { wrap = true, linebreak = true, breakindent = true,
        winhighlight = "Normal:SnacksInputNormal,NormalFloat:SnacksInputNormal,FloatBorder:SnacksInputBorder,FloatTitle:SnacksInputTitle,FloatFooter:SnacksFooter" },
    }))
    float:add_padding()
    float:show()
    win = float.win
  else
    opts.style = "minimal"
    win = vim.api.nvim_open_win(buf, true, center(opts))
    vim.wo[win].wrap, vim.wo[win].linebreak = true, true
  end
  if vim.bo[buf].filetype == "markdown" then
    pcall(vim.treesitter.start, buf, "markdown")
  end
  for _, key in ipairs({ "q", "<Esc>" }) do
    vim.keymap.set("n", key, function() vim.api.nvim_win_close(win, false) end,
      { buffer = buf, nowait = true, desc = "Close review" })
  end
  local function resize(next_title, next_footer, next_lines)
    local next_opts = dimensions(next_title, next_footer, next_lines)
    if float then
      for key, value in pairs(next_opts) do float.opts[key] = value end
      float:update()
    else
      vim.api.nvim_win_set_config(win, center(next_opts))
    end
  end
  return win, resize
end

return M
