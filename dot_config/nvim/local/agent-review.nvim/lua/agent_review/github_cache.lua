-- Validation at the persistence boundary. Invalid caches make the entire
-- document read-only, just like malformed private annotations.
local M = {}
local function text(value) return type(value) == "string" and value ~= "" end
local function optional(value, kind) return value == nil or type(value) == kind end
local function line(value) return value == nil or (type(value) == "number" and value > 0 and value % 1 == 0) end

function M.validate(snapshots, sessions)
  if type(snapshots) ~= "table" then return nil, "invalid GitHub snapshot metadata" end
  local result = {}
  for session_id, snapshot in pairs(snapshots) do
    local session = sessions[session_id]
    local pr = type(snapshot) == "table" and snapshot.pr
    if not session or type(pr) ~= "table" or snapshot.root ~= session.root
      or not text(snapshot.completed_at) or not vim.islist(snapshot.threads)
      or not text(pr.hostname) or not text(pr.repository) or not text(pr.id)
      or not text(pr.repository_id) or not text(pr.head_oid) or not text(pr.base_oid)
      or not text(pr.url) or not text(pr.title)
      or type(pr.number) ~= "number" or pr.number < 1 or pr.number % 1 ~= 0 then
      return nil, "invalid GitHub snapshot or checkout binding"
    end
    local ids = {}
    for _, thread in ipairs(snapshot.threads) do
      if type(thread) ~= "table" or not text(thread.id) or ids[thread.id]
        or not vim.tbl_contains({ "inline", "file", "discussion", "review" }, thread.kind)
        or not vim.islist(thread.messages) or #thread.messages == 0
        or not optional(thread.resolved, "boolean") or not optional(thread.outdated, "boolean") then
        return nil, "invalid GitHub thread"
      end
      ids[thread.id] = true
      local message_ids = {}
      for _, message in ipairs(thread.messages) do
        if type(message) ~= "table" or not text(message.id) or message_ids[message.id]
          or type(message.body) ~= "string" or type(message.author) ~= "table"
          or not text(message.author.login) or not text(message.author.kind)
          or message.review_state == "PENDING" then
          return nil, "invalid or unpublished GitHub message"
        end
        message_ids[message.id] = true
      end
      if thread.location then
        local location = thread.location
        if type(location) ~= "table" or not optional(location.path, "string")
          or not optional(location.side, "string") or not line(location.line) or not line(location.start_line)
          or not line(location.original_line) or not line(location.original_start_line) then
          return nil, "invalid GitHub coordinates"
        end
      end
    end
    result[session_id] = vim.deepcopy(snapshot)
  end
  return result
end
return M
