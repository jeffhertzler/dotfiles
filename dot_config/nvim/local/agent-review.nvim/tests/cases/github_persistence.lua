vim.cmd("edit " .. vim.fn.fnameescape(vim.env.AGENT_REVIEW_TEST_FILE))
local review = require("agent_review")
local session = assert(review.session.create("Keep my named session"))
local note = assert(review.annotation.add({ body = "keep durable draft" }))
local persistence = require("agent_review.persistence")
local path = vim.env.NVIM_AGENT_REVIEW_STATE
assert(persistence.save_now())
local document = vim.json.decode(table.concat(vim.fn.readfile(path), "\n"))
-- v2 migration must retain session identity/name, not remigrate annotations.
document.schemaVersion = 2
document.githubSnapshots = nil
local legacy = vim.deepcopy(document.annotations[1])
legacy.id, legacy.body = "github:note-1", "legacy private via RPC"
table.insert(document.annotations, legacy)
vim.fn.writefile({ vim.json.encode(document) }, path)
assert(persistence.reload())
assert(review.session.current().id == session.id and review.session.current().name == "Keep my named session")
assert(review.annotation.get(note.id))
assert(review.payload():find(legacy.body, 1, true), "v2 private notes must not be reclassified by ID prefix")
assert(persistence.save_now())
assert(persistence.reload())
assert(review.annotation.get(legacy.id) and review.payload():find(legacy.body, 1, true))
assert(require("agent_review.rpc").resolve({ ids = { legacy.id } }).ok)

local function refuses_overwrite(contents)
  vim.fn.writefile({ contents }, path, "b")
  local ok = persistence.reload()
  assert(not ok)
  assert(not persistence.save_now())
  assert(table.concat(vim.fn.readfile(path), "\n") == contents, "invalid state must remain untouched")
  assert(review.annotation.get(note.id).body == "keep durable draft")
end
refuses_overwrite("corrupt JSON")
document.schemaVersion = 999
refuses_overwrite(vim.json.encode(document))
document.schemaVersion = 3
document.githubSnapshots = { [session.id] = { pr = {}, threads = {} } }
refuses_overwrite(vim.json.encode(document))
document.githubSnapshots = {}
document.githubIdHashes = { bad = true }
refuses_overwrite(vim.json.encode(document))
