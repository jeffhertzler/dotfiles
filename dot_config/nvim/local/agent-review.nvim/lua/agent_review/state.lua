local function new()
local M = {}

local annotations = {}
local github_snapshots = {}
local github_reports = {}
local github_id_hashes = {}
local github_thread_keys = {}
local addressed = {}
local next_id = 1
local listeners = {}

local function notify_change()
  for _, listener in ipairs(listeners) do
    listener(annotations)
  end
end

local function update_next_id(annotation)
  local number = annotation.id and annotation.id:match("^review%-(%d+)$")
  if number then
    next_id = math.max(next_id, tonumber(number) + 1)
  end
end

function M.add(annotation)
  if not annotation.id then
    repeat
      annotation.id = string.format("review-%d", next_id)
      next_id = next_id + 1
    until not M.get(annotation.id)
  end
  table.insert(annotations, annotation)
  update_next_id(annotation)
  notify_change()
  return annotation
end

function M.list()
  return annotations
end

function M.get(id)
  for _, annotation in ipairs(annotations) do
    if annotation.id == id then
      return annotation
    end
  end
end

function M.remove(id)
  for index, annotation in ipairs(annotations) do
    if annotation.id == id then
      table.remove(annotations, index)
      notify_change()
      return annotation
    end
  end
  return false
end

function M.clear()
  local previous = annotations
  annotations = {}
  next_id = 1
  notify_change()
  return previous
end

function M.replace(loaded)
  annotations = loaded or {}
  next_id = 1
  for _, annotation in ipairs(annotations) do
    update_next_id(annotation)
  end
end

-- Remote snapshots are canonical read-only caches, never local annotations.
function M.github_snapshot(session_id)
  return github_snapshots[session_id]
end

function M.github_snapshots()
  return github_snapshots
end

-- Keep a membership index, not old PRs or raw IDs. A cache clear or a
-- different PR must not turn a displayed GitHub ID into a valid new RPC ID.
local function index_snapshot(snapshot)
  local function reserve(id)
    if type(id) == "string" then github_id_hashes[vim.fn.sha256(id)] = true end
  end
  local pr, keys = snapshot.pr, {}
  reserve(pr.id)
  reserve(pr.repository_id)
  for _, thread in ipairs(snapshot.threads) do
    reserve(thread.id)
    -- Only the current snapshot indexes raw thread IDs. Durable per-session
    -- markers outlive that cache, including changes of head/base or repo name.
    keys[thread.id] = vim.fn.sha256(vim.json.encode({
      snapshot.root or "", pr.hostname:lower(), pr.repository_id, pr.id, thread.id,
    }))
    for _, message in ipairs(thread.messages) do
      reserve(message.id)
      reserve(message.review_id)
      reserve(message.reply_to)
    end
  end
  return keys
end

function M.is_github_id(id)
  return type(id) == "string" and (vim.startswith(id, "github:") or github_id_hashes[vim.fn.sha256(id)] == true)
end

function M.github_id_hashes()
  return github_id_hashes
end

function M.github_reports()
  return github_reports
end

function M.set_github_snapshot(session_id, snapshot)
  local previous = github_snapshots[session_id]
  if github_reports[session_id] and (not snapshot or not previous
    or previous.root ~= snapshot.root or previous.pr.hostname:lower() ~= snapshot.pr.hostname:lower()
    or previous.pr.repository_id ~= snapshot.pr.repository_id or previous.pr.id ~= snapshot.pr.id
    or previous.pr.number ~= snapshot.pr.number) then
    github_reports[session_id] = nil
  end
  github_thread_keys[session_id] = snapshot and index_snapshot(snapshot) or nil
  github_snapshots[session_id] = vim.deepcopy(snapshot)
  notify_change()
end

function M.replace_github_snapshots(snapshots, id_hashes, reports)
  github_snapshots = snapshots or {}
  github_reports = reports or {}
  github_id_hashes = id_hashes or {}
  github_thread_keys = {}
  for id, snapshot in pairs(github_snapshots) do github_thread_keys[id] = index_snapshot(snapshot) end
end

function M.github_addressed(session_id, thread_id)
  local keys, markers = github_thread_keys[session_id], addressed[session_id]
  return keys and markers and markers[keys[thread_id]] == true or false
end

function M.set_github_addressed(session_id, thread_id, value)
  local store = require("agent_review.context").ordinary()
  if store.state ~= M then return false, "GitHub review is unavailable in Pi feedback" end
  if type(value) ~= "boolean" then return false, "Addressed must be a boolean" end
  local keys = github_thread_keys[session_id]
  local key = keys and keys[thread_id]
  local session = store.sessions.get(session_id)
  if not key or not session or github_snapshots[session_id].root ~= session.root then
    return false, "GitHub thread not found in the current session cache"
  end
  if store.persistence.status().load_failed then return false, "Review state failed to load; cannot save markers" end
  if M.github_addressed(session_id, thread_id) == value then return true end

  local markers = addressed[session_id] or {}
  markers[key] = value or nil
  addressed[session_id] = next(markers) and markers or nil
  notify_change()
  return true
end

function M.github_addressed_markers()
  return addressed
end

function M.replace_github_addressed(markers)
  addressed = markers or {}
end

function M.changed()
  notify_change()
end

function M.on_change(listener)
  table.insert(listeners, listener)
  return function()
    for index, candidate in ipairs(listeners) do
      if candidate == listener then
        table.remove(listeners, index)
        return
      end
    end
  end
end

return M
end

return require("agent_review.context").proxy("state", new)
