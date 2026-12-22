local fixtures = dofile(vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/tests/github_fixture.lua")
local root = assert(vim.env.AGENT_REVIEW_TEST_TMP)
vim.fn.mkdir(root, "p")
local function git(...)
  local response = vim.system({ "git", "-C", root, ... }, { text = true }):wait()
  assert(response.code == 0, response.stderr)
  return vim.trim(response.stdout or "")
end
git("init", "-q"); git("config", "user.name", "Test"); git("config", "user.email", "test@example.com")
vim.fn.writefile({ "header", "old value", "target line", "footer" }, root .. "/sample.lua")
git("add", "."); git("commit", "-qm", "common")
local common = git("rev-parse", "HEAD")
git("checkout", "-qb", "pr")
vim.fn.writefile({ "header", "local value = 200", "target line", "footer" }, root .. "/sample.lua")
git("commit", "-qam", "PR head")
local head = git("rev-parse", "HEAD")
git("checkout", "-qb", "base", common)
vim.fn.writefile({ "base only" }, root .. "/base.txt")
git("add", "."); git("commit", "-qm", "base advanced")
local base = git("rev-parse", "HEAD")
vim.fn.writefile({ "header", "local value = 200", "target line", "footer" }, root .. "/sample.lua")
local before_status, before_head = git("status", "--porcelain"), git("rev-parse", "HEAD")

local data = fixtures.load()
local comment = data.ReviewMessages.THREAD_1[1].data.node.comments.nodes[1]
comment.body = comment.body .. " :heart_eyes:"
local raw = data.ReviewPR[1].data.repository.pullRequest
raw.baseRefOid, raw.headRefOid = base, head
for _, page in ipairs(data.ReviewMessages.THREAD_1) do
  for _, message in ipairs(page.data.node.comments.nodes) do
    if message.commit then message.commit.oid = head end
    if message.originalCommit then message.originalCommit.oid = head end
  end
end
for _, page in ipairs(data.ReviewThreads) do page.data.repository.pullRequest.reviewThreads.totalCount = 3 end
local old = { id = "THREAD_OLD", subjectType = "LINE", path = "sample.lua", diffSide = "LEFT", line = 2, originalLine = 2,
  isResolved = false, isOutdated = false, viewerCanResolve = false }
table.insert(data.ReviewThreads[2].data.repository.pullRequest.reviewThreads.nodes, old)
local old_messages = vim.deepcopy(data.ReviewMessages.THREAD_2)
old_messages[1].data.node.comments.nodes[1].id = "OLD_MESSAGE"
old_messages[1].data.node.comments.nodes[1].body = "Consider the deleted original error"
data.ReviewMessages.THREAD_OLD = old_messages
local runner = fixtures.runner(data)
local review = require("agent_review")
require("agent_bridge.transport").send = function() error("reading/navigating PRs must not stage or send feedback") end
vim.cmd("edit " .. vim.fn.fnameescape(root .. "/sample.lua"))
local source_buf = vim.api.nvim_get_current_buf()
local maps_before, statusline_before = vim.api.nvim_get_keymap("n"), vim.o.statusline
local note = assert(review.annotation.add({ body = "durable private note" }))
local session = review.session.current()
local loaded
review.github.open("https://github.com/example/project/pull/7", { runner = runner, picker = false }, function(ok, err)
  assert(ok, err); loaded = true
end)
assert(vim.wait(4000, function() return loaded end, 10))
assert(review.github.current().comparison.base_oid == common)
local function remote_boxes(bufnr)
  local found = {}
  local namespace = vim.api.nvim_get_namespaces().agent_review_render
  for _, mark in ipairs(vim.api.nvim_buf_get_extmarks(bufnr, namespace, 0, -1, { details = true })) do
    local lines = mark[4].virt_lines
    if lines then
      local text = {}
      for _, line in ipairs(lines) do for _, chunk in ipairs(line) do text[#text + 1] = chunk[1] end end
      text = table.concat(text, "\n")
      if text:find("GITHUB", 1, true) then found[#found + 1] = { row = mark[2], text = text } end
    end
  end
  return found
end
require("agent_review.render").refresh_visible()
assert(#remote_boxes(source_buf) == 1)
assert(remote_boxes(source_buf)[1].text:find("reviewer", 1, true))
assert(remote_boxes(source_buf)[1].text:find("😍", 1, true))
assert(review.github.current().threads[1].messages[1].body == comment.body)
assert(remote_boxes(source_buf)[1].text:find("1 reply · Space r t", 1, true))
local function read_here(line, id, expected, command)
  local win, buf = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
  vim.api.nvim_win_set_cursor(win, { line, 0 })
  if command then vim.cmd("AgentReview github thread")
  else
    assert(vim.fn.maparg("<leader>rt", "n", false, true).buffer == 1)
    vim.api.nvim_feedkeys(" rt", "mx", false)
  end
  assert(vim.b.agent_review_github and vim.b.agent_review_github.thread_id == id)
  assert(not vim.bo.modifiable and table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n"):find(expected, 1, true))
  vim.api.nvim_feedkeys("q", "mx", false)
  assert(vim.api.nvim_get_current_win() == win and vim.api.nvim_get_current_buf() == buf)
  assert(vim.api.nvim_win_get_cursor(win)[1] == line)
end
-- Any code line in the highlighted range opens the same full conversation.
read_here(2, "THREAD_1", "Agreed.")
read_here(3, "THREAD_1", "Agreed.", true)
assert(review.github.step(1) and vim.b.agent_review_github.thread_id == "THREAD_2")
assert(review.github.step(-1) and vim.b.agent_review_github.thread_id == "THREAD_1")
vim.cmd("close")
assert(vim.api.nvim_get_current_buf() == source_buf and vim.api.nvim_win_get_cursor(0)[1] == 3)
assert(#review.annotation.list({ all = true }) == 1 and #require("agent_review.rpc").list({ all = true }).comments == 1)
assert(not review.payload({ all = true }):find("original error", 1, true))
vim.api.nvim_buf_set_lines(source_buf, 0, 0, false, { "intro" })
require("agent_review.render").refresh_buffer(source_buf)
assert(remote_boxes(source_buf)[1].row == 3 and remote_boxes(source_buf)[1].text:find("REANCHORED", 1, true))
assert(review.github.current().threads[1].location.line == 3 and review.github.current().threads[1].location.start_line == 2)
read_here(4, "THREAD_1", "Agreed.")
vim.api.nvim_buf_set_lines(source_buf, 2, 3, false, { "changed value" })
require("agent_review.render").refresh_buffer(source_buf)
assert(#remote_boxes(source_buf) == 0, "changed working content must not retain a guessed remote overlay")
assert(vim.fn.maparg("<leader>rt", "n") == "")
assert(not review.github.thread() and vim.api.nvim_get_current_buf() == source_buf)
local unsaved = vim.api.nvim_buf_get_lines(source_buf, 0, -1, false)
assert(vim.bo[source_buf].modified)

local navigated
review.github.navigate("THREAD_1", {}, function(ok, err) assert(ok, err); navigated = true end)
assert(vim.wait(5000, function() return navigated end, 10))
local diff = require("agent_diff")
local view = assert(diff.get_session())
assert(view.original_revision == common and view.modified_revision == head)
assert(view.layout == "inline" and not view.explorer_win)
assert(vim.api.nvim_win_get_cursor(0)[1] == 2 and #vim.api.nvim_list_tabpages() == 1)
assert(#remote_boxes(view.modified_buf) == 2, "new-side and projected old-side threads share the existing renderer")
assert(not vim.bo[view.modified_buf].modifiable)
-- Old and new comments share this displayed row. Offer only those threads.
local snacks, choices = package.loaded.snacks, nil
package.loaded.snacks = { picker = function(opts) choices = opts end }
vim.api.nvim_feedkeys(" rt", "mx", false)
package.loaded.snacks = snacks
assert(choices and #choices.items == 2)
assert(choices.items[1].thread.id == "THREAD_1" and choices.items[2].thread.id == "THREAD_OLD")
assert(choices.items[1].text:find("new", 1, true) and choices.items[2].text:find("old", 1, true))
choices.confirm({ close = function() end }, choices.items[2])
assert(vim.b.agent_review_github.thread_id == "THREAD_OLD")
vim.cmd("close")
read_here(3, "THREAD_1", "Agreed.")
diff.toggle()
assert(vim.wait(2000, function() return view.original_win and vim.api.nvim_win_is_valid(view.original_win) end, 10))
require("agent_review.render").refresh_visible()
assert(#remote_boxes(view.original_buf) == 1 and #remote_boxes(view.modified_buf) == 1)
diff.close()
assert(vim.api.nvim_get_current_buf() == source_buf and vim.bo[source_buf].modifiable and vim.bo[source_buf].modified)
assert(vim.deep_equal(vim.api.nvim_buf_get_lines(source_buf, 0, -1, false), unsaved))
assert(git("rev-parse", "HEAD") == before_head and git("status", "--porcelain") == before_status)
assert(vim.deep_equal(vim.api.nvim_get_keymap("n"), maps_before) and vim.o.statusline == statusline_before)

navigated = false
review.github.navigate("THREAD_OLD", {}, function(ok, err) assert(ok, err); navigated = true end)
assert(vim.wait(5000, function() return navigated end, 10))
view = assert(diff.get_session())
assert(vim.api.nvim_get_current_win() == view.original_win and vim.api.nvim_win_get_cursor(0)[1] == 2)
assert(#remote_boxes(view.original_buf) == 1)
read_here(2, "THREAD_OLD", "Consider the deleted original error")
diff.close()

-- The same PR in another real worktree owns an independent local session/cache.
local other = root .. "-other"
git("worktree", "add", "-qb", "other", other, head)
vim.cmd("edit " .. vim.fn.fnameescape(other .. "/sample.lua"))
local second_note = assert(review.annotation.add({ body = "other worktree draft" }))
local second = review.session.current()
assert(second.id ~= session.id)
loaded = false
review.github.open("https://github.com/example/project/pull/7", { runner = runner, picker = false }, function(ok, err) assert(ok, err); loaded = true end)
assert(vim.wait(4000, function() return loaded end, 10))
assert(review.github.current().root == other and #review.annotation.list() == 1 and review.annotation.list()[1].id == second_note.id)
vim.api.nvim_set_current_buf(source_buf)
assert(review.github.current().root == root and #review.annotation.list() == 1 and review.annotation.list()[1].id == note.id)
assert(require("agent_review.persistence").save_now())
assert(require("agent_review.persistence").reload())
assert(review.annotation.get(note.id).body == "durable private note" and review.annotation.get(second_note.id).body == "other worktree draft")
local mapping_ready
review.github.mapping("THREAD_1", {}, function(mapping, err) assert(mapping and mapping.mapped, err); mapping_ready = true end)
assert(vim.wait(4000, function() return mapping_ready end, 10))
assert(review.github.current().comparison.base_oid == common)
local current = review.github.current()
require("agent_review.github_review").view(current, current.threads[1], { session_id = session.id })
assert(vim.inspect(vim.api.nvim_win_get_config(0).footer):find("Enter: go to code", 1, true))
vim.api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
assert(vim.wait(5000, function()
  local active = diff.get_session()
  return active and active.modified_buf == vim.api.nvim_get_current_buf() and vim.api.nvim_win_get_cursor(0)[1] == 2
end, 10), "Enter in a discussion should jump to the verified line")
view = assert(diff.get_session())
assert(#remote_boxes(view.modified_buf) == 2)
vim.cmd("AgentReview clear --all")
assert(#review.annotation.list({ all = true }) == 0)
assert(#review.github.current().threads == 5 and #remote_boxes(view.modified_buf) == 2, "clearing private notes must not erase published overlays")
diff.close()

-- Live working edits invalidate inline projection until the diff engine has
-- recomputed its alignment. Never reuse a stale row mapping while typing.
view = assert(diff.open({ bufnr = source_buf, revision = common, layout = "inline" }))
assert(vim.wait(3000, function() return view.diff_result.hit_timeout == false end, 10))
require("agent_review.render").refresh_visible()
assert(#remote_boxes(source_buf) == 1)
read_here(remote_boxes(source_buf)[1].row + 1, "THREAD_OLD", "Consider the deleted original error")
vim.api.nvim_buf_set_lines(source_buf, 0, 0, false, { "another unsaved prefix" })
require("agent_review.render").refresh_buffer(source_buf)
assert(#remote_boxes(source_buf) == 0, "stale inline alignment must not place a remote old-side thread")
assert(not review.github.thread() and vim.api.nvim_get_current_buf() == source_buf)
vim.api.nvim_exec_autocmds("TextChanged", { buffer = source_buf })
assert(vim.wait(3000, function()
  return vim.deep_equal(view.modified_lines, vim.api.nvim_buf_get_lines(source_buf, 0, -1, false))
end, 10))
require("agent_review.render").refresh_buffer(source_buf)
assert(#remote_boxes(source_buf) == 1)
diff.close()

-- A delayed immutable blob read may not replace a buffer/session the human
-- selected after requesting navigation (even within the same window).
local other_buf = vim.api.nvim_create_buf(true, false)
vim.api.nvim_buf_set_name(other_buf, root .. "/another-editable.lua")
vim.bo[other_buf].bufhidden = "hide"
vim.api.nvim_buf_set_lines(other_buf, 0, -1, false, { "new unsaved work" })
local complete, navigation_ok
review.github.navigate("THREAD_1", {}, function(ok) navigation_ok = ok; complete = true end)
vim.api.nvim_set_current_buf(other_buf)
assert(vim.wait(4000, function() return complete end, 10))
assert(not navigation_ok and vim.api.nvim_get_current_buf() == other_buf and vim.bo[other_buf].modified)
assert(vim.api.nvim_buf_get_lines(other_buf, 0, -1, false)[1] == "new unsaved work" and diff.get_session() == nil)
vim.api.nvim_set_current_buf(source_buf)
complete = false
review.github.navigate("THREAD_1", {}, function(ok) navigation_ok = ok; complete = true end)
local new_session = assert(review.session.create("New human selection"))
local new_draft = assert(review.annotation.add({ body = "new session draft during pending read" }))
assert(vim.wait(4000, function() return complete end, 10))
assert(not navigation_ok and vim.api.nvim_get_current_buf() == source_buf and diff.get_session() == nil)
assert(review.session.current().id == new_session.id and review.annotation.get(new_draft.id).body == "new session draft during pending read")
review.session.activate(session.id)
assert(review.github.current().pr.head_oid == head)
