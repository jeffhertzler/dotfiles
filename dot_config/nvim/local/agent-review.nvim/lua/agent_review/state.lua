local function new()
local M = {}

local annotations = {}
local github_snapshots = {}
local github_id_hashes = {}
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
local function remember_ids(snapshot)
  local function reserve(id)
    if type(id) == "string" then github_id_hashes[vim.fn.sha256(id)] = true end
  end
  reserve(snapshot.pr.id)
  reserve(snapshot.pr.repository_id)
  for _, thread in ipairs(snapshot.threads) do
    reserve(thread.id)
    for _, message in ipairs(thread.messages) do
      reserve(message.id)
      reserve(message.review_id)
      reserve(message.reply_to)
    end
  end
end

function M.is_github_id(id)
  return type(id) == "string" and (vim.startswith(id, "github:") or github_id_hashes[vim.fn.sha256(id)] == true)
end

function M.github_id_hashes()
  return github_id_hashes
end

function M.set_github_snapshot(session_id, snapshot)
  if snapshot then remember_ids(snapshot) end
  github_snapshots[session_id] = vim.deepcopy(snapshot)
  notify_change()
end

function M.replace_github_snapshots(snapshots, id_hashes)
  github_snapshots = snapshots or {}
  github_id_hashes = id_hashes or {}
  for _, snapshot in pairs(github_snapshots) do remember_ids(snapshot) end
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
