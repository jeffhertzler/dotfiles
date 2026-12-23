-- Pi reports are local interpretations of a published cache, not part of it.
local M = {}
local contexts = require("agent_review.context")

local function digest(values)
  return vim.fn.sha256(vim.json.encode(values))
end

-- Hash ordered arrays, never Lua dictionaries (key order can change on reload).
-- Omit viewer permissions, local progress and any prepared diff comparison.
local function fields(source, names)
  local values = {}
  for i, name in ipairs(names) do
    local value = source[name]
    values[i] = value == nil and vim.NIL or value
  end
  return values
end

local function thread_digest(thread)
  local messages = {}
  for i, message in ipairs(thread.messages) do
    messages[i] = {
      message.author.login, message.author.kind,
      fields(message, { "id", "body", "url", "created_at", "updated_at", "review_id", "review_state",
        "reply_to", "commit", "original_commit" }),
    }
  end
  return digest({
    fields(thread, { "id", "kind", "url", "resolved", "resolved_by", "outdated", "review_state" }),
    fields(thread.location or {}, { "path", "side", "start_side", "line", "start_line", "original_line", "original_start_line" }),
    messages,
  })
end

local function token(session, pr, baseline)
  local threads, ids = {}, vim.tbl_keys(baseline.threads)
  table.sort(ids)
  for _, id in ipairs(ids) do
    threads[#threads + 1] = { id, baseline.threads[id] }
  end
  return digest({ session.id, session.workspace, session.root or "", pr.hostname:lower(), pr.repository_id,
    pr.id, pr.number, baseline.revision, baseline.metadata, threads })
end

local function text(value, limit)
  return type(value) == "string" and #value <= limit and value:find("%S")
    and not value:find("%c") and not value:find("\194[\128-\159]") and not value:find("\226\128[\168\169]")
end

local function current(store, session_id)
  if contexts.metadata(0) then return nil, "GitHub review is unavailable in Pi feedback" end
  if store.persistence.status().load_failed then return nil, "Review state failed to load" end
  local session = store.sessions.get(session_id)
  local snapshot = store.state.github_snapshot(session_id)
  if not session or store.sessions.active(session.workspace) ~= session or not snapshot or snapshot.root ~= session.root then
    return nil, "No cached PR for this active session and checkout"
  end
  local pr = snapshot.pr
  local baseline = {
    revision = digest({ pr.base_oid, pr.head_oid }),
    metadata = digest(fields(pr, { "repository", "title", "url", "head_repository" })),
    threads = vim.empty_dict(),
  }
  for _, thread in ipairs(snapshot.threads) do
    if not text(thread.id, 512) then return nil, "Invalid cached GitHub thread ID" end
    baseline.threads[thread.id] = thread_digest(thread)
  end
  baseline.token = token(session, pr, baseline)
  return baseline
end

function M.inspect(session_id)
  local store = contexts.ordinary()
  local baseline, err = current(store, session_id)
  if not baseline then return nil, err end
  local previous = store.state.github_reports()[session_id]
  local result = { token = baseline.token, stale = false, revisionChanged = false, changes = {} }
  if not previous then return result end
  result.report = vim.deepcopy(previous.report)
  result.stale = previous.token ~= baseline.token
  result.revisionChanged = previous.revision ~= baseline.revision
  for id, hash in pairs(baseline.threads) do
    if previous.threads[id] ~= hash then
      table.insert(result.changes, { id = id, kind = previous.threads[id] and "changed" or "new" })
    end
  end
  for id in pairs(previous.threads) do
    if not baseline.threads[id] then table.insert(result.changes, { id = id, kind = "removed" }) end
  end
  table.sort(result.changes, function(a, b) return a.id < b.id end)
  return result
end

local function only(object, allowed)
  if type(object) ~= "table" then return false end
  for key in pairs(object) do if not allowed[key] then return false end end
  return true
end

local sections = { attention = true, settled = true, other = true }
local item_fields = { section = true, title = true, detail = true, sources = true }
local function validate_body(body, threads)
  if not text(body.summary, 2048) then return false, "Expected a single-line summary (1–2048 bytes)" end
  if not vim.islist(body.items) or #body.items > 100 then return false, "Expected an array of up to 100 items" end
  -- Bound raw RPC and persisted text too. The CLI also counts JSON overhead.
  local bytes = #body.summary
  for i, item in ipairs(body.items) do
    local prefix = "GitHub report item " .. i .. ": "
    if not only(item, item_fields) or not sections[item.section] then return false, prefix .. "invalid fields or section" end
    if not text(item.title, 256) or not text(item.detail, 4096) then
      return false, prefix .. "expected a title (1–256 bytes) and detail (1–4096 bytes) without controls"
    end
    if not vim.islist(item.sources) or #item.sources < 1 or #item.sources > 500 then
      return false, prefix .. "expected an array of 1–500 sources"
    end
    bytes = bytes + #item.title + #item.detail
    local seen = {}
    for _, id in ipairs(item.sources) do
      if not threads[id] or seen[id] then return false, prefix .. "unknown or duplicate source thread ID" end
      seen[id] = true
      bytes = bytes + #id
    end
    if bytes > 48 * 1024 then return false, "GitHub report exceeds 48 KiB" end
  end
  return true
end

local function is_digest(value)
  return type(value) == "string" and #value == 64 and value:match("^[0-9a-f]+$")
end

-- Reconstruct the token with the stored baseline but the *current* checkout,
-- session and PR identity. Removed sources remain valid only in that baseline.
function M.validate(reports, snapshots, sessions)
  if type(reports) ~= "table" or vim.islist(reports) then return false end
  for id, entry in pairs(reports) do
    if not snapshots[id] or not sessions[id]
      or not only(entry, { token = true, revision = true, metadata = true, threads = true, report = true })
      or not is_digest(entry.revision) or not is_digest(entry.metadata)
      or type(entry.threads) ~= "table" or vim.islist(entry.threads) then return false end
    for thread_id, hash in pairs(entry.threads) do
      if not text(thread_id, 512) or not is_digest(hash) then return false end
    end
    local report = entry.report
    if entry.token ~= token(sessions[id], snapshots[id].pr, entry)
      or not only(report, { summary = true, items = true, generatedAt = true })
      or type(report.generatedAt) ~= "string" or not report.generatedAt:match("^%d%d%d%d%-%d%d%-%d%dT%d%d:%d%d:%d%dZ$")
      or not validate_body(report, entry.threads) then return false end
  end
  return true
end

function M.save(session_id, payload)
  if not only(payload, { schemaVersion = true, token = true, summary = true, items = true })
    or payload.schemaVersion ~= 1 or not is_digest(payload.token) then
    return false, "Expected GitHub report schemaVersion 1, token, summary and items only"
  end
  local store = contexts.ordinary()
  local baseline, err = current(store, session_id)
  if not baseline then return false, err end
  if payload.token ~= baseline.token then return false, "Stale GitHub report token; read the cached PR again" end
  local valid, invalid = validate_body(payload, baseline.threads)
  if not valid then return false, invalid end
  if not store.persistence.status().enabled then return false, "Review persistence is disabled" end
  baseline.report = {
    summary = payload.summary, items = vim.deepcopy(payload.items), generatedAt = os.date("!%Y-%m-%dT%H:%M:%SZ"),
  }

  -- Publish synchronously; don't enqueue a second save or expose a failed
  -- report to change listeners. save_now atomically replaces the state file.
  local reports = store.state.github_reports()
  local previous = reports[session_id]
  reports[session_id] = baseline
  local ok, saved, failure = pcall(store.persistence.save_now)
  if not ok or not saved then
    reports[session_id] = previous
    return false, tostring(ok and (failure or "Failed to save GitHub report") or saved)
  end
  return true
end

return M
