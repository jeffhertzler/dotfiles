local M = {}

local state = require("agent_review.state")
local target = require("agent_review.target")

local function key(root, file)
  if root and root ~= "" then
    return "root:" .. vim.fs.normalize(root)
  end
  return "file:" .. vim.fs.normalize(file or "unknown")
end

M.key = key

function M.for_annotation(annotation)
  return key(annotation.root, annotation.target and annotation.target.file)
end

function M.current(bufnr)
  local context
  if bufnr then
    context = target.context_for_buffer(bufnr == 0 and vim.api.nvim_get_current_buf() or bufnr)
  else
    context = target.current_context()
  end
  if not context or not context.path then
    return nil
  end
  return key(context.root, context.path)
end

-- Branch review belongs to the focused window, not the most recently used
-- code buffer elsewhere. Directory views can own a checkout, but must
-- never become annotation targets or file-backed review sessions.
function M.github(bufnr, winid)
  if not bufnr or bufnr == 0 then bufnr = vim.api.nvim_get_current_buf() end
  local contexts = require("agent_review.context")
  if not vim.api.nvim_buf_is_valid(bufnr) or contexts.metadata(bufnr) then return nil end
  local viewer = vim.b[bufnr].agent_review_github
  local owner = viewer and viewer.owner_win or vim.b[bufnr].agent_review_picker_owner
  if owner then
    if not vim.api.nvim_win_is_valid(owner) then return nil end
    winid = owner
    bufnr = vim.api.nvim_win_get_buf(winid)
    if contexts.metadata(bufnr) then return nil end
  end
  local context = target.context_for_buffer(bufnr)
  if context and context.path then return key(context.root, context.path), context end
  local options = vim.bo[bufnr]
  local blank = vim.api.nvim_buf_get_name(bufnr) == "" and (options.buftype == ""
    or (options.buftype == "nofile" and options.filetype == ""))
  winid = winid or vim.api.nvim_get_current_win()
  if not vim.api.nvim_win_is_valid(winid) or vim.api.nvim_win_get_buf(winid) ~= bufnr then return nil end
  local dir
  if options.filetype == "oil" then
    -- Oil navigates independently of :pwd. Non-local adapters return nil.
    local oil = package.loaded.oil
    dir = oil and oil.get_current_dir(bufnr)
  elseif blank or options.filetype == "snacks_dashboard" then
    dir = vim.fn.getcwd(winid)
  end
  local root = dir and dir ~= "" and vim.fs.root(dir, ".git")
  if not root then return nil end
  return key(root), { root = root, backend = "git", from_directory = true }
end

function M.list(scope_key, context)
  if context and context.closed then return {} end
  local store = context and context.state or state
  if not scope_key then
    return store.list()
  end
  local result = {}
  for _, annotation in ipairs(store.list()) do
    if M.for_annotation(annotation) == scope_key then
      table.insert(result, annotation)
    end
  end
  return result
end

function M.current_annotations()
  local current = M.current()
  return current and M.list(current) or {}
end

function M.groups(context)
  local groups = {}
  for _, annotation in ipairs(M.list(nil, context)) do
    local scope_key = M.for_annotation(annotation)
    local group = groups[scope_key]
    if not group then
      local label = annotation.root
        or (annotation.target and vim.fn.fnamemodify(annotation.target.file, ":~"))
        or scope_key
      group = {
        key = scope_key,
        label = label,
        count = 0,
        open = 0,
        resolved = 0,
        stale = 0,
      }
      groups[scope_key] = group
    end
    group.count = group.count + 1
    if annotation.status == "resolved" then
      group.resolved = group.resolved + 1
    else
      group.open = group.open + 1
    end
    if annotation.freshness == "stale" then
      group.stale = group.stale + 1
    end
  end

  local result = vim.tbl_values(groups)
  table.sort(result, function(first, second)
    return first.label < second.label
  end)
  return result
end

return M
