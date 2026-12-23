-- Pi owns the assessment. Only the snapshot supplies activity, resolution
-- counts and source links. Report prose is plain text, never a command or URL.
local M = {}
local handoff = require("agent_review.github_handoff")
local model = require("agent_review.github_report")
local ui = require("agent_review.github_ui")
local ns = vim.api.nvim_create_namespace("agent_review_report")
local viewers = {}

local function notify(text)
  vim.notify(text, vim.log.levels.INFO, { title = "Agent Review" })
end

local function current()
  local view = viewers[vim.api.nvim_get_current_buf()]
  if view then return view.ref end
  local workspace = require("agent_review.scope").github()
  local session = workspace and require("agent_review.context").ordinary().sessions.active(workspace)
  local viewer = vim.b.agent_review_github
  local ref = session and handoff.bind(session.id, viewer and viewer.owner_win)
  if not ref or not ref.snapshot then
    notify("Open the branch PR first with Space r g o")
    return
  end
  if viewer and (session.id ~= viewer.session_id or not vim.deep_equal(viewer.expected_pr, ref.snapshot.pr)) then
    notify("PR changed; reopen the discussion first")
    return
  end
  return ref
end

function M.triage(ref)
  ref = ref or current()
  return ref and handoff.triage(ref)
end

local sections = {
  { "attention", "Needs attention", "DiagnosticWarn" },
  { "settled", "Settled", "DiagnosticOk" },
  { "other", "Other", "Title" },
}

local function timestamp(date)
  return date:sub(1, 16):gsub("T", " ") .. " UTC"
end

local function activity(thread)
  local reading = require("agent_review.github_reading")
  local message = thread.messages[#thread.messages]
  local date = reading.date(reading.activity(thread))
  local subject = ui.subject(thread)
  if thread.resolved ~= nil then subject = subject .. (thread.resolved and " · resolved" or " · open") end
  local teaser = reading.body(message):gsub("%s+", " "):gsub("%*%*", "")
  if vim.fn.strchars(teaser) > 110 then teaser = vim.fn.strcharpart(teaser, 0, 109) .. "…" end
  return (date ~= "" and date .. " · " or "") .. subject, teaser
end

local function render(view, status)
  local snapshot, report = view.ref.snapshot, status.report
  local lines, links, marks = {}, {}, {}
  local function line(text, group, sources)
    lines[#lines + 1] = text or ""
    marks[#lines], links[#lines] = group, sources
  end
  local open, by_id = 0, {}
  for _, thread in ipairs(snapshot.threads) do
    by_id[thread.id] = thread
    if thread.resolved == false then open = open + 1 end
  end
  line(("GitHub · %d open %s · cached %s"):format(open, open == 1 and "thread" or "threads",
    timestamp(snapshot.completed_at)), "Comment")
  if status.stale then
    line()
    line("Changed since Pi reviewed · t to request an update", "DiagnosticWarn")
    if status.revisionChanged then line("  PR revision changed") end
    if not status.revisionChanged and #status.changes == 0 then line("  PR details changed") end
    local removed, changes = 0, {}
    local reading = require("agent_review.github_reading")
    for _, change in ipairs(status.changes) do
      local thread = by_id[change.id]
      if thread then
        changes[#changes + 1] = { thread = thread, kind = change.kind, date = reading.activity(thread) or "" }
      else
        removed = removed + 1
      end
    end
    table.sort(changes, function(a, b)
      return a.date > b.date or (a.date == b.date and a.thread.id < b.thread.id)
    end)
    for _, change in ipairs(changes) do
      local thread = change.thread
      local author = thread.messages[#thread.messages].author.login:gsub("%c", " ")
      local subject, teaser = activity(thread)
      line(("  %s · @%s · %s"):format(change.kind, author, subject), "Identifier", { thread.id })
      if teaser ~= "" then line("    " .. teaser, nil, { thread.id }) end
    end
    if removed > 0 then line("  No longer in the cache: " .. removed) end
  end
  line()
  if not report then
    line("No Pi report yet", "Title")
    line("Press t to stage a review request in Pi. You decide when to send it.")
  else
    line((status.stale and "Previous assessment · outdated · " or "Reviewed by Pi · ") .. timestamp(report.generatedAt),
      status.stale and "DiagnosticWarn" or "Comment")
    line(report.summary, status.stale and "Comment" or "Title")
    for _, section in ipairs(sections) do
      local count = 0
      for _, item in ipairs(report.items) do
        if item.section == section[1] then
          if count == 0 then line(); line(section[2], section[3]) end
          local sources = {}
          for _, id in ipairs(item.sources) do
            if by_id[id] then sources[#sources + 1] = id end
          end
          local label = #sources == 0 and "source unavailable" or #sources == 1 and "1 source" or #sources .. " sources"
          line("  " .. item.title .. "  ·  " .. label, "Identifier", sources)
          line("    " .. item.detail, nil, sources)
          count = count + 1
        end
      end
      if count == 0 and section[1] == "attention" and not status.stale then
        line(); line("Needs attention · none flagged by Pi", "DiagnosticOk")
      end
    end
  end
  view.links = links
  local buf = view.buf
  vim.bo[buf].modifiable = true
  vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modifiable = false
  ui.highlight_messages(buf, ns, lines, { marks = marks })
  local title = ("Pi report · %s #%d"):format(snapshot.pr.repository:gsub("%c", " "), snapshot.pr.number)
  local footer = "t: ask Pi   l: discussions   Esc: close"
  if next(links) then footer = "Enter: sources   " .. footer end
  if view.resize then view.resize(title, footer, lines)
  else view.win, view.resize = ui.popup(buf, title, footer, lines) end
  for row = 1, #lines do
    if links[row] and #links[row] > 0 then
      vim.api.nvim_win_set_cursor(view.win, { row, 0 })
      break
    end
  end
end

function M.leave()
  local view = viewers[vim.api.nvim_get_current_buf()]
  if not view or not handoff.valid(view.ref) then return false end
  vim.api.nvim_win_close(view.win, false)
  return handoff.valid(view.ref)
end

local function browse(view, ids)
  local ref = view.ref
  if not handoff.valid(ref) then return end
  local selected
  if ids then
    if #ids == 0 then notify("Source no longer in the cached PR"); return end
    selected = {}
    for _, id in ipairs(ids) do selected[id] = true end
  end
  if not M.leave() then return end
  if ids and #ids == 1 then
    local rows = require("agent_review.github_reading").rows(ref.snapshot.threads, true)
    local matches = vim.tbl_filter(function(row) return row.id == ids[1] end, rows)
    if #matches == 1 then
      require("agent_review.github_review").view(ref.snapshot, matches[1], {
        session_id = ref.id, winid = ref.win, binding = ref,
      })
      return
    end
  end
  require("agent_review.picker").open({ session = ref.id, origin = "github", thread_ids = selected,
    title = selected and "Report sources" or nil, report_sources = selected ~= nil })
end

function M.open(ref, status)
  ref = ref or current()
  if not ref or not handoff.valid(ref) then return end
  if not status then
    local err
    status, err = model.inspect(ref.id)
    if not status then notify(err); return end
  end
  local existing = viewers[vim.api.nvim_get_current_buf()]
  if existing then render(existing, status); return existing.buf end
  if vim.b.agent_review_github then
    vim.api.nvim_win_close(0, false)
    if not handoff.valid(ref) then return end
  end
  local buf = vim.api.nvim_create_buf(false, true)
  local view = { buf = buf, ref = ref }
  viewers[buf] = view
  vim.bo[buf].bufhidden = "wipe"
  vim.b[buf].agent_review_github = { session_id = ref.id, owner_win = ref.win,
    expected_pr = vim.deepcopy(ref.snapshot.pr), report = true }
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf, once = true, callback = function() viewers[buf] = nil end,
  })
  render(view, status)
  local function map(key, desc, fn)
    vim.keymap.set("n", key, fn, { buffer = buf, nowait = true, desc = desc })
  end
  map("t", "Stage triage request for Pi", function() M.triage(ref) end)
  map("l", "Browse all discussions", function() browse(view) end)
  map("<CR>", "Open report sources", function()
    local ids = view.links[vim.api.nvim_win_get_cursor(view.win)[1]]
    if ids then browse(view, ids) else notify("Move to a finding or change to open its sources") end
  end)
  return buf
end

-- A reply from Pi must never take focus from the user's current work.
function M.saved(id, snapshot)
  if require("agent_review.context").ordinary().state.github_snapshot(id) ~= snapshot then return end
  local view = viewers[vim.api.nvim_get_current_buf()]
  if view and view.ref.snapshot == snapshot and handoff.valid(view.ref) then
    M.open(view.ref)
  else
    notify("Pi report saved for #" .. snapshot.pr.number .. " · Space r g p to read")
  end
end

return M
