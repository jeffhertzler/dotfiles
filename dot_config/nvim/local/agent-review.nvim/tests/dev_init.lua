local plugin_root = assert(vim.env.AGENT_REVIEW_PLUGIN_ROOT, "AGENT_REVIEW_PLUGIN_ROOT is required")
-- Mirror explicit yanks without reading the clipboard or restoring live session metadata.
local copy = require("vim.ui.clipboard.osc52").copy("+")
vim.api.nvim_create_autocmd("TextYankPost", {
  callback = function()
    local ev = vim.v.event
    if ev.operator == "y" and (ev.regname == "" or ev.regname == "+") then copy(ev.regcontents) end
  end,
})

-- Install before either profile initializes Bridge (including composed prompts).
local function preview(message, opts, done)
  if opts.context_kind == "github_triage" then
    local buf = vim.api.nvim_create_buf(false, true)
    local lines = vim.split(message, "\n", { plain = true })
    vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
    vim.bo[buf].modifiable, vim.bo[buf].bufhidden = false, "wipe"
    require("agent_review.github_ui").popup(buf, "Pi triage · nothing sent", "Esc: close", lines)
  elseif opts.context_kind == "github_review" then
    local buf = vim.api.nvim_create_buf(false, true)
    local full = vim.split(message, "\n", { plain = true })
    local refs = vim.fn.index(full, "## References") + 1
    -- Keep agent instructions and technical references out of the human copy.
    local ui = require("agent_review.github_ui")
    local display = ui.display_body(table.concat(full, "\n", vim.fn.index(full, "") + 2, refs - 2), true)
    local review = vim.split(display, "\n", { plain = true })
    vim.bo[buf].filetype, vim.bo[buf].bufhidden = "markdown", "wipe"
    local title, footer = "Staging preview · nothing sent", "y: copy   d: details   Esc: close"
    local win, resize = ui.popup(buf, title, footer, review)
    local ns = vim.api.nvim_create_namespace("agent_review_preview")
    local function show(details)
      local lines = details and full or review
      if details then
        resize("Review details · nothing sent", "d: preview   Esc: close", lines)
      else
        resize(title, footer, lines)
      end
      vim.bo[buf].modifiable = true
      vim.api.nvim_buf_clear_namespace(buf, ns, 0, -1)
      vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
      vim.bo[buf].modifiable = false
      if details then ui.highlight_details(buf, ns, lines, refs) end
      for i = 1, details and refs - 1 or #lines do
        local line = lines[i]
        local group = line:match("^#") and "Title" or line:match("^%*%*") and "Identifier"
          or (line:match("^Unmapped:") or line:match("^Outdated:")) and "WarningMsg"
          or line:match("^    %d+ |") and "String" or i == 2 and "Comment"
        if group then vim.api.nvim_buf_set_extmark(buf, ns, i - 1, 0, { end_col = #line, hl_group = group }) end
      end
    end
    show()
    ui.details_key(buf, win, show, refs)
  else
    vim.notify("Agent transport is disabled in the isolated developer profile", vim.log.levels.WARN)
  end
  if done then done(false) end
  return false
end
package.loaded["agent_bridge.transport"] = { send = preview }
if vim.env.AGENT_REVIEW_FULL_PROFILE == "1" then
  dofile(plugin_root .. "/tests/full_config.lua")
  return
end

local local_root = vim.fs.dirname(plugin_root)
local data = vim.fn.stdpath("data") .. "/lazy"

vim.opt.runtimepath:prepend(plugin_root)
for _, sibling in ipairs({ "agent-bridge.nvim", "agent-diff.nvim" }) do
  vim.opt.runtimepath:prepend(local_root .. "/" .. sibling)
end
for _, dependency in ipairs({ "snacks.nvim", "codediff.nvim", "plenary.nvim", "gitsigns.nvim", "neogit" }) do
  local path = data .. "/" .. dependency
  if vim.uv.fs_stat(path) then
    vim.opt.runtimepath:prepend(path)
  end
end

vim.g.mapleader = " "
vim.g.maplocalleader = "\\"

local ok, snacks = pcall(require, "snacks")
if ok and type(snacks.setup) == "function" then snacks.setup({}) end
require("agent_bridge").setup({ targets = { remember_target = false } })
require("agent_diff").setup({})
require("agent_review").setup({})
