--- Local, per-account bookmarks for problems.
local api = require('pintia.api')
local storage = require('pintia.storage')

local M = {}
local cache

local function path()
  return vim.fn.stdpath('data') .. '/pintia/favorites.json'
end

local function user_key()
  return api.account_key()
end

local function load()
  if cache then
    return cache
  end
  local fd = io.open(path(), 'r')
  if not fd then
    cache = {}
    return cache
  end
  local content = fd:read('*a')
  fd:close()
  local ok, data = pcall(vim.json.decode, content)
  cache = ok and type(data) == 'table' and data or {}
  for key, items in pairs(cache) do
    if type(items) ~= 'table' then
      cache[key] = nil
    end
  end
  return cache
end

local function save()
  local target = path()
  return storage.write_private_json(target, load())
end

function M.list()
  local items = load()[user_key()]
  local out = {}
  if type(items) == 'table' then
    for _, item in ipairs(items) do
      if type(item) == 'table' and item.psID ~= nil and item.pID ~= nil then
        out[#out + 1] = vim.deepcopy(item)
      end
    end
  end
  return out
end

function M.contains(psID, pID)
  for _, item in ipairs(M.list()) do
    if type(item) == 'table' and tostring(item.psID) == tostring(psID) and tostring(item.pID) == tostring(pID) then
      return true
    end
  end
  return false
end

function M.toggle(problem)
  local psID = problem and problem.psID and tostring(problem.psID) or ''
  local pID = problem and problem.pID and tostring(problem.pID) or ''
  if psID == '' or pID == '' then
    return false, false, '题集 ID 或题目 ID 缺失'
  end
  local key = user_key()
  load()[key] = load()[key] or {}
  local items = load()[key]
  for i = #items, 1, -1 do
    local item = items[i]
    if type(item) ~= 'table' then
      table.remove(items, i)
    end
  end
  for i, item in ipairs(items) do
    if tostring(item.psID) == psID and tostring(item.pID) == pID then
      table.remove(items, i)
      local ok, err = save()
      if not ok then
        table.insert(items, i, item)
      end
      return ok, false, err
    end
  end
  items[#items + 1] = {
    psID = psID,
    pID = pID,
    psName = problem.psName or '',
    label = problem.label or '',
    title = problem.title or '',
  }
  local ok, err = save()
  if not ok then
    table.remove(items)
  end
  return ok, true, err
end

function M.clear()
  local key = user_key()
  local previous = load()[key]
  load()[key] = {}
  local ok, err = save()
  if not ok then
    load()[key] = previous
  end
  return ok, err
end

return M
