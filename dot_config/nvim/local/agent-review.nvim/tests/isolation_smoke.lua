-- Run in a separate interactive process with dev.sh, never through live RPC.
local result_path = assert(vim.env.AGENT_REVIEW_ISOLATION_RESULT)
local function check()
  assert(vim.env.NVIM == nil and vim.env.NVIM_SERVER == nil)
  assert(vim.env.NVIM_AGENT_REVIEW_STATE == nil)
  assert(vim.env.HERDR_ENV == nil and vim.env.TMUX == nil)
  assert(vim.env.PI_FEEDBACK_CATALOG == nil and vim.env.PI_FEEDBACK_METADATA == nil)
  assert(vim.env.PI_SESSION_ID == nil and vim.env.PI_SESSION_FILE == nil)
  assert(vim.env.GH_CONFIG_DIR == vim.env.AGENT_REVIEW_EXPECTED_GH_CONFIG, "sandbox must retain read-only access to existing gh authentication")
  for kind, env in pairs({ config = "XDG_CONFIG_HOME", data = "XDG_DATA_HOME", cache = "XDG_CACHE_HOME", state = "XDG_STATE_HOME" }) do
    assert(vim.startswith(vim.fn.stdpath(kind), vim.env[env] .. "/"))
  end
  assert(vim.startswith(vim.v.servername, vim.env.XDG_RUNTIME_DIR .. "/"))
  for _, path in ipairs(vim.opt.runtimepath:get()) do
    assert(not path:find("/.local/share/nvim/lazy/", 1, true), "normal installed plugins must not be in runtimepath")
  end
  local sent, notify = nil, vim.notify
  vim.notify = function() end
  require("agent_bridge.transport").send("must not reach a working agent", {}, function(ok) sent = ok end)
  vim.notify = notify
  assert(sent == false, "developer transport must be disabled")
  local review = require("agent_review")
  local fixture = dofile(vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/tests/github_fixture.lua")
  assert(review.annotation.add({ body = "isolated developer smoke note" }))
  review.github.open("https://github.com/example/project/pull/7", { runner = fixture.runner(fixture.load()), picker = false }, function(ok, err)
    assert(ok, err)
    local owner, source = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
    vim.cmd("AgentReview list --origin=github")
    vim.defer_fn(function()
      local ok, err = xpcall(function()
        assert(require("snacks").picker.get()[1], "real picker did not open")
        local function footer(win) return vim.inspect(vim.api.nvim_win_get_config(win).footer) end
        assert(vim.iter(vim.api.nvim_list_wins()):any(function(win)
          return footer(win):find("Enter: open", 1, true)
        end), "picker has no visible controls")
        vim.api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
        local popup = vim.api.nvim_get_current_win()
        assert(vim.b.agent_review_github and not vim.bo.modifiable, "Enter did not focus the discussion")
        local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
        assert(text:find("reviewer", 1, true) and text:find("Agreed.", 1, true))
        assert(footer(popup):find("Esc: close", 1, true), "missing discussion close hint")
        vim.api.nvim_feedkeys(vim.keycode("<Esc>"), "mx", false)
        assert(not vim.api.nvim_win_is_valid(popup), "Esc left the original popup open")
        assert(vim.api.nvim_get_current_win() == owner and vim.api.nvim_get_current_buf() == source)
      end, debug.traceback)
      vim.fn.writefile({ ok and "interactive isolation, picker and thread viewer passed" or err }, result_path)
      vim.cmd(ok and "qa!" or "cquit 1")
    end, 200)
  end)
end
local ok, err = xpcall(check, debug.traceback)
if not ok then
  vim.fn.writefile({ tostring(err) }, result_path)
  vim.cmd("cquit 1")
end
