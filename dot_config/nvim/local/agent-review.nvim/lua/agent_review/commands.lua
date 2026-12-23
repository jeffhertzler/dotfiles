local M = {}

local function notify(message, level)
  vim.notify(message, level, { title = "Agent Review" })
end

local function words(args)
  return vim.split(vim.trim(args or ""), "%s+", { trimempty = true })
end

local function has(items, value)
  return vim.tbl_contains(items, value)
end

local function optional_id(items, index)
  local value = items[index]
  return value and not vim.startswith(value, "--") and value or nil
end

local function dispatch(api, command)
  local args = words(command.args)
  local action = args[1] or "list"

  if action == "list" then
    local opts = { all = has(args, "--all") }
    for _, arg in ipairs(args) do
      opts.origin = arg:match("^%-%-origin=(.*)$") or opts.origin
      opts.state = arg:match("^%-%-state=(.*)$") or opts.state
    end
    api.list(opts)
  elseif action == "github" then
    local remote = require("agent_review").github
    if args[2] == "open" then remote.open(args[3])
    elseif args[2] == "refresh" then remote.refresh()
    elseif args[2] == "report" then remote.report()
    elseif args[2] == "triage" then remote.triage()
    elseif args[2] == "thread" then remote.thread()
    elseif args[2] == "next" then remote.step(1)
    elseif args[2] == "previous" then remote.step(-1)
    elseif args[2] == "clear-cache" then remote.clear_cache()
    elseif args[2] == "navigate" then
      local viewer = vim.b.agent_review_github
      local id = args[3] or (viewer and viewer.thread_id)
      if id then remote.navigate(id, viewer and { session_id = viewer.session_id, winid = viewer.owner_win, viewer_win = vim.api.nvim_get_current_win(), expected_pr = viewer.expected_pr } or {})
      else notify("Usage: :AgentReview github navigate THREAD_ID", vim.log.levels.WARN) end
    else notify("Usage: :AgentReview github open [URL] | refresh | report | triage | thread | next | previous | navigate [THREAD_ID] | clear-cache", vim.log.levels.WARN) end
  elseif action == "add" then
    if args[2] == "old" then
      api.add_old()
    else
      local opts = {}
      if command.range == 2 then
        opts.range = 2
        opts.line1 = command.line1
        opts.line2 = command.line2
        opts.selection_kind = "line"
      end
      api.add(opts)
    end
  elseif action == "edit" then
    api.edit(optional_id(args, 2))
  elseif action == "resolve" then
    api.resolve(optional_id(args, 2))
  elseif action == "reopen" then
    api.reopen(optional_id(args, 2))
  elseif action == "remove" then
    api.remove(optional_id(args, 2))
  elseif action == "send" then
    local submit = has(args, "--submit")
    api.send({
      all = has(args, "--all"),
      submit = submit,
      switch_to_target = not submit,
    })
  elseif action == "compose" then
    api.send({ all = has(args, "--all"), interactive_prompt = true })
  elseif action == "session" then
    local subcommand = args[2] or "list"
    if subcommand == "list" then
      api.sessions()
    elseif subcommand == "new" then
      api.session_new(table.concat(args, " ", 3))
    elseif subcommand == "switch" then
      if not args[3] then
        notify("Usage: :AgentReview session switch <id>", vim.log.levels.WARN)
      else
        api.session_switch(args[3])
      end
    elseif subcommand == "archive" then
      api.session_archive(args[3])
    elseif subcommand == "clear" then
      api.clear_session()
    else
      notify("Unknown session subcommand: " .. subcommand, vim.log.levels.WARN)
    end
  elseif action == "workspace" then
    local subcommand = args[2] or "list"
    if subcommand == "list" then
      api.workspaces()
    elseif subcommand == "clear" then
      api.clear_current()
    else
      notify("Unknown workspace subcommand: " .. subcommand, vim.log.levels.WARN)
    end
  elseif action == "prune" then
    api.prune({ include_stale = has(args, "--stale"), all = has(args, "--all") })
  elseif action == "clear" then
    if has(args, "--all") then
      api.clear()
    else
      notify("Refusing global clear without --all", vim.log.levels.WARN)
    end
  elseif action == "help" then
    return
  else
    notify("Unknown :AgentReview subcommand: " .. action, vim.log.levels.WARN)
  end
end

local function candidates(cmdline, cursorpos)
  local before = cmdline:sub(1, cursorpos)
  local args = before:gsub("^%s*AgentReview!?%s*", "")
  local parsed = words(args)
  local trailing = before:sub(-1):match("%s") ~= nil
  local top = { "add", "list", "edit", "resolve", "reopen", "remove", "send", "compose", "session", "workspace", "prune", "clear", "github" }
  if #parsed == 0 or (#parsed == 1 and not trailing) then
    return top
  end

  local action = parsed[1]
  if action == "add" and (#parsed == 1 or (#parsed == 2 and not trailing)) then
    return { "old" }
  elseif action == "github" then
    return { "open", "refresh", "report", "triage", "thread", "next", "previous", "navigate", "clear-cache" }
  elseif action == "list" then
    return { "--all", "--origin=local", "--origin=github", "--state=open", "--state=resolved", "--state=outdated", "--state=unmapped", "--state=addressed", "--state=unaddressed" }
  elseif action == "compose" then
    return { "--all" }
  elseif action == "send" then
    return { "--submit", "--all" }
  elseif action == "prune" then
    return { "--stale", "--all" }
  elseif action == "clear" then
    return { "--all" }
  elseif action == "workspace" then
    return { "list", "clear" }
  elseif action == "session" then
    if #parsed == 1 or (#parsed == 2 and not trailing) then
      return { "list", "new", "switch", "archive", "clear" }
    elseif parsed[2] == "switch" or parsed[2] == "archive" then
      local result = {}
      for _, session in ipairs(require("agent_review.sessions").list(nil, { include_archived = true })) do
        table.insert(result, session.id)
      end
      return result
    end
  elseif action == "edit" or action == "resolve" or action == "reopen" or action == "remove" then
    local result = {}
    for _, annotation in ipairs(require("agent_review.state").list()) do
      table.insert(result, annotation.id)
    end
    return result
  end
  return {}
end

function M.setup(api)
  vim.api.nvim_create_user_command("AgentReview", function(command)
    dispatch(api, command)
  end, {
    desc = "Manage agent review annotations",
    nargs = "*",
    range = true,
    complete = function(arglead, cmdline, cursorpos)
      return vim.tbl_filter(function(item) return vim.startswith(item, arglead) end, candidates(cmdline, cursorpos))
    end,
  })
end

return M
