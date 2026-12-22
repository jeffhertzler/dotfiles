local M = {}
function M.load()
  return vim.json.decode(table.concat(vim.fn.readfile(vim.env.AGENT_REVIEW_PLUGIN_ROOT .. "/tests/fixtures/github.json"), "\n"))
end
function M.runner(fixture, options)
  options = options or {}
  return function(command, opts, done)
    assert(command[1] == "gh" and command[2] == "api" and command[3] == "graphql")
    assert(opts.env.GH_HOST == (options.hostname or "github.com"))
    local query, id, cursor
    for _, arg in ipairs(command) do
      query = arg:match("^query=(.*)") or query
      id = arg:match("^id=(.*)") or id
      cursor = arg:match("^cursor=(.*)") or cursor
    end
    assert(query and not query:find("mutation", 1, true), "loading must issue only read queries")
    local operation = assert(query:match("query (%w+)"))
    local pages = operation == "ReviewMessages" and fixture[operation][id] or fixture[operation]
    local page = assert(pages[cursor and 2 or 1], "unexpected page")
    local result = { code = 0, stdout = vim.json.encode(page), stderr = "" }
    if options.transform then result = options.transform(operation, cursor, id, result) or result end
    local process = { cancelled = false }
    function process.kill() process.cancelled = true end
    vim.schedule(function() done(result) end)
    return process
  end
end
return M
