local root = assert(vim.env.AGENT_REVIEW_TEST_TMP)
vim.fn.mkdir(root, "p")
local function git(...)
  local result = vim.system({ "git", "-C", root, ... }, { text = true }):wait()
  assert(result.code == 0, result.stderr)
  return vim.trim(result.stdout or "")
end
git("init", "-q")
git("config", "user.email", "test@example.com")
git("config", "user.name", "Test")
vim.fn.writefile({ "first", "old error", "context", "last" }, root .. "/sample.lua")
vim.fn.writefile({ "before", "deleted target", "after" }, root .. "/deleted.lua")
git("add", "."); git("commit", "-qm", "common")
local common = git("rev-parse", "HEAD")
git("checkout", "-qb", "pr")
vim.fn.writefile({ "first", "new error", "context", "last" }, root .. "/sample.lua")
git("rm", "deleted.lua")
git("commit", "-qam", "PR head")
local head = git("rev-parse", "HEAD")
git("checkout", "-qb", "base", common)
vim.fn.writefile({ "base advanced independently" }, root .. "/base-only.txt")
git("add", "."); git("commit", "-qm", "base tip")
local base = git("rev-parse", "HEAD")
local snapshot = { root = root, pr = { base_oid = base, head_oid = head }, threads = {
  { id = "NEW", kind = "inline", messages = { { original_commit = head } }, location = { path = "sample.lua", side = "new", line = 2 } },
  { id = "OLD", kind = "inline", messages = { { original_commit = head } }, location = { path = "sample.lua", side = "old", line = 2 } },
  { id = "DELETED", kind = "inline", messages = {}, location = { path = "deleted.lua", side = "old", line = 2 } },
  { id = "NO_NEW_FILE", kind = "inline", messages = {}, location = { path = "deleted.lua", side = "new", line = 1 } },
} }
local client = require("agent_review.github").new()
local completed, mapped
client.map(snapshot, function(result) mapped, completed = result, true end)
assert(vim.wait(3000, function() return completed end, 10))
assert(mapped.base_oid == common, "comparison must use PR merge base, not base tip or local HEAD")
assert(mapped.head_oid == head)
assert(mapped.threads.NEW.mapped and mapped.threads.NEW.selected_oid == head)
assert(mapped.threads.NEW.anchor.selected[1] == "new error")
assert(mapped.threads.OLD.mapped and mapped.threads.OLD.selected_oid == common)
assert(mapped.threads.OLD.anchor.selected[1] == "old error")
assert(mapped.threads.DELETED.mapped and mapped.threads.DELETED.anchor.selected[1] == "deleted target")
assert(not mapped.threads.NO_NEW_FILE.mapped, "deletions never attach new-side comments to a made-up empty line")
assert(snapshot.threads[1].location.line == 2 and snapshot.threads[1].mapping == nil, "mapping cannot mutate remote coordinates")

-- Working projection reuses exact anchors but never accepts ambiguous text.
local bufnr = vim.api.nvim_create_buf(false, true)
local working = { root = root, path = "sample.lua", side = "working", selected_revision = "WORKING" }
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "intro", "first", "new error", "context", "last" })
local target, freshness = require("agent_review.github_mapping").project(mapped.threads.NEW, bufnr, working)
assert(target and target.start_line == 3 and freshness == "reanchored", "exact moved context should be display-only reanchored")
assert(snapshot.threads[1].location.line == 2)
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "first", "changed error", "context", "last" })
assert(require("agent_review.github_mapping").project(mapped.threads.NEW, bufnr, working) == nil)
vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, { "first", "new error", "context", "last", "first", "new error", "context", "last" })
assert(require("agent_review.github_mapping").project(mapped.threads.NEW, bufnr, working) == nil, "duplicate complete anchors must never guess")
vim.api.nvim_buf_delete(bufnr, { force = true })

-- New-side renames are exact. Old-side renames require a server-supplied
-- path that exists at the old revision; never trust Git's rename heuristic
-- as proof of GitHub's original filename.
git("checkout", "-q", "pr")
git("mv", "sample.lua", "renamed.lua")
git("commit", "-qm", "rename")
local renamed_head = git("rev-parse", "HEAD")
local renamed = vim.deepcopy(snapshot)
renamed.pr.head_oid = renamed_head
renamed.threads[1].location.path, renamed.threads[2].location.path = "renamed.lua", "sample.lua"
renamed.threads[#renamed.threads + 1] = { id = "UNKNOWN_OLD_RENAME", kind = "inline", messages = {},
  location = { path = "renamed.lua", side = "old", line = 2 } }
completed = false
client.map(renamed, function(result) mapped, completed = result, true end)
assert(vim.wait(3000, function() return completed end, 10))
assert(mapped.threads.OLD.mapped and mapped.threads.OLD.selected_path == "sample.lua")
assert(mapped.threads.NEW.mapped and mapped.threads.NEW.selected_path == "renamed.lua")
assert(mapped.threads.OLD.target.file == "renamed.lua")
assert(not mapped.threads.UNKNOWN_OLD_RENAME.mapped, "a guessed previous filename must never become an old-side remote anchor")

local historical = vim.deepcopy(snapshot)
historical.pr.head_oid = renamed_head
historical.threads[1].outdated = true
historical.threads[1].location.line = nil
historical.threads[1].location.original_line = 2
historical.threads[2].outdated = true
historical.threads[2].location.original_line = 2
completed = false
client.map(historical, function(result) mapped, completed = result, true end)
assert(vim.wait(3000, function() return completed end, 10))
assert(mapped.threads.NEW.mapped and mapped.threads.NEW.historical and mapped.threads.NEW.selected_oid == head)
assert(not mapped.threads.OLD.mapped and mapped.threads.OLD.reason:find("Original old-side", 1, true))
historical.threads[1].messages[1].original_commit = string.rep("d", 40)
completed = false
client.map(historical, function(result) mapped, completed = result, true end)
assert(vim.wait(3000, function() return completed end, 10))
assert(not mapped.threads.NEW.mapped, "missing pre-force-push commits stay readable and unmapped")

local other = root .. "-other"
git("worktree", "add", "-qb", "other", other, head)
local another = vim.deepcopy(snapshot)
another.root = other
completed = false
client.map(another, function(result) mapped, completed = result, true end)
assert(vim.wait(3000, function() return completed end, 10))
assert(mapped.threads.NEW.mapped and mapped.threads.NEW.root == other)
vim.cmd("edit " .. vim.fn.fnameescape(other .. "/sample.lua"))
assert(require("agent_review.github_mapping").project(mapped.threads.NEW, 0, require("agent_review.target").context_for_buffer(vim.api.nvim_get_current_buf())))
