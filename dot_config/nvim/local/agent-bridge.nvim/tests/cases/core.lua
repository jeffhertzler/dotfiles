local file = assert(vim.env.AGENT_BRIDGE_TEST_FILE)
vim.cmd("edit " .. vim.fn.fnameescape(file))

local transport = require("agent_bridge.transport")
local original_send = transport.send
local sent = {}
transport.send = function(message, opts, done)
  table.insert(sent, { message = message, opts = opts })
  if done then done(true) end
end

local bridge = require("agent_bridge").setup({})
assert(vim.fn.exists(":Agent") == 2)
assert(vim.fn.exists(":AgentBridge") == 0)

local completed
assert(bridge.send("direct message", { submit = true }, function(ok) completed = ok end))
assert(completed == true)
assert(sent[1].message == "direct message" and sent[1].opts.submit == true)

completed = nil
assert(not bridge.send("  ", {}, function(ok) completed = ok end))
assert(completed == false and #sent == 1)

assert(bridge.context.send("file", { switch_to_target = false }))
assert(sent[2].message == "@" .. vim.fn.fnamemodify(file, ":~:."))
assert(sent[2].opts.switch_to_target == false)

vim.cmd("Agent send file")
assert(sent[3].message == sent[2].message)

transport.send = original_send

-- The same last-moment guard protects both backends, including error fallback.
local targets = require("agent_bridge.targets")
local util = require("agent_bridge.util")
local selected = { backend = "herdr", pane_id = "test:p1", agent = "pi", workspace_id = "test" }
vim.env.HERDR_ENV, vim.env.HERDR_WORKSPACE_ID, vim.env.HERDR_PANE_ID = "1", "test", "test:p0"
local calls, live = {}, true
util.herdr = function(kind, action, pane, text)
  if kind == "agent" and action == "list" then
    return vim.json.encode({ result = { agents = live and { selected } or {} } })
  end
  assert(pane == selected.pane_id)
  calls[#calls + 1] = { kind, action, text }
  return ""
end
local function guarded()
  completed = nil
  bridge.send("line 1\nline 2", { before_send = function() return true end, submit = false,
    switch_to_target = true }, function(ok) completed = ok end)
end
guarded()
assert(completed and vim.deep_equal(calls, {
  { "pane", "send-text", "\27[200~line 1\nline 2\27[201~" }, { "agent", "focus" },
}))
-- The selected agent exited while the choice was pending.
local choose_target
targets.resolve = function(_, done) choose_target = done end
local setreg = vim.fn.setreg
vim.fn.setreg = function() error("cancelled handoffs do not copy") end
guarded()
live = false
choose_target(selected)
assert(completed == false and #calls == 2)
vim.env.HERDR_ENV = nil
util.run = function(command)
  assert(command[2] == "list-panes")
  return "%2\tbash\t/sandbox\n"
end
guarded()
choose_target({ backend = "tmux", pane_id = "%2", agent = "pi" })
assert(completed == false)
-- Even if Pi was still listed, tmux itself can reject the last-moment
-- command/bracketed-paste check. No focus, Enter or clipboard fallback.
local system, cleaned = vim.fn.system, false
util.run = function(command)
  if command[2] == "list-panes" then return "%2\tpi\t/sandbox\n" end
  assert(command[2] == "delete-buffer")
  cleaned = true
  return ""
end
vim.fn.system = function(argv, input)
  local command = table.concat(argv, " ")
  assert(input == "line 1\nline 2" and not command:find("line 1", 1, true))
  assert(command:find("if-shell -F -t %2", 1, true) and command:find("bracket_paste_flag", 1, true))
  assert(command:find("pane_current_command", 1, true) and command:find("paste-buffer -d -p", 1, true))
  return "cancelled\n"
end
guarded()
choose_target({ backend = "tmux", pane_id = "%2", agent = "pi" })
vim.fn.system = system
assert(completed == false and cleaned)
vim.fn.setreg = setreg

for _, herdr in ipairs({ false, true }) do
  local choose, valid, result = nil, true, nil
  targets.in_herdr = function() return herdr end
  targets.resolve = function(_, done) choose = done end
  local setreg = vim.fn.setreg
  vim.fn.setreg = function() error("a stale message must not reach the clipboard") end
  bridge.send("stale context", { before_send = function() return valid end }, function(ok) result = ok end)
  assert(choose and result == nil)
  valid = false
  choose(nil, "no longer available")
  vim.fn.setreg = setreg
  assert(result == false)
end
