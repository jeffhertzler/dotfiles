local root = assert(vim.env.AGENT_REVIEW_TEST_TMP)
vim.fn.mkdir(root, "p")
local function git(...)
  local result = vim.system({ "git", "-C", root, ... }, { text = true }):wait()
  assert(result.code == 0, result.stderr)
  return vim.trim(result.stdout)
end

git("init", "-q")
git("config", "user.name", "Test")
git("config", "user.email", "test@example.com")
local file = root .. "/sample.lua"
local lines = {}
for i = 1, 20 do
  vim.list_extend(lines, { "before " .. i, "", "--", "same", "selection", "--", "", "after", "gap" })
end
vim.fn.writefile(lines, file)
git("add", "sample.lua"); git("commit", "-qm", "base")
local base = git("rev-parse", "HEAD")
lines[4] = "changed"
vim.fn.writefile(lines, file)
git("commit", "-qam", "head")
local head = git("rev-parse", "HEAD")
vim.cmd.edit(vim.fn.fnameescape(file))
local buf = vim.api.nvim_get_current_buf()
local review = require("agent_review")
local render = require("agent_review.render")
local session = assert(review.session.create("projection"))
local snapshot = { root = root, completed_at = "2026-10-01T11:00:00Z", threads = {},
  pr = { id = "pr", repository_id = "repo", repository = "example/project", number = 1, title = "Test",
    hostname = "github.com", url = "https://github.com/example/project/pull/1", base_oid = base, head_oid = head } }
local function add(id, side, first, outdated)
  snapshot.threads[#snapshot.threads + 1] = { id = id, kind = "inline", resolved = false, outdated = outdated or false,
    location = { path = "sample.lua", side = side, start_line = first, line = first + 1,
      original_start_line = first, original_line = first + 1 },
    messages = { { id = "m" .. id, body = id, author = { login = "tester", kind = "User" }, original_commit = base } } }
end
for i = 1, 20 do add("new" .. i, "new", (i - 1) * 9 + 4) end
add("old", "old", 4)
add("historical", "new", 13, true)
require("agent_review.context").ordinary().state.set_github_snapshot(session.id, snapshot)
local ready
review.github.mapping("new1", {}, function(mapping, err) assert(mapping and mapping.mapped, err); ready = true end)
assert(vim.wait(3000, function() return ready end, 10))

local ns = vim.api.nvim_get_namespaces().agent_review_render
local function boxes(buffer)
  local found = {}
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(buffer, ns, 0, -1, { details = true })) do
    if mark[4].virt_lines then found[#found + 1] = mark end
  end
  return found
end

-- Count work rather than asserting machine-dependent wall-clock timings.
local function reads_during(fn)
  local reads, get_lines = {}, vim.api.nvim_buf_get_lines
  vim.api.nvim_buf_get_lines = function(buffer, ...)
    reads[buffer] = (reads[buffer] or 0) + 1
    return get_lines(buffer, ...)
  end
  local ok, err = pcall(fn)
  vim.api.nvim_buf_get_lines = get_lines
  assert(ok, err)
  return reads
end
local reads = reads_during(function() render.refresh_buffer(buf) end)
assert(#boxes(buf) == 20, "only current new-side threads can project onto working files")
assert(reads[buf] == 1, "expected one shared buffer read, got " .. tostring(reads[buf]))

local function changed(event)
  vim.api.nvim_exec_autocmds(event, { group = "AgentReview", buffer = buf })
end
-- Duplicating a full anchor makes even the unchanged original ambiguous.
vim.api.nvim_buf_set_lines(buf, -1, -1, false, vim.list_slice(lines, 1, 8))
changed("TextChangedI")
assert(#boxes(buf) == 19, "ambiguous overlays must disappear synchronously")
assert(not reads_during(function() changed("TextChanged") end)[buf], "same changedtick must not reproject")
-- The selected text remains at its original coordinates but its context was
-- edited. Do not transfer the discussion to the remaining copy elsewhere.
vim.api.nvim_buf_set_lines(buf, 0, 1, false, { "different" })
assert(reads_during(function() changed("TextChangedP") end)[buf] == 1)
assert(#boxes(buf) == 19)
vim.api.nvim_buf_set_lines(buf, 3, 4, false, { "removed" })
changed("TextChanged")
local moved = boxes(buf)
assert(#moved == 20 and moved[20][2] == #lines + 4 and moved[20][4].virt_lines[1][1][1]:find("REANCHORED"))
assert(review.github.current().threads[1].location.line == 5)

vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "temporarily unmatched" })
changed("TextChanged")
assert(#boxes(buf) == 0)
assert(vim.fn.maparg("<leader>rt", "n") == "")
-- A pre-existing shortcut must survive both rendering and overlay removal.
vim.keymap.set("n", "<leader>rt", ":echo 'existing'<CR>", { buffer = buf })
vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
changed("TextChanged")
assert(#boxes(buf) == 20, "keep watching eligible files even while no anchor matches")
assert(vim.inspect(boxes(buf)[1][4].virt_lines):find(":AgentReview github thread", 1, true))
assert(vim.fn.maparg("<leader>rt", "n"):find("existing", 1, true))
vim.api.nvim_win_set_cursor(0, { 4, 0 })
assert(review.github.thread() and vim.b.agent_review_github.thread_id == "new1")
vim.cmd("close")

local navigated
review.github.navigate("new1", {}, function(ok, err) assert(ok, err); navigated = true end)
assert(vim.wait(5000, function() return navigated end, 10))
local diff = require("agent_diff")
local view = assert(diff.get_session())
reads = reads_during(function() render.refresh_buffer(view.modified_buf) end)
assert(#boxes(view.modified_buf) == 21, "draw each new and aligned old thread exactly once")
assert(reads[view.modified_buf] == 1 and reads[view.original_buf] == 1, "share revision reads with inline alignment")
view.diff_result.hit_timeout = true
render.refresh_buffer(view.modified_buf)
assert(#boxes(view.modified_buf) == 20, "never project old rows through a timed-out diff")
view.diff_result.hit_timeout = false
vim.bo[view.modified_buf].modifiable = true
vim.api.nvim_buf_set_lines(view.modified_buf, -2, -1, false, { "unrelated edit" })
render.refresh_buffer(view.modified_buf)
assert(#boxes(view.modified_buf) == 0, "revision projections and inline alignment require exact file contents")
vim.bo[view.modified_buf].modified = false
diff.close()
assert(review.github.clear_cache())
assert(vim.fn.maparg("<leader>rt", "n"):find("existing", 1, true))
