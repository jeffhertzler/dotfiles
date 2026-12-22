-- A readable index followed by exact, copyable references. The same lines
-- appear in the discussion and the staged message, so they must be paste-safe.
local M = {}

-- Only the formatter inserts line breaks. Escape terminal controls, including
-- bracketed-paste terminators, in metadata, prose and source alike.
function M.field(value)
  local function escape(byte) return string.format("\\u%04x", byte:byte()) end
  local text = tostring(value):gsub("[%z\1-\31\127]", escape):gsub("\194([\128-\159])", escape)
  return text
end
local field = M.field

local function row(lines, label, value)
  if value then lines[#lines + 1] = string.format("  %-12s  %s", label, field(value)) end
end

local function timestamp(value)
  if not value then return "Time unavailable" end
  return (field(value):gsub("^(%d%d%d%d%-%d%d%-%d%d)T(%d%d:%d%d):%d%dZ$", "%1  %2 UTC"))
end

local function short(oid)
  return oid and field(oid):sub(1, 10) or "Unavailable"
end

local function revision(oid, pr, base)
  if oid == pr.head_oid then return "PR head" end
  if oid == base then return "merge base" end
  if oid == pr.base_oid then return "base tip" end
  return short(oid)
end

local function thread_details(summary, raw, index, thread, mapping, addressed, pr, base)
  local loc = thread.location or {}
  local subject = require("agent_review.github_ui").subject(thread)
  vim.list_extend(summary, { "", "### " .. (index and index .. ". " or "") .. field(subject) })
  vim.list_extend(raw, { "", index and ("### Thread " .. index .. " references") or "### Thread references" })
  row(raw, "Thread ID", thread.id)
  if thread.url ~= thread.messages[1].url then row(raw, "Thread", thread.url) end
  local state = thread.resolved == nil and "" or (thread.resolved and "Resolved on GitHub · " or "Open on GitHub · ")
  row(summary, "Status", state .. (addressed and "Addressed locally" or "Not addressed locally") .. (thread.outdated and " · Outdated" or ""))
  if thread.kind == "inline" then
    local source
    if mapping and mapping.mapped then
      source = "Verified at " .. revision(mapping.selected_oid, pr, base)
      if mapping.historical then source = source .. " (historical)" end
      local target = mapping.target
      row(raw, "Source", string.format("%s:%d–%d", mapping.selected_path, target.start_line, target.end_line))
      row(raw, "Revision", mapping.selected_oid == pr.head_oid and "PR head" or mapping.selected_oid)
    else
      source = mapping and ("Unmapped: " .. (mapping.reason or "no verified revision")) or "Checking local revision…"
    end
    row(summary, "Code", source)
    row(raw, "Side", loc.side)
    row(raw, "Start side", loc.start_side)
    if loc.original_line then row(raw, "Original", string.format("%d–%d", loc.original_start_line or loc.original_line, loc.original_line)) end
  end
  summary[#summary + 1] = ""
  for i, msg in ipairs(thread.messages) do
    local label = i == 1 and "Comment" or ("Reply " .. (i - 1))
    local author = msg.author.login == "[deleted]" and "[deleted]" or ("@" .. field(msg.author.login))
    row(summary, label, author .. "  ·  " .. timestamp(msg.created_at))
    if msg.commit and msg.commit ~= pr.head_oid then row(summary, "Commit", revision(msg.commit, pr, base)) end
    vim.list_extend(raw, { "", "### " .. label .. " · " .. author })
    row(raw, "Message ID", msg.id)
    row(raw, "Link", msg.url)
    row(raw, "Reply to", msg.reply_to)
    row(raw, "Posted", msg.created_at)
    if msg.updated_at ~= msg.created_at then row(raw, "Edited", msg.updated_at) end
    row(raw, "Commit", msg.commit == pr.head_oid and "PR head" or msg.commit)
    if msg.original_commit ~= msg.commit then row(raw, "Original", msg.original_commit) end
  end
end

function M.build(snapshot, threads, maps, addressed)
  local pr = snapshot.pr
  local base = maps and maps.base_oid or (snapshot.comparison and snapshot.comparison.base_oid)
  local summary = { "### " .. field(pr.repository) .. " #" .. pr.number }
  row(summary, "Title", pr.title)
  row(summary, "Refreshed", timestamp(snapshot.completed_at))
  row(summary, "PR head", short(pr.head_oid))
  row(summary, "Base tip", short(pr.base_oid) .. (base == pr.base_oid and "  ·  also the merge base" or ""))
  if base ~= pr.base_oid then row(summary, "Merge base", short(base)) end
  local raw = { "## Links and IDs" }
  row(raw, "Pull request", pr.url)
  row(raw, "Refreshed", snapshot.completed_at)
  row(raw, "PR head", pr.head_oid)
  row(raw, "Base tip", pr.base_oid)
  if base ~= pr.base_oid then row(raw, "Merge base", base) end
  for index, thread in ipairs(threads) do
    local mapping = maps and maps.threads[thread.id]
    thread_details(summary, raw, #threads > 1 and index or nil, thread, mapping, addressed(thread.id), pr, base)
  end
  return summary, raw
end

return M
