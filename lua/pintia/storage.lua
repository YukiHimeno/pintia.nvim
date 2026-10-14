--- Small private, atomic JSON persistence for local Pintia metadata.
local M = {}

function M.write_private_json(path, value)
  local ok, content = pcall(vim.json.encode, value)
  if not ok then
    return false, content
  end
  local parent = vim.fn.fnamemodify(path, ':h')
  vim.fn.mkdir(parent, 'p')
  local suffix = tostring(vim.uv.hrtime()):gsub('%D', '')
  local temporary = path .. '.tmp-' .. suffix
  local fd, err = vim.uv.fs_open(temporary, 'wx', 384)
  if not fd then
    return false, err
  end
  local chmod_ok, chmod_err = true, nil
  if vim.fn.has('win32') ~= 1 then
    chmod_ok, chmod_err = vim.uv.fs_fchmod(fd, 384)
  end
  local write_err
  if chmod_ok then
    local offset = 0
    while offset < #content do
      local written, err = vim.uv.fs_write(fd, content:sub(offset + 1), offset)
      if not written or written <= 0 then
        write_err = err or 'short write'
        break
      end
      offset = offset + written
    end
  else
    write_err = chmod_err
  end
  if not write_err then
    local _, sync_err = vim.uv.fs_fsync(fd)
    write_err = sync_err
  end
  vim.uv.fs_close(fd)
  if write_err then
    os.remove(temporary)
    return false, write_err
  end
  local renamed, rename_err = vim.uv.fs_rename(temporary, path)
  if not renamed then
    os.remove(temporary)
    return false, rename_err
  end
  return true
end

return M
