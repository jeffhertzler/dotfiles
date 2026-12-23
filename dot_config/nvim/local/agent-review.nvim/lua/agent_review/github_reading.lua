-- Derived reading views only. Never add locations, IDs or resolution state
-- to a published record. A summary excerpt still belongs to its one review.
local M = {}

local function rabbit(msg)
  return msg.author.kind == "Bot" and msg.author.login == "coderabbitai"
    and msg.body:find("<!-- coderabbit-ai-generated:", 1, true)
end

local function passed(msg)
  return msg.author.kind == "Bot" and msg.author.login == "snyk-io"
    and msg.body:find("Snyk checks have passed. No issues have been found", 1, true)
end

local noise = {
  ["Analysis chain"] = true, ["Learnings added"] = true, ["Learnings used"] = true,
  ["Prompt for AI Agents"] = true, ["Prompt to fix all issues"] = true,
  ["Review info"] = true, ["CodeRabbit Verify"] = true,
}

local function decorations(line)
  return (line:gsub("<picture>.-</picture>", ""):gsub("</?strong>", ""):gsub("</?code>", "`"))
end

-- Recognize complete, balanced details blocks and leave fenced examples alone.
-- If the bot changes format, keep the text rather than swallowing the rest.
local function clean(lines)
  local out, blocks, fence, comment = {}, {}, nil, false
  for _, line in ipairs(lines) do
    local marker = line:match("^%s*(```+)") or line:match("^%s*(~~~+)")
    if fence then
      out[#out + 1] = line
      if marker and marker:sub(1, #fence) == fence and vim.trim(line) == marker then fence = nil end
    elseif marker then
      fence = marker
      out[#out + 1] = line
    elseif comment or line:match("^%s*<!%-%-") then
      comment = not line:find("-->", 1, true)
    elseif line == "<details>" then
      blocks[#blocks + 1] = { start = #out }
    elseif line == "</details>" then
      local block = table.remove(blocks)
      if block and block.skip then
        for i = #out, block.start + 1, -1 do out[i] = nil end
      end
    elseif line:match("^<summary>") then
      local label = vim.trim(decorations(line):gsub("<[^>]+>", ""))
      if blocks[#blocks] then blocks[#blocks].skip = noise[label] end
      out[#out + 1] = label
    elseif line:match("^</?d[dl]>$") or line:match("^</?h6>$") or line == "<br>" or line == "---"
      or line:find("<!-- {\"checkboxId\"", 1, true) or line:match("^<a .-<picture>")
      or line == "<sub><i>You are interacting with an AI system.</i></sub>"
      or line == "> [!TIP]" or line == "> For best results, initiate chat on the files or code changes."
      or line:match("^%*%*<picture>.-%*%* · %*%*") then
      -- Bot controls, badges and layout wrappers.
    elseif line:find("%S") then
      out[#out + 1] = decorations(line)
    elseif #out > 0 and out[#out] ~= "" then
      out[#out + 1] = ""
    end
  end
  if comment or #blocks > 0 or fence then return nil end
  return vim.trim(table.concat(out, "\n"))
end

function M.body(msg)
  if passed(msg) then return "Snyk checks passed. No issues found." end
  if not rabbit(msg) then return msg.body end
  local source = msg.body:gsub("\r\n", "\n")
  local body = clean(vim.split(source, "\n", { plain = true }))
  if body == "" then
    -- Some reviews contain only a prompt. Surface the check itself, not
    -- instructions to another agent. The full source stays available in d.
    local checks = source:match("Failed pre%-merge checks:%s*(.-)\n```")
    return checks and ("Failed pre-merge checks:\n" .. checks) or "Automated review report · d for original"
  end
  return body or msg.body
end

-- Only the severity is informative in a badge strip. Do not interpret
-- matching text in user comments, examples or replies from other bots.
function M.severity(msg)
  if rabbit(msg) then return msg.body:match("\n%*%*<picture>[^\n]-</picture> (%a+)%*%* · ") end
end

-- Overlays refresh on edits; parse a given published message only once.
local headings = setmetatable({}, { __mode = "k" })
function M.inline(msg)
  if not rabbit(msg) then return msg.body end
  if not headings[msg] then
    local body = M.body(msg)
    headings[msg] = body:match("^%*%*([^\n]+)%*%*\n") or body
  end
  return headings[msg]
end

function M.split_fix(msg, body)
  if rabbit(msg) then
    local prose, fix = body:match("^(.-)\n+(Suggested fix\n.*)$")
    if prose and prose ~= "" then return prose, fix end
  end
  return body
end

-- Only split CodeRabbit's explicitly counted outside-diff section. Require
-- all boundaries and a matching file reference; never infer a Git anchor.
function M.findings(thread)
  local msg = thread.messages[1]
  if thread.kind ~= "review" or #thread.messages ~= 1 or not rabbit(msg) then return end
  local count = tonumber(msg.body:match("Outside diff range comments %((%d+)%)"))
  if not count or count < 1 then return end
  local result, part, rest = {}, nil, {}
  for _, line in ipairs(vim.split(msg.body:gsub("\r\n", "\n"), "\n", { plain = true })) do
    if line:match("^> <summary><strong>.-</summary><blockquote>$") then
      if part then return end
      local severity, title, short = decorations(line):match("<summary>%s*(.-) · (.-) · `([^`]+:%d+)`</summary>")
      if not title then return end
      part = { severity = severity, title = title, short = short, lines = {} }
    elseif part and line == "> </blockquote></details>" then
      local body = clean(part.lines)
      if not body then return end
      local path = body:match("^`([^`\n]+:%d+)`\n")
      if not path or path:match("[^/]+$") ~= part.short then return end
      part.path, part.index = path, #result + 1
      part.body = vim.trim(body:sub(#path + 3))
      if part.body == "" then return end
      part.lines = nil
      result[#result + 1], part = part, nil
    elseif part then
      if not line:match("^>") then return end
      part.lines[#part.lines + 1] = line:gsub("^> ?", "")
    elseif not (line == "> <details>" or line == "> [!CAUTION]" or line:match("^>%s*$")
      or line:match("^> Some comments are outside the diff") or line:match("^> .-Outside diff range comments %(%d+%)")) then
      rest[#rest + 1] = line
    end
  end
  if not part and #result == count and clean(rest) == "" then return result end
end

local function report(thread)
  local msg = thread.messages[1]
  if thread.kind == "review" then
    if thread.review_state == "APPROVED" and not msg.body:find("%S") then return "Approved" end
    if rabbit(msg) then
      local body = M.body(msg)
      if body:match("^%*%*Actionable comments posted: %d+%*%*$") then
        return thread.review_state == "CHANGES_REQUESTED" and "Changes requested" or "Review summary"
      end
      if body:match("^Automated review report") then return "Review report" end
    end
  elseif thread.kind == "discussion" then
    if passed(msg) then return "Checks passed" end
    if rabbit(msg) and msg.body:find("<!-- walkthrough_start -->", 1, true) then return "Walkthrough" end
  end
end

-- Use the file's parent for ambiguous names like index.ts.
local function filename(path)
  local name = vim.fs.basename(path)
  if name:match("^index%.") then return path:match("[^/]+/[^/]+$") or name end
  return name
end

function M.label(thread, location, summary, state)
  local author = "@" .. thread.messages[1].author.login
  if thread.finding then return filename(thread.finding.path) .. " · excerpt" end
  if thread.report then return thread.report .. " · " .. author end
  if location ~= "" then return filename(location) end
  if thread.kind == "discussion" then return author end
  if rabbit(thread.messages[1]) and summary:match("^Failed pre%-merge checks:") then return "Reported check" end
  return state:lower():gsub("_", " ")
end

function M.headline(thread, summary)
  if thread.report then return "" end
  local text = rabbit(thread.messages[1]) and summary:match("^%*%*(.-)%*%*%s") or summary
  text = text:gsub("%*%*", ""):gsub("`", "")
  if thread.kind == "discussion" then
    text = text:gsub("^@[%w_%-]+%s+", ""):gsub("^On the review of %x+:%s*%-?%s*", "")
    -- Prefer the bot's own words to its revision preamble. This affects
    -- only the one-line teaser, never resolution or local status.
    if rabbit(thread.messages[1]) and text:match("^At revision %x+,") then
      text = text:match("%.%s+(I .+)") or text
    end
  elseif rabbit(thread.messages[1]) then
    text = text:gsub("^Failed pre%-merge checks:%s*%-?%s*", "")
  end
  return text ~= "" and text or ("@" .. thread.messages[1].author.login)
end

-- Only a posted comment or reply is new activity. In particular, edits to
-- an old bot report must not put it ahead of a newer conversation.
function M.activity(thread)
  local latest
  for _, msg in ipairs(thread.messages) do
    local date = msg.created_at
    if type(date) == "string" and date:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d") and (not latest or date > latest) then
      latest = date
    end
  end
  return latest
end

local months = { "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec" }
function M.date(timestamp)
  if type(timestamp) ~= "string" then return "" end
  local year, month, day = timestamp:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)")
  if not year or not months[tonumber(month)] then return "" end
  return months[tonumber(month)] .. " " .. day .. (year == os.date("!%Y") and "" or " " .. year)
end

local function newest_first(rows)
  -- Stable ties keep excerpts from one review in their published order.
  -- Undated entries in older snapshots retain their slots.
  local dated, slots = {}, {}
  for i, row in ipairs(rows) do
    local date = M.activity(row)
    if date then
      slots[#slots + 1] = i
      dated[#dated + 1] = { row = row, date = date, index = i }
    end
  end
  table.sort(dated, function(a, b) return a.date > b.date or (a.date == b.date and a.index < b.index) end)
  for i, entry in ipairs(dated) do rows[slots[i]] = entry.row end
end

-- Shared order for the picker and next/previous. Ordinary threads keep their
-- identity; only the temporary display copies carry presentation metadata.
function M.rows(threads, expand, include_empty)
  local rows, excerpts, reports = {}, {}, {}
  for _, thread in ipairs(threads) do
    local msg = thread.messages[1]
    if include_empty or not (thread.kind == "review" and thread.review_state == "COMMENTED" and not msg.body:find("%S")) then
      local parts = M.findings(thread)
      if parts then
        for _, part in ipairs(parts) do excerpts[#excerpts + 1] = vim.tbl_extend("force", thread, { finding = part }) end
      else
        local label = report(thread)
        if label then
          reports[#reports + 1] = vim.tbl_extend("force", thread, { report = label })
        else
          rows[#rows + 1] = thread
        end
      end
    end
  end
  if #excerpts > 0 then
    local active, other = {}, {}
    for _, thread in ipairs(rows) do
      if (thread.kind == "inline" or thread.kind == "file") and not thread.resolved and not thread.outdated then
        active[#active + 1] = thread
      else
        other[#other + 1] = thread
      end
    end
    rows = vim.list_extend(vim.list_extend(active, excerpts), other)
  end
  newest_first(rows)
  newest_first(reports)
  if expand or #reports < 2 or #rows == 0 then return vim.list_extend(rows, reports), {} end
  return rows, reports
end

return M
