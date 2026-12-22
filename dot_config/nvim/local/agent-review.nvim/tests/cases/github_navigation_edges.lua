local root = assert(vim.env.AGENT_REVIEW_TEST_TMP)
vim.fn.mkdir(root, "p")
local function git(...)
  local result = vim.system({ "git", "-C", root, ... }, { text = true }):wait()
  assert(result.code == 0, result.stderr)
  return vim.trim(result.stdout)
end
git("init", "-q"); git("config", "user.name", "Test"); git("config", "user.email", "test@example.com")
vim.fn.writefile({ "first", "old value" }, root .. "/sample.lua")
vim.fn.writefile({ "deleted" }, root .. "/deleted.lua")
git("add", "."); git("commit", "-qm", "base")
local base = git("rev-parse", "HEAD")
vim.fn.writefile({ "first", "new value" }, root .. "/sample.lua")
vim.fn.writefile({ "added" }, root .. "/added.lua")
git("rm", "deleted.lua"); git("add", "."); git("commit", "-qm", "head")
local head = git("rev-parse", "HEAD")
local function blob(revision)
  local oid = git("rev-parse", revision .. ":sample.lua")
  return root .. "/.git/objects/" .. oid:sub(1, 2) .. "/" .. oid:sub(3)
end

local review, diff = require("agent_review"), require("agent_diff")
local store = require("agent_review.context").ordinary()
vim.cmd("edit " .. vim.fn.fnameescape(root .. "/sample.lua"))
local source, host = vim.api.nvim_get_current_buf(), vim.api.nvim_get_current_win()
local session = assert(review.session.create("PR"))
local snapshot = { root = root, completed_at = "2026-01-01T00:00:00Z", threads = {}, pr = {
  hostname = "github.com", repository = "example/project", repository_id = "RID", id = "PR", title = "Test",
  number = 7, url = "https://github.com/example/project/pull/7", base_oid = base, head_oid = head,
} }
local function thread(id, side, path, line, outdated)
  table.insert(snapshot.threads, { id = id, kind = "inline", resolved = false, outdated = outdated or false,
    location = { path = path, side = side, line = line, original_line = line },
    messages = { { id = "MSG_" .. id, body = "Published", author = { login = "test", kind = "User" }, original_commit = base } } })
end
thread("NEW", "new", "sample.lua", 2)
thread("OLD", "old", "sample.lua", 2)
thread("ADDED", "new", "added.lua", 1)
thread("DELETED", "old", "deleted.lua", 1)
thread("HISTORY", "new", "sample.lua", 2, true)
store.state.set_github_snapshot(session.id, snapshot)
local function navigate(id, expected, during, layout)
  local completed, success, message
  review.github.navigate(id, { session_id = session.id, layout = layout }, function(ok, err)
    completed, success, message = true, ok, err
  end)
  if during then during() end
  assert(vim.wait(4000, function() return completed end, 10), "navigation stalled: " .. id)
  assert(success == expected, message or ("unexpected navigation: " .. id))
  if expected then return assert(diff.get_session()) end
  assert(not diff.get_session() and vim.api.nvim_get_current_buf() == source)
  return assert(message)
end

-- Replacing a split destroys the old-side window, but not its host.
local activate = store.sessions.activate
store.sessions.activate = function() error("navigation must never activate a session") end
local view = navigate("OLD", true)
assert(vim.api.nvim_get_current_win() == view.original_win)
view = navigate("NEW", true)
assert(view.modified_win == host and vim.api.nvim_get_current_win() == host and vim.api.nvim_win_get_cursor(0)[1] == 2)
view = navigate("OLD", true, nil, "inline")
assert(view.layout == "inline" and vim.api.nvim_get_current_win() == host and vim.api.nvim_win_get_cursor(0)[1] == 2)
view = navigate("DELETED", true)
assert(view.original_lines[1] == "deleted" and vim.api.nvim_get_current_win() == view.original_win)
view = navigate("ADDED", true)
assert(#view.original_lines == 0 and view.modified_lines[1] == "added")
-- A comment-only refresh replaces the cache table, not the PR revisions.
-- Existing immutable diff shortcuts should still work for this comparison.
store.state.set_github_snapshot(session.id, snapshot)
local added = view.modified_buf
diff.next_file()
assert(vim.wait(3000, function() return view.modified_buf ~= added end, 10), "refresh disabled diff file navigation")
assert(view.original_lines[1] == "deleted")
view = navigate("HISTORY", true)
assert(view.original_revision == base and view.modified_revision == base and view.modified_lines[2] == "old value")
diff.close()

-- Mapping succeeded before the blob disappeared. Neither missing side of an
-- M may be inferred empty, even when navigating a thread on the readable side.
for _, case in ipairs({ { base, "NEW" }, { head, "OLD" } }) do
  local path = blob(case[1])
  assert(vim.uv.fs_rename(path, path .. ".hidden"))
  assert(navigate(case[2], false):find("blob"))
  view = navigate("ADDED", true)
  local previous = view.modified_buf
  local warning, notify = nil, vim.notify
  vim.notify = function(message, ...)
    if message:find("blob") then warning = message else notify(message, ...) end
  end
  for i, file in ipairs(view.files) do
    if file.path == "sample.lua" then require("agent_diff.changeset").select(i) end
  end
  assert(vim.wait(3000, function() return warning ~= nil end, 10))
  vim.notify = notify
  assert(view.files[view.index].path == "added.lua" and view.modified_buf == previous and vim.api.nvim_get_current_buf() == previous)
  assert(vim.uv.fs_rename(path .. ".hidden", path))
  diff.prev_file()
  assert(vim.wait(3000, function() return view.modified_buf ~= previous end, 10))
  assert(view.original_lines[2] == "old value" and view.modified_lines[2] == "new value")
  diff.close()
end

-- A second split opened during replacement must keep focus.
navigate("OLD", true)
navigate("NEW", false, function() vim.cmd("vsplit") end)
assert(vim.api.nvim_get_current_win() ~= host)
vim.cmd("close")
assert(vim.api.nvim_get_current_win() == host)

-- Invalidate both a pending revision read and a still-cold mapping request.
navigate("NEW", false, function() store.state.set_github_snapshot(session.id, snapshot) end)
navigate("NEW", false, function() vim.api.nvim_buf_set_lines(source, 0, 1, false, { "unsaved edit" }) end)
assert(vim.bo[source].modified and vim.api.nvim_buf_get_lines(source, 0, 1, false)[1] == "unsaved edit")
store.state.set_github_snapshot(session.id, snapshot)
navigate("NEW", false, function() assert(review.github.clear_cache()) end)
store.state.set_github_snapshot(session.id, snapshot)

-- Even switching away and back during mapping invalidates that request.
local other
navigate("NEW", false, function()
  other = assert(review.session.create("Current draft"))
  assert(activate(session.id))
end)
assert(activate(other.id))
local draft = assert(review.annotation.add({ body = "Keep me" }))
assert(navigate("NEW", false):find("session switch " .. session.id, 1, true))
assert(review.session.current().id == other.id)
assert(review.session.archive(session.id))
assert(navigate("NEW", false):find("session switch " .. session.id, 1, true))
assert(store.sessions.get(session.id).status == "archived" and review.session.current().id == other.id)
assert(review.annotation.list()[1].id == draft.id)
store.sessions.activate = activate
