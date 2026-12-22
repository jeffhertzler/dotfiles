-- Run the user's copied init, with unattended installs and updates disabled.
local config = vim.fn.stdpath("config")
local lazy_path = vim.fn.stdpath("data") .. "/lazy/lazy.nvim"
assert(vim.uv.fs_stat(lazy_path .. "/lua/lazy/init.lua"), "Missing copied Lazy")
vim.opt.rtp:prepend(lazy_path)
local lazy = require("lazy")
local setup = lazy.setup
lazy.setup = function(opts)
  lazy.setup = setup
  opts.install.missing = false
  opts.checker.enabled = false
  opts.local_spec = false
  opts.change_detection = { enabled = false }
  vim.list_extend(opts.spec, {
    { "mason-org/mason.nvim", enabled = false },
    { "mfussenegger/nvim-lint", enabled = false },
    { "mason-org/mason-lspconfig.nvim", enabled = false },
    { "nvim-treesitter/nvim-treesitter", opts = function(_, o) o.ensure_installed = {} end },
    { "gbprod/yanky.nvim", opts = { system_clipboard = { sync_with_ring = false } } },
    { "alexghergh/nvim-tmux-navigation", enabled = false },
    { "lmilojevicc/herdr-splits.nvim", enabled = false },
  })
  return setup(opts)
end
dofile(config .. "/init.lua")
-- Keep the demo's write-only terminal clipboard; never query a live clipboard.
vim.opt.clipboard = {}
