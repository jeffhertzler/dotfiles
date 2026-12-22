local plugin_root = assert(vim.env.AGENT_REVIEW_PLUGIN_ROOT, "AGENT_REVIEW_PLUGIN_ROOT is required")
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
-- This profile is for UI/read-only development, never a live agent handoff.
require("agent_bridge.transport").send = function(_, _, done)
  vim.notify("Agent transport is disabled in the isolated developer profile", vim.log.levels.WARN)
  if done then done(false) end
  return false
end
require("agent_bridge").setup({ targets = { remember_target = false } })
require("agent_diff").setup({})
require("agent_review").setup({})
