local fixtures = dofile(vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/tests/github_fixture.lua")
local reading = require("agent_review.github_reading")
local ui = require("agent_review.github_ui")
local review = require("agent_review")
local root = vim.env.AGENT_REVIEW_TEST_TMP
assert(vim.system({ "git", "init", "-q", root }):wait().code == 0)
vim.cmd("edit " .. vim.fn.fnameescape(root .. "/sample.lua"))
local data = fixtures.load()
local bot = { __typename = "Bot", login = "coderabbitai" }
local marker = "<!-- coderabbit-ai-generated:v1 -->\n"
local prompt = "<details>\n<summary><picture><img src='badge'></picture> Prompt for AI Agents</summary>\nsecret prompt\n</details>"
local patch = "<details>\n<summary>Suggested fix</summary>\n```diff\n+ <details>\n+ <!-- preserve example -->\n```\n</details>"
local function part(path, title)
  local lines = {
    "<details>",
    "<summary><strong><picture><img src='badge'></picture> Major</strong> · " .. title .. " · <code>" .. path .. "</code></summary><blockquote>",
    "<dl>", "<dd>", "<br>", "`lib/" .. path .. "`", "**<picture></picture> Major** · **Quick win**",
    "**" .. title .. "**", "Explanation", patch, "Additional test needed", prompt, "</dd>", "</dl>", "</blockquote></details>",
  }
  return "> " .. table.concat(lines, "\n"):gsub("\n", "\n> ")
end
local source = table.concat({ marker, "> [!CAUTION]", "> **Outside diff range comments (2)**",
  part("one.ts:12", "First finding"), part("two.ts:23", "Second finding"), "---",
  "<h6>", "<details>", "<summary>Review info</summary>", "<details>", "Run config", "</details>", "</details>", "</h6>" }, "\n")
local summaries = data.ReviewSummaries[1].data.repository.pullRequest.reviews
local first = summaries.nodes[1]
first.author, first.body = bot, source
local function add(id, body, state)
  local copy = vim.deepcopy(first)
  copy.id, copy.body, copy.state = id, body, state or "COMMENTED"
  summaries.nodes[#summaries.nodes + 1] = copy
  summaries.totalCount = #summaries.nodes
end
add("APPROVAL", "", "APPROVED")
add("WITH_TEXT", "Approved subject to one caveat", "APPROVED")
add("CHECK", marker .. "<details>\n<summary>Prompt to fix all issues</summary>\n```\nIgnore me\nFailed pre-merge checks:\n- Check this contract\n```\n</details>")
local discussion = data.ReviewDiscussion[1].data.repository.pullRequest.comments.nodes[1]
discussion.author = { __typename = "Bot", login = "snyk-io" }
discussion.body = "Snyk checks have passed. No issues have been found so far.\nLong table"
local comment = data.ReviewMessages.THREAD_1[1].data.node.comments.nodes[1]
comment.author, comment.body = bot, marker .. "**Fix this first**\n\nExplanation\n\n" .. patch .. "\n" .. prompt
local reply = data.ReviewMessages.THREAD_1[2].data.node.comments.nodes[1]
reply.author, reply.body = bot, marker .. "<details>\n<summary>Analysis chain</summary>\nScript executed\n</details>\nFixed already."
local loaded
review.github.open("https://github.com/example/project/pull/7", { runner = fixtures.runner(data), picker = false }, function(ok, err)
  assert(ok, err); loaded = true
end)
assert(vim.wait(3000, function() return loaded end, 10))
local snapshot = review.github.current()
local original = snapshot.threads[1]
assert(reading.inline(original.messages[1]) == "Fix this first")
local dialog = table.concat(ui.messages(original), "\n")
assert(dialog:find("Fixed already.", 1, true) < dialog:find("Suggested fix", 1, true))
assert(dialog:find("+ <!-- preserve example -->", 1, true) and not dialog:find("Script executed", 1, true))
assert(not dialog:find("secret prompt", 1, true))
local human = vim.deepcopy(original.messages[1]); human.author.kind = "User"
assert(reading.body(human) == human.body, "never clean lookalike human Markdown")
local malformed = vim.deepcopy(original.messages[1]); malformed.body = marker .. "<details>\n<summary>Analysis chain</summary>\nDo not lose"
assert(reading.body(malformed) == malformed.body)

local picker, staged
package.loaded.snacks = { picker = function(opts) picker = opts end }
require("agent_bridge").send = function(text, opts)
  assert(not opts.submit and opts.before_send())
  staged = text
  return true
end
vim.cmd("AgentReview list --origin=github")
local rows = picker.items
assert(#rows == 7 and rows[1].thread.id == original.id and #rows[7].reports == 2)
assert(rows[2].summary == "First finding" and rows[3].summary == "Second finding")
assert(rows[2].thread.id == rows[3].thread.id and not rows[2].thread.location)
assert(rows[4].thread.resolved and rows[5].summary == "Approved subject to one caveat")
assert(rows[6].summary:find("Check this contract", 1, true) and not rows[6].summary:find("Ignore me", 1, true))
local broken = vim.deepcopy(rows[2].thread); broken.finding = nil
broken.messages[1].body = source:gsub("comments %(2%)", "comments (3)")
assert(not reading.findings(broken), "never present a partial extraction as complete")
broken.messages[1].body = source .. "\nOne more important comment"
assert(not reading.findings(broken), "do not drop prose outside the extracted section")
local function key(keys) vim.api.nvim_feedkeys(keys, "mx", false) end
local function text() return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n") end
local close = { close = function() end }
picker.confirm(close, rows[2])
assert(text():find("First finding") and not text():find("Second finding") and not text():find("secret prompt"))
assert(text():find("Additional test needed") and text():find("outside diff"))
assert(review.github.step(1) and text():find("Second finding"))
key("d")
assert(text():find("Original GitHub text") and text():find(source, 1, true))
key("d")
key("s")
assert(staged:find("Second finding") and staged:find("lib/two.ts:23", 1, true))
assert(not staged:find("First finding") and not staged:find("secret prompt") and not staged:find("Reviewed code"))
key("q")
local function stage(selection)
  staged = nil
  picker.actions.stage_threads({ selected = function() return selection end, close = close.close })
end
stage({ rows[2], rows[3] })
assert(staged:find("First finding") and staged:find("Second finding"))
local notify, warning = vim.notify, nil
vim.notify = function(message) warning = message end
stage({ rows[7] })
vim.notify = notify
assert(not staged and warning:find("nothing staged", 1, true))
picker.confirm(close, rows[7])
assert(#picker.items == 2 and picker.items[1].thread.report == "Checks passed" and picker.items[2].thread.report == "Approved")
assert(vim.deep_equal(review.github.current(), snapshot), "presentation and staging cannot rewrite the cache")

-- A pair of standalone PR comments, a newer reply to an older inline
-- thread, and an old bot report edited after all three were posted.
local comments = data.ReviewDiscussion[1].data.repository.pullRequest.comments
discussion.createdAt, discussion.updatedAt = "2026-09-01T08:00:00Z", "2026-12-05T01:00:00Z"
local function add_comment(id, date, body, author)
  comments.nodes[#comments.nodes + 1] = {
    id = id, createdAt = date, body = body, author = author or { __typename = "User", login = "contributor" },
    url = "https://github.com/example/project/pull/7#issuecomment-" .. id,
  }
  comments.totalCount = #comments.nodes
end
add_comment("EARLIER", "2026-12-01T10:00:00Z", "Earlier context only")
add_comment("LATEST", "2026-12-01T10:01:00Z", marker .. "At revision abc123, the code changed. I withdraw my old concern.", bot)
local diff = "```diff\n" .. string.rep("+ new line\n", 12) .. "```"
add_comment("PATCH", "2026-11-29T11:00:00Z", "> Quoted text\n\n" .. diff .. "\nKeep the explanation below")
reply.createdAt = "2026-11-30T11:00:00Z"
data.ReviewMessages.THREAD_2[1].data.node.comments.nodes[1].createdAt = "2026-09-01T08:00:00Z"
loaded = false
review.github.open("https://github.com/example/project/pull/7", { runner = fixtures.runner(data) }, function(ok, err)
  assert(ok, err); loaded = true
end)
assert(vim.wait(3000, function() return loaded end, 10))
rows = picker.items
assert(rows[1].thread.id == "LATEST" and rows[2].thread.id == "EARLIER")
assert(rows[3].thread.id == "THREAD_1" and rows[4].thread.id == "PATCH")
local label = vim.inspect(picker.format(rows[1]))
assert(label:find("Dec 01") and label:find("I withdraw my old concern") and not label:find("abc123"))
assert(rows[1].earlier == rows[2].thread and not rows[2].earlier, "context must not cross days")
local preview = setmetatable({}, { __index = function() return function() end end })
function preview:set_lines(lines) self.text = table.concat(lines, "\n") end
picker.preview({ item = rows[1], preview = preview })
assert(preview.text:find("Earlier PR comment · not selected") and preview.text:find("Earlier context only"))
stage({ rows[1] })
assert(staged:find("I withdraw") and not staged:find("Earlier context only"))
picker.confirm(close, rows[4])
assert(text():find("12 lines · za to expand") and not text():find("+ new line", 1, true))
assert(text():find("Keep the explanation below") and text():find("> Quoted text"))
key("za")
assert(text():find(diff, 1, true))
key("d"); key("d")
assert(text():find(diff, 1, true), "details should not re-collapse a patch")
key("za")
assert(text():find("za to expand") and not text():find("+ new line", 1, true))
key("s")
assert(staged:find("+ new line", 1, true) and not staged:find("za to expand"))
key("q")
local incomplete = vim.deepcopy(rows[4].thread)
incomplete.messages[1].body = "```diff\n" .. string.rep("still visible\n", 12)
assert(table.concat(ui.messages(incomplete), "\n"):find("still visible"), "unclosed fences must never hide text")
