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
