-- Read-only local revision mapping. Remote coordinates are never relocated.
local M = {}
local git_env = { GIT_OPTIONAL_LOCKS = "0", GIT_NO_REPLACE_OBJECTS = "1", GIT_NO_LAZY_FETCH = "1" }
local function oid(value)
  return type(value) == "string" and (#value == 40 or #value == 64) and value:match("^[0-9a-fA-F]+$") ~= nil
end
local function path(value)
  if type(value) ~= "string" or value == "" or value:find("%z") or value:sub(1, 1) == "/" then return false end
  for component in value:gmatch("[^/]+") do if component == ".." or component == "." then return false end end
  return true
end
local function integer(value) return type(value) == "number" and value > 0 and value % 1 == 0 end
local function slice(lines, first, last)
  local out = {}
  for index = math.max(1, first), math.min(#lines, last) do out[#out + 1] = lines[index] end
  return out
end
local function anchor(lines, first, last)
  return { before = slice(lines, first - 3, first - 1), selected = slice(lines, first, last), after = slice(lines, last + 1, last + 3) }
end

function M.read_options()
  return { env = vim.deepcopy(git_env), timeout = 10000, require_blob = true }
end

function M.prepare(snapshot, callback)
  local cancelled, active = false, nil
  local result = { head_oid = snapshot.pr.head_oid, threads = {}, files = {} }
  local handle = { cancel = function()
    cancelled = true
    if active then pcall(active.kill, active, 15) end
  end }
  local function finish() if not cancelled then callback(result) end end
  local function run(args, done)
    if cancelled then return end
    local argv = vim.list_extend({ "git", "-C", snapshot.root }, args)
    local ok, process = pcall(vim.system, argv, { text = true, env = git_env, timeout = 10000 }, function(response)
      vim.schedule(function() if not cancelled then done(response) end end)
    end)
    if ok then active = process else done({ code = 1, stderr = tostring(process) }) end
  end
  local loaded = {}
  local function file_at(revision, file, done)
    local key = revision .. ":" .. file
    if loaded[key] then done(loaded[key].error, loaded[key].lines); return end
    require("agent_diff.git").load_revision(snapshot.root, file, revision, function(err, lines)
      if cancelled then return end
      -- Validate this immutable blob once, not once per thread in the file.
      for _, line in ipairs(lines or {}) do
        if line:find("\0", 1, true) then lines = nil; break end
      end
      loaded[key] = { error = err, lines = lines }
      done(err, lines)
    end, M.read_options())
  end
  local function map_threads()
    local index, yielding = 0, false
    local function next_thread()
      if cancelled then return end
      if index > 0 and index % 64 == 0 and not yielding then
        yielding = true; vim.schedule(next_thread); return
      end
      yielding = false
      index = index + 1
      local thread = snapshot.threads[index]
      if not thread then finish(); return end
      local location = thread.location or {}
      local mapping = { mapped = false, reason = "Discussion has no inline code location" }
      result.threads[thread.id] = mapping
      if not snapshot.root then mapping.reason = "No Git checkout binding"; next_thread(); return end
      if thread.kind ~= "inline" then next_thread(); return end
      if not path(location.path) or (location.side ~= "old" and location.side ~= "new") then
        mapping.reason = "Invalid or unavailable original path/side"; next_thread(); return
      end
      local expected_start_side = location.side == "old" and "LEFT" or "RIGHT"
      if location.start_side and location.start_side ~= expected_start_side then
        mapping.reason = "Cross-side range cannot be mapped safely"; next_thread(); return
      end
      local selected, first, last, old_path, display_path
      local base, head = result.base_oid, result.head_oid
      if thread.outdated then
        -- GitHub exposes original head commits, not the original old-side
        -- merge base. Never infer that historical base from today's branches.
        if location.side ~= "new" then
          mapping.reason = "Original old-side comparison revision unavailable"; next_thread(); return
        end
        selected = thread.messages[1] and thread.messages[1].original_commit
        if not oid(selected) then mapping.reason = "Original commit unavailable"; next_thread(); return end
        first, last = location.original_start_line or location.original_line, location.original_line
        base, head = selected, selected -- exact historical file, not a guessed PR diff
        old_path, display_path = location.path, location.path
        mapping.historical = true
      else
        if not base then mapping.reason = result.reason or "PR comparison revisions unavailable"; next_thread(); return end
        local matches = {}
        for _, file in ipairs(result.files) do
          if file.path == location.path or file.old_path == location.path then matches[#matches + 1] = file end
        end
        if #matches ~= 1 then mapping.reason = "Path absent or ambiguous in PR comparison"; next_thread(); return end
        local file = matches[1]
        if location.side == "new" and file.path ~= location.path then
          mapping.reason = "Current head filename cannot be verified"; next_thread(); return
        end
        if location.side == "old" and file.old_path and file.old_path ~= location.path then
          mapping.reason = "Original renamed filename unavailable; Git rename guesses are not remote coordinates"; next_thread(); return
        end
        old_path, display_path = file.old_path or file.path, file.path
        selected = location.side == "old" and base or head
        first, last = location.start_line or location.line, location.line
      end
      if not integer(first) or not integer(last) or last < first then
        mapping.reason = "Line range unavailable or invalid"; next_thread(); return
      end
      local selected_path = location.side == "old" and old_path or display_path
      file_at(selected, selected_path, function(err, lines)
        if err or not lines or last > #lines then
          mapping.reason = "Referenced commit/file/range unavailable locally"; next_thread(); return
        end
        mapping.mapped, mapping.reason = true, nil
        mapping.root, mapping.selected_oid = snapshot.root, selected
        mapping.base_oid, mapping.head_oid = base, head
        mapping.path, mapping.old_path, mapping.selected_path = display_path, old_path, selected_path
        mapping.target = { file = display_path, side = location.side, start_line = first, end_line = last,
          selection = "line", column_encoding = "utf-8-byte" }
        mapping.anchor, mapping.source_lines = anchor(lines, first, last), lines
        next_thread()
      end)
    end
    next_thread()
  end
  local function unavailable(reason)
    result.reason = reason
    map_threads()
  end
  if not snapshot.root or not oid(snapshot.pr.base_oid) or not oid(snapshot.pr.head_oid) then
    vim.schedule(function() unavailable("PR checkout or revision identity unavailable") end)
    return handle
  end
  run({ "rev-parse", "--is-shallow-repository" }, function(shallow)
    if shallow.code ~= 0 or vim.trim(shallow.stdout or "") ~= "false" then
      unavailable("Complete local commit history unavailable"); return
    end
    run({ "merge-base", "--all", snapshot.pr.base_oid, snapshot.pr.head_oid }, function(response)
      local bases = vim.split(vim.trim(response.stdout or ""), "\n", { trimempty = true })
      if response.code ~= 0 or #bases ~= 1 or not oid(bases[1]) then
        unavailable("PR merge base unavailable or ambiguous; fetch missing objects explicitly"); return
      end
      result.base_oid = bases[1]
      run({ "diff", "--no-ext-diff", "--no-textconv", "--name-status", "-z", "--find-renames", result.base_oid, result.head_oid, "--" }, function(diff)
        if diff.code ~= 0 then unavailable("PR comparison files unavailable"); return end
        local fields = vim.split(diff.stdout or "", "\0", { plain = true, trimempty = true })
        local index = 1
        while index <= #fields do
          local status, file = fields[index], fields[index + 1]
          if not file or not path(file) then result.base_oid = nil; unavailable("Invalid PR file comparison"); return end
          if status:match("^[RC]%d+$") then
            local new = fields[index + 2]
            if not path(new) then result.base_oid = nil; unavailable("Invalid rename comparison"); return end
            result.files[#result.files + 1] = { path = new, old_path = file, status = status:sub(1, 1) }
            index = index + 3
          else
            result.files[#result.files + 1] = { path = file, status = status:sub(1, 1) }
            index = index + 2
          end
        end
        map_threads()
      end)
    end)
  end)
  return handle
end

local function matches_at(lines, first, expected)
  for i = 1, #expected do
    if lines[first + i - 1] ~= expected[i] then return false end
  end
  return true
end

local function index_lines(lines)
  local positions = {}
  for row, text in ipairs(lines) do
    local rows = positions[text]
    if not rows then rows = {}; positions[text] = rows end
    rows[#rows + 1] = row
  end
  return positions
end

-- Probe the rarest line in the entire anchor, not necessarily the first
-- selected line (often blank). Only full, unique, byte-exact matches count.
local function unique_start(lines, positions, anchor, original)
  local before, selected, after = anchor.before, anchor.selected, anchor.after
  local candidates, offset
  local function narrow(part, start)
    for i, text in ipairs(part) do
      local rows = positions[text]
      if not rows then return false end
      if not candidates or #rows < #candidates then candidates, offset = rows, start + i - 1 end
    end
    return true
  end
  if not narrow(before, -#before) or not narrow(selected, 0) or not narrow(after, #selected) then return nil end

  local found
  for _, row in ipairs(candidates) do
    local first = row - offset
    if matches_at(lines, first, selected) and matches_at(lines, first - #before, before)
      and matches_at(lines, first + #selected, after) then
      if found then return nil end
      found = first
    end
  end
  -- Preserve reanchor's original-coordinate guard: an edit to context
  -- around an intact selection must not move the thread to another copy.
  if found and found ~= original and matches_at(lines, original, selected) then return nil end
  return found
end

-- A lazy buffer snapshot for one synchronous render only. Never carry lines,
-- path checks or verification results across edits or async boundaries.
function M.projection(bufnr, context)
  local view = { bufnr = bufnr, context = context }
  local verified = {}
  local positions, safe_path
  local function lines()
    if not view.lines then view.lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false) end
    return view.lines
  end

  function view.matches(source)
    if not source then return false end
    -- prepare shares one source table across threads in the same blob.
    if verified[source] == nil then
      local current = lines()
      verified[source] = #current == #source and matches_at(current, 1, source)
    end
    return verified[source]
  end

  function view.project(mapping)
    if not mapping or not mapping.mapped or context.root ~= mapping.root or context.path ~= mapping.path then return nil end
    if context.side ~= "working" then
      if context.side ~= mapping.target.side or context.selected_revision ~= mapping.selected_oid
        or not view.matches(mapping.source_lines) then return nil end
      return vim.deepcopy(mapping.target), "fresh"
    end
    if mapping.target.side ~= "new" or mapping.historical then return nil end
    if safe_path == nil then
      local file = mapping.root .. "/" .. mapping.path
      local real_file, real_root = vim.uv.fs_realpath(file), vim.uv.fs_realpath(mapping.root)
      safe_path = not real_file or not real_root or vim.fs.relpath(real_root, real_file) == mapping.path
    end
    if not safe_path then return nil end
    if not positions then positions = index_lines(lines()) end
    local first = unique_start(view.lines, positions, mapping.anchor, mapping.target.start_line)
    if not first then return nil end
    local target = vim.deepcopy(mapping.target)
    target.side, target.start_line, target.end_line = "working", first, first + #mapping.anchor.selected - 1
    return target, first == mapping.target.start_line and "fresh" or "reanchored"
  end
  return view
end

function M.project(mapping, bufnr, context)
  if not mapping or not mapping.mapped or not vim.api.nvim_buf_is_valid(bufnr) then return nil end
  return M.projection(bufnr, context).project(mapping)
end
return M
