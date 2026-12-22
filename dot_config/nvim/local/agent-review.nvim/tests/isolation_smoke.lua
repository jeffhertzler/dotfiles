-- Run in a separate interactive process with dev.sh, never through live RPC.
local full_profile = vim.env.AGENT_REVIEW_FULL_PROFILE == "1"
local result_path = full_profile and (vim.env.XDG_STATE_HOME .. "/result.txt") or assert(vim.env.AGENT_REVIEW_ISOLATION_RESULT)
local function check()
  assert(vim.env.NVIM == nil and vim.env.NVIM_SERVER == nil)
  assert(vim.env.NVIM_AGENT_REVIEW_STATE == nil)
  assert(vim.env.HERDR_ENV == nil and vim.env.TMUX == nil)
  assert(vim.env.PI_FEEDBACK_CATALOG == nil and vim.env.PI_FEEDBACK_METADATA == nil)
  assert(vim.env.PI_SESSION_ID == nil and vim.env.PI_SESSION_FILE == nil)
  if full_profile then
    assert(not vim.env.GH_CONFIG_DIR and vim.g.colors_name == "catppuccin")
    local lazy = require("lazy.core.config")
    assert(not lazy.options.install.missing and not lazy.options.checker.enabled and not lazy.options.local_spec)
    for _, name in ipairs({ "agent-review.nvim", "agent-bridge.nvim", "agent-diff.nvim" }) do
      assert(lazy.plugins[name].dir == vim.fn.stdpath("config") .. "/local/" .. name)
    end
    assert(vim.fn.maparg(" ra", "n") ~= "" and vim.fn.maparg(" rl", "n") ~= "")
    assert(vim.fn.filewritable(vim.api.nvim_buf_get_name(0)) == 0)
  else
    assert(vim.env.GH_CONFIG_DIR == vim.env.AGENT_REVIEW_EXPECTED_GH_CONFIG)
  end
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
  local data = fixture.load()
  local comment = data.ReviewMessages.THREAD_1[1].data.node.comments.nodes[1]
  comment.body = "Love this :heart_eyes: :+1: :unknown: `:heart_eyes:`\n```lua\n:smile:\n```"
  review.github.open("https://github.com/example/project/pull/7", { runner = fixture.runner(data), picker = false }, function(ok, err)
    assert(ok, err)
    local owner, source = vim.api.nvim_get_current_win(), vim.api.nvim_get_current_buf()
    if full_profile then
      for _, key in ipairs({ "rn", "rp", "rgo", "rgr", "rgl", "rga", "rgn", "rgc" }) do
        assert(vim.fn.maparg(" " .. key, "n", false, true).desc, "missing review key " .. key)
      end
      assert(vim.fn.maparg(" rgu", "n") == "")
      vim.api.nvim_feedkeys(" rgl", "mx", false)
    else
      vim.cmd("AgentReview list --origin=github")
    end
    vim.defer_fn(function()
      local ok, err = xpcall(function()
        if full_profile then
          assert(package.loaded.lualine and package.loaded.yanky, "expected lualine and Yanky")
          assert(vim.v.errmsg == "", vim.v.errmsg)
        end
        local active = assert(require("snacks").picker.get()[1], "real picker did not open")
        assert(review.github.current().pr.number == 7, "use the picker's owner checkout")
        assert(vim.wait(1500, function()
          local buf = active.preview.win.buf
          return buf and vim.api.nvim_buf_is_valid(buf)
            and table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n"):find("Agreed.", 1, true)
        end), "picker should preview the conversation and replies")
        local function footer(win) return vim.inspect(vim.api.nvim_win_get_config(win).footer) end
        assert(vim.iter(vim.api.nvim_list_wins()):any(function(win)
          return footer(win):find("Enter: open", 1, true)
        end), "picker has no visible controls")
        vim.api.nvim_feedkeys(vim.keycode("<CR>"), "mx", false)
        local popup = vim.api.nvim_get_current_win()
        assert(vim.b.agent_review_github and not vim.bo.modifiable, "Enter did not focus the discussion")
        local text = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
        assert(text:find("reviewer", 1, true) and text:find("Agreed.", 1, true))
        assert(text:find("Love this 😍 👍 :unknown: `:heart_eyes:`", 1, true) and text:find(":smile:", 1, true))
        assert(footer(popup):find("Esc: close", 1, true), "missing discussion close hint")
        local function key(k) vim.api.nvim_feedkeys(vim.keycode(k), "mx", false) end
        local function check_details()
          local summary = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
          assert(summary:find("Preserve errors", 1, true) and summary:find("Reply 1", 1, true))
          local links = assert(summary:find("Links and IDs", 1, true))
          assert(summary:find("Reply 1", 1, true) < links and summary:find("discussion_r12", 1, true) > links)
          assert(not vim.bo.modifiable and not footer(0):find("r:", 1, true))
          assert(vim.fn.maparg("r", "n", false, true).buffer ~= 1)
        end
        local height = vim.api.nvim_win_get_height(popup)
        key("j"); key("d")
        check_details()
        assert(vim.api.nvim_win_get_height(popup) > height)
        key("G"); key("d")
        assert(vim.api.nvim_win_get_cursor(0)[1] == 2 and vim.api.nvim_win_get_height(popup) == height)
        local function preview()
          key("s")
          assert(vim.inspect(vim.api.nvim_win_get_config(0).title):find("nothing sent", 1, true), "expected sandbox preview")
          assert(not vim.bo.modifiable and vim.bo.filetype == "markdown" and vim.wo.linebreak)
          local lines = vim.api.nvim_buf_get_lines(0, 0, -1, false)
          local body = table.concat(lines, "\n")
          assert(body:find("> Agreed.", 1, true) and not body:find("isolated developer smoke note", 1, true))
          assert(body:find("Love this 😍 👍", 1, true) and body:find("> :smile:", 1, true))
          key("yy")
          assert(vim.fn.getreg("0") == lines[1] .. "\n", "yy failed inside the preview")
          key("v$hy")
          assert(vim.fn.getreg("0") == lines[1], "visual yank failed inside the preview")
          assert(not body:find("untrusted", 1, true) and not body:find("Do not post", 1, true))
          assert(not body:find("## References", 1, true) and not body:find("THREAD_1", 1, true))
          key("ggVGy")
          assert(vim.fn.getreg("0") == body .. "\n", "copy all should only include visible review text")
          key("ggj"); key("d"); check_details()
          local full = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
          assert(full:find("untrusted", 1, true) and full:find("Do not post", 1, true))
          assert(full:find("Love this :heart_eyes: :+1:", 1, true))
          assert(full:find("## References", 1, true) and full:find("THREAD_1", 1, true))
          assert(vim.api.nvim_get_current_line() == "## References" and not vim.bo.modifiable)
          key("G"); key("d")
          assert(vim.deep_equal(vim.api.nvim_buf_get_lines(0, 0, -1, false), lines))
          assert(vim.api.nvim_win_get_cursor(0)[1] == 2 and not vim.bo.modifiable)
          key("q")
          return body
        end
        key("a")
        local single = preview()
        assert(single:find("Addressed locally", 1, true) and not single:find("obsolete", 1, true))
        assert(not single:find("Cached ", 1, true) and not single:find("Preserve errors", 1, true))
        assert(single:find("Unmapped:", 1, true), "a missing revision must travel as a warning, not guessed code")
        assert(vim.api.nvim_get_current_win() == popup)
        key("<Esc>")
        assert(not vim.api.nvim_win_is_valid(popup), "Esc left the original popup open")
        assert(vim.api.nvim_get_current_win() == owner and vim.api.nvim_get_current_buf() == source)
        if full_profile then
          local normal_n, normal_p = vim.fn.maparg("n", "n"), vim.fn.maparg("p", "n")
          key(" rn")
          assert(vim.b.agent_review_github.thread_id == "THREAD_1")
          assert(vim.fn.maparg("n", "n") == normal_n and vim.fn.maparg("p", "n") == normal_p)
          key(" rn")
          assert(vim.b.agent_review_github.thread_id == "THREAD_2")
          key(" rp")
          assert(vim.b.agent_review_github.thread_id == "THREAD_1")
          key("q")
          assert(vim.api.nvim_get_current_win() == owner and vim.api.nvim_get_current_buf() == source)
          for shortcut, count in pairs({ [" rga"] = 1, [" rgn"] = 3 }) do
            key(shortcut)
            assert(vim.wait(2000, function()
              local picker = require("snacks").picker.get()[1]
              return picker and picker:count() == count
            end, 10), "wrong filtered list for " .. shortcut)
            key("<Esc>")
            assert(vim.wait(1000, function() return vim.api.nvim_get_current_win() == owner end))
          end
        end
        vim.cmd("AgentReview list --origin=github")
        assert(vim.wait(2000, function()
          local picker = require("snacks").picker.get()[1]
          return picker and picker:count() == 4 and vim.api.nvim_get_current_win() ~= owner
        end, 10))
        key("<Tab>"); key("<Tab>")
        local multi = preview()
        assert(multi:find("## 1. sample.lua", 1, true) and multi:find("## 2. old.lua", 1, true))
        assert(multi:find("obsolete", 1, true) and not multi:find("Thanks for looking", 1, true))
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
