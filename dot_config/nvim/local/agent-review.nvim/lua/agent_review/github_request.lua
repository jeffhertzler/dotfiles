-- Serial read operations shared by PR discovery and snapshot loading. Each
-- operation has one active child process and delivers at most one result.
local M = {}

function M.new(runner, options, callback)
  local stopped, active = false, nil
  local function finish(result, err)
    if stopped then return end
    stopped = true
    callback(result, err)
  end
  local function cancel()
    if stopped then return end
    stopped = true
    if active and active.kill then pcall(active.kill, active, 15) end
  end
  local function command(argv, env, consume)
    if stopped then return end
    local opts = { text = true, cwd = options.cwd, env = env,
      timeout = argv[1] == "gh" and (options.timeout_ms or 30000) or 10000 }
    local ok, process = pcall(runner, argv, opts, function(result)
      vim.schedule(function()
        if stopped then return end
        active = nil
        if result.code ~= 0 then
          local reason = vim.trim(result.stderr or "")
          if argv[2] == "symbolic-ref" then
            reason = "Detached HEAD or no current branch" .. (reason ~= "" and (": " .. reason) or "")
          elseif reason == "" then
            reason = result.code == 124 and "request timed out" or ("command exited with code " .. tostring(result.code))
          end
          finish(nil, argv[1] .. " read failed: " .. reason)
          return
        end
        local success, err = pcall(consume, result.stdout or "")
        if not success then
          if stopped then error(err) end -- Do not swallow errors in the caller's completion callback.
          finish(nil, "Invalid " .. argv[1] .. " response: " .. tostring(err))
        end
      end)
    end)
    if ok then active = process
    else vim.schedule(function() finish(nil, "Unable to start " .. argv[1] .. ": " .. tostring(process)) end) end
  end
  return command, finish, { cancel = cancel }
end

-- Keep partial pages private. The caller supplies a stable key for each node;
-- identical boundary duplicates are safe, inconsistent duplicates are not.
function M.collection(field, key_for)
  local nodes, seen, cursors, total = {}, {}, {}, nil
  return function(connection)
    assert(type(connection) == "table" and vim.islist(connection.nodes), "missing " .. field .. " connection")
    local count, info = connection.totalCount, connection.pageInfo
    assert(type(count) == "number" and count >= 0 and count % 1 == 0, "missing collection count")
    total = total or count
    assert(total == count, "collection changed while loading; refresh again")
    assert(type(info) == "table" and type(info.hasNextPage) == "boolean", "missing pagination metadata")
    local previous = #nodes
    for _, node in ipairs(connection.nodes) do
      local key, normalized = key_for(node)
      if seen[key] then
        assert(vim.deep_equal(seen[key], node), "record changed during pagination; refresh again")
      else
        seen[key] = node
        nodes[#nodes + 1] = normalized or node
      end
    end
    assert(#nodes <= total, "collection changed while loading; refresh again")
    local cursor = info.endCursor
    assert(cursor == vim.NIL or (type(cursor) == "string" and cursor ~= ""), "missing or empty pagination cursor")
    if info.hasNextPage then
      assert(#nodes > previous, "pagination made no progress; refresh again")
      assert(type(cursor) == "string" and not cursors[cursor], "incomplete or repeated pagination cursor")
      cursors[cursor] = true
      return cursor
    end
    assert(#nodes == total, "incomplete or changed " .. field .. " collection; refresh again")
    return nil, nodes
  end
end

return M
