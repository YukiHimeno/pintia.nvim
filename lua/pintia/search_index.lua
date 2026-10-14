--- Per-account local index of searchable Pintia problems.
local api = require('pintia.api')
local storage = require('pintia.storage')

local M = {}
local MAX_ENTRIES = 100000

local function path()
  local account = api.account_key()
  local digest = vim.fn.sha256(account)
  return vim.fn.stdpath('data') .. '/pintia/search-index-' .. digest .. '.json'
end

local function valid_entry(entry)
  return type(entry) == 'table' and type(entry.psID) == 'string' and entry.psID ~= ''
    and type(entry.pID) == 'string' and entry.pID ~= '' and type(entry.title) == 'string'
end

function M.load()
  local index_path = path()
  local stat = vim.uv.fs_lstat(index_path)
  if not stat or stat.type ~= 'file' then
    return nil
  end
  local ok, data = pcall(function()
    local fd = io.open(index_path, 'r')
    local content = fd:read('*a')
    fd:close()
    return vim.json.decode(content)
  end)
  if not ok or type(data) ~= 'table' or data.version ~= 1 or type(data.entries) ~= 'table' then
    return nil
  end
  local entries = {}
  for _, entry in ipairs(data.entries) do
    if valid_entry(entry) then
      entries[#entries + 1] = entry
      if #entries >= MAX_ENTRIES then
        break
      end
    end
  end
  data.entries = entries
  return data
end

function M.save(entries)
  local clean = {}
  for _, entry in ipairs(entries or {}) do
    if valid_entry(entry) then
      clean[#clean + 1] = entry
      if #clean >= MAX_ENTRIES then
        break
      end
    end
  end
  table.sort(clean, function(a, b)
    local left = (a.psName or '') .. '\0' .. (a.label or '') .. '\0' .. a.title
    local right = (b.psName or '') .. '\0' .. (b.label or '') .. '\0' .. b.title
    return left < right
  end)
  return storage.write_private_json(path(), {
    version = 1,
    updatedAt = os.date('!%Y-%m-%dT%H:%M:%SZ'),
    entries = clean,
  }), clean
end

function M.problem_entry(problem, problem_set)
  if type(problem) ~= 'table' or problem.id == nil or type(problem_set) ~= 'table' or problem_set.id == nil then
    return nil
  end
  return {
    psID = tostring(problem_set.id),
    psName = tostring(problem_set.name or ''),
    pID = tostring(problem.id),
    label = tostring(problem.label or ''),
    title = tostring(problem.title or ''),
    score = tonumber(problem.score) or 0,
    type = tostring(problem.type or ''),
  }
end

function M.items(index)
  local items = {}
  for _, entry in ipairs(index and index.entries or {}) do
    items[#items + 1] = {
      label = string.format('%s  %s  [%s]  %s', entry.psName, entry.label, entry.type, entry.title),
      data = entry,
    }
  end
  return items
end

function M.path()
  return path()
end

return M
