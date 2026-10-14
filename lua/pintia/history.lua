--- Recently opened problems and the latest verdict, kept next to the session file.
local config = require('pintia.config')
local api = require('pintia.api')
local storage = require('pintia.storage')

local M = {}

local MAX_RECENT = 15
local MAX_SUBMISSIONS = 100

local function file()
  return vim.fn.fnamemodify(config.get().session_file, ':h') .. '/history.json'
end

local function account_key()
  return api.account_key()
end

local function read_file()
  local path = file()
  if vim.fn.filereadable(path) == 0 then
    return {}
  end
  local ok, data = pcall(function()
    local fd = io.open(path, 'r')
    if not fd then
      return {}
    end
    local content = fd:read('*a')
    fd:close()
    return vim.json.decode(content)
  end)
  if not ok or type(data) ~= 'table' then
    return {}
  end
  return data
end

function M.load()
  local root = read_file()
  local data
  if type(root.accounts) == 'table' then
    data = root.accounts[account_key()]
  elseif type(root.recent) == 'table' or type(root.submissions) == 'table' or root.last_verdict then
    -- Migrate the old single-account format on the next write. Assign it to
    -- the account currently active so old data remains available to its owner.
    data = root
  end
  data = type(data) == 'table' and data or {}
  local recent = {}
  for _, entry in ipairs(type(data.recent) == 'table' and data.recent or {}) do
    if type(entry) == 'table' and type(entry.ref) == 'table' and entry.ref.psID ~= nil and entry.ref.pID ~= nil then
      recent[#recent + 1] = entry
    end
  end
  local submissions = {}
  for _, entry in ipairs(type(data.submissions) == 'table' and data.submissions or {}) do
    if type(entry) == 'table' and entry.sid ~= nil and type(entry.ref) == 'table' then
      submissions[#submissions + 1] = entry
    end
  end
  data.recent = recent
  data.submissions = submissions
  if type(data.last_verdict) ~= 'table' then
    data.last_verdict = nil
  end
  return data
end

local function save(data)
  local path = file()
  vim.fn.mkdir(vim.fn.fnamemodify(path, ':h'), 'p')
  local root = read_file()
  local accounts = type(root.accounts) == 'table' and root.accounts or {}
  if type(root.accounts) ~= 'table' and (type(root.recent) == 'table' or type(root.submissions) == 'table' or root.last_verdict) then
    accounts[account_key()] = root
  end
  accounts[account_key()] = data
  local ok, err = storage.write_private_json(path, { version = 2, accounts = accounts })
  if not ok then
    vim.notify('pintia: 无法保存本地提交历史：' .. tostring(err), vim.log.levels.WARN)
  end
  return ok, err
end

--- Stable key for a ref ("psID-pID").
function M.ref_key(ref)
  return tostring(ref.psID) .. '-' .. tostring(ref.pID)
end

--- Remember that a problem was opened/pulled; most recent first.
function M.record(ref, title, dir)
  local data = M.load()
  local key = M.ref_key(ref)
  local recent = { { key = key, ref = ref, title = title, dir = dir, at = os.time() } }
  for _, entry in ipairs(data.recent) do
    if entry.key ~= key then
      recent[#recent + 1] = entry
    end
  end
  while #recent > MAX_RECENT do
    table.remove(recent)
  end
  data.recent = recent
  save(data)
end

function M.recent(limit)
  local data = M.load()
  local out = {}
  for i, entry in ipairs(data.recent) do
    if limit and i > limit then
      break
    end
    out[#out + 1] = entry
  end
  return out
end

--- Short verdict line shown on the dashboard ("AC 答案正确").
function M.set_last_verdict(submission_id, short, name)
  local data = M.load()
  data.last_verdict = { sid = submission_id, short = short, name = name, at = os.time() }
  save(data)
end

function M.last_verdict()
  return M.load().last_verdict
end

function M.record_submission(sid, ref, title, custom)
  local data = M.load()
  local entries = { { sid = tostring(sid), ref = ref, title = title or '', custom = custom == true, at = os.time() } }
  for _, item in ipairs(data.submissions) do
    if tostring(item.sid) ~= tostring(sid) then
      entries[#entries + 1] = item
    end
  end
  while #entries > MAX_SUBMISSIONS do
    table.remove(entries)
  end
  data.submissions = entries
  save(data)
end

function M.submissions(limit)
  local entries = M.load().submissions
  local out = {}
  for i, item in ipairs(entries) do
    if limit and i > limit then
      break
    end
    out[#out + 1] = item
  end
  return out
end

function M.set_submission_verdict(sid, short, name)
  local data = M.load()
  for _, item in ipairs(data.submissions) do
    if tostring(item.sid) == tostring(sid) then
      item.short = short
      item.name = name
      break
    end
  end
  save(data)
end

return M
