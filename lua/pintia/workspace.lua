--- Workspaces: pulled problems on disk (statement.md, meta.json, samples/).
local config = require('pintia.config')
local api = require('pintia.api')

local M = {}
local WINDOWS_DEVICES = { CON = true, PRN = true, AUX = true, NUL = true }

local function slug(title, max_len)
  local cleaned = vim.trim((title or ''):gsub('[%z\1-\31]', ' '):gsub('[/\\:*?"<>|`\']', ' '):gsub('%s+', ' '))
  cleaned = cleaned:gsub('%.', '_')
  if cleaned == '' then
    cleaned = 'untitled'
  end
  if vim.fn.has('win32') == 1 then
    local upper = cleaned:upper()
    if WINDOWS_DEVICES[upper] or upper:match('^COM[1-9]$') or upper:match('^LPT[1-9]$') then
      cleaned = '_' .. cleaned
    end
  end
  return vim.fn.strcharpart(cleaned, 0, max_len or 60)
end

local function truncate_utf8_bytes(text, max_bytes)
  local parts, bytes = {}, 0
  for i = 0, vim.fn.strchars(text) - 1 do
    local char = vim.fn.strcharpart(text, i, 1)
    if bytes + #char > max_bytes then
      break
    end
    parts[#parts + 1] = char
    bytes = bytes + #char
  end
  return table.concat(parts)
end

local function example_tests(problem)
  local cfg = problem.problemConfig or {}
  local prog = cfg.programmingProblemConfig or cfg.codeCompletionProblemConfig or cfg.multipleFileProblemConfig or {}
  local out = {}
  for _, item in ipairs(prog.exampleTestDatas or {}) do
    out[#out + 1] = { name = item.name or ('样例 ' .. #out + 1), input = item.input or '', output = item.output or '' }
  end
  return out
end

--- Where a problem's workspace lives.
function M.dir_for(problem_set_name, problem)
  local root = config.get().workdir
  local set_dir = slug(problem_set_name or problem.problemSetId or 'pintia', 60)
  local label = problem.label and (slug(problem.label, 24) .. '-') or ''
  local title = slug(problem.title)
  title = truncate_utf8_bytes(title, math.max(240 - #label, 1))
  return string.format('%s/%s/%s%s', root, set_dir, label, title)
end

--- Extract the judge driver （裁判测试程序样例） from a code-completion
--- problem's content: the code block right after that heading.
function M.extract_driver(problem)
  local content = problem and problem.content or ''
  local _, e = content:find('裁判测试程序样例')
  local start = e and (content:find('```', e) or 0) + 3 or 0
  if start > 3 then
    -- skip the language tag on the fence line
    local _, eol = content:find('\n', start)
    local block_end = content:find('```', eol and (eol + 1) or start)
    if eol and block_end then
      return vim.trim(content:sub(eol + 1, block_end - 1))
    end
  end
  -- fallback: any fenced block containing a main function
  for code in content:gmatch('```[^\n]*\n(.-)```') do
    if code:find('int main', 1, true) or code:find('public static void main', 1, true) then
      return vim.trim(code)
    end
  end
  return nil
end

--- meta.json content: everything submit/test/poll needs.
function M.meta_for(problem, problem_set_name, url)
  local cfg = problem.problemConfig or {}
  local prog = cfg.programmingProblemConfig or cfg.codeCompletionProblemConfig or cfg.multipleFileProblemConfig or {}
  local meta = {
    version = 1,
    psID = problem.problemSetId,
    psName = problem_set_name or '',
    pID = problem.id,
    label = problem.label or '',
    title = vim.trim(problem.title or ''),
    type = problem.type or 'PROGRAMMING',
    score = problem.score,
    compiler = problem.compiler,
    timeLimit = prog.timeLimit,
    memoryLimit = prog.memoryLimit,
    driver = problem.type == 'CODE_COMPLETION' and M.extract_driver(problem) or nil,
    problemSetId = problem.problemSetId,
    url = url,
    pulledAt = os.date('!%Y-%m-%dT%H:%M:%SZ'),
  }
  if problem.type == 'MULTIPLE_FILE' then
    meta.multipleFile = {
      cpuCount = prog.cpuCount,
      template = prog.template,
      files = vim.deepcopy(prog.files or {}),
      judgeZip = prog.judgeZip,
      originalScore = prog.originalScore,
      compiles = vim.deepcopy(prog.compiles or {}),
      tools = vim.deepcopy(prog.tools or {}),
      withLocalhostNetwork = prog.withLocalhostNetwork,
    }
  end
  return meta
end

function M.url_for(problem)
  local type_ids = { PROGRAMMING = 7, CODE_COMPLETION = 6, MULTIPLE_FILE = 9 }
  local type_id = type_ids[problem.type]
  if not type_id then
    return string.format('https://pintia.cn/problem-sets/%s', problem.problemSetId)
  end
  return string.format('https://pintia.cn/problem-sets/%s/exam/problems/type/%d?problemSetProblemId=%s',
    problem.problemSetId, type_id, problem.id)
end

local function safe_relative_path(path)
  if type(path) ~= 'string' or path == '' or path:sub(1, 1) == '/' or path:sub(1, 1) == '\\'
    or (vim.fn.has('win32') == 1 and path:match('^%a:'))
    or path:find('\\', 1, true) or path:find('[%z\1-\31]') then
    return false
  end
  for segment in path:gmatch('[^/]+') do
    if segment == '.' or segment == '..' then
      return false
    end
    -- Windows aliases trailing dots/spaces, reserves device names such as
    -- CON and NUL, and lets colons address NTFS alternate data streams.
    if vim.fn.has('win32') == 1 and segment:find(':', 1, true) then
      return false
    end
    if vim.fn.has('win32') == 1 then
      local base = segment:gsub('[%. ]+$', ''):match('^([^%.]+)') or segment
      base = base:upper()
      if segment:match('[%. ]$') or WINDOWS_DEVICES[base] or base:match('^COM[1-9]$') or base:match('^LPT[1-9]$') then
        return false
      end
    end
  end
  return true
end

local function inside_workspace(dir, path)
  local function canonical(path)
    local resolved = vim.fn.resolve(path):gsub('\\', '/')
    local trimmed = resolved:gsub('/+$', '')
    return trimmed == '' and '/' or trimmed
  end
  local root = canonical(dir)
  local target = canonical(path)
  if vim.fn.has('win32') == 1 then
    root, target = root:lower(), target:lower()
  end
  if root == '/' then
    return target:sub(1, 1) == '/'
  end
  return target:sub(1, #root + 1) == root .. '/'
end
M.inside_workspace = inside_workspace

function M.prepare_build_dir(dir)
  local path = dir .. '/.pintia-build'
  if not inside_workspace(dir, path) then
    return nil, 'refusing build path outside workspace'
  end
  local stat = vim.uv.fs_lstat(path)
  if stat and stat.type ~= 'directory' then
    return nil, 'refusing non-directory build path'
  end
  if not stat then
    vim.fn.mkdir(path, 'p')
    stat = vim.uv.fs_lstat(path)
  end
  if not stat or stat.type ~= 'directory' or not inside_workspace(dir, path) then
    return nil, 'cannot safely create build directory'
  end
  local function contains_link(root)
    local scanner, err = vim.uv.fs_scandir(root)
    if not scanner then
      return true, err
    end
    while true do
      local name = vim.uv.fs_scandir_next(scanner)
      if not name then
        break
      end
      local child = root .. '/' .. name
      local child_stat = vim.uv.fs_lstat(child)
      if not child_stat then
        return true, 'cannot inspect build entry: ' .. child
      end
      if child_stat.type == 'link' then
        return true, 'refusing symbolic link in build directory: ' .. child
      end
      if child_stat.type == 'directory' then
        local found, link_err = contains_link(child)
        if found then
          return true, link_err
        end
      end
    end
    return false
  end
  local linked, link_err = contains_link(path)
  if linked then
    return nil, link_err or 'refusing symbolic link in build directory'
  end
  return path
end

local function path_exists(path)
  return vim.uv.fs_lstat(path) ~= nil
end

local function safe_workspace_dir(dir)
  local root = vim.fn.fnamemodify(config.get().workdir, ':p'):gsub('\\', '/'):gsub('/+$', '')
  local target = vim.fn.fnamemodify(dir, ':p'):gsub('\\', '/'):gsub('/+$', '')
  local compare_root, compare_target = root, target
  if vim.fn.has('win32') == 1 then
    compare_root, compare_target = root:lower(), target:lower()
  end
  if compare_target:sub(1, #compare_root + 1) ~= compare_root .. '/' then
    return false, 'refusing workspace directory outside workdir'
  end
  local current = root
  for segment in target:sub(#root + 2):gmatch('[^/]+') do
    current = current .. '/' .. segment
    local stat = vim.uv.fs_lstat(current)
    if stat and stat.type == 'link' then
      return false, 'refusing symbolic link in workspace path: ' .. current
    end
    if stat and stat.type ~= 'directory' then
      return false, 'refusing non-directory workspace path: ' .. current
    end
  end
  return true
end

local function symlink_in_workspace_path(root, path)
  local root_path = vim.fn.fnamemodify(root, ':p'):gsub('\\', '/'):gsub('/+$', '')
  local target = vim.fn.fnamemodify(path, ':p'):gsub('\\', '/'):gsub('/+$', '')
  local compare_root, compare_target = root_path, target
  if vim.fn.has('win32') == 1 then
    compare_root, compare_target = root_path:lower(), target:lower()
  end
  if compare_target:sub(1, #compare_root + 1) ~= compare_root .. '/' then
    return true, path
  end
  local current = root_path
  for segment in target:sub(#root_path + 2):gmatch('[^/]+') do
    current = current .. '/' .. segment
    local stat = vim.uv.fs_lstat(current)
    if stat and stat.type == 'link' then
      return true, current
    end
  end
  return false
end

function M.write(dir, markdown, meta, samples, initial_files)
  local safe, safe_err = safe_workspace_dir(dir)
  if not safe then
    return false, safe_err
  end
  vim.fn.mkdir(dir, 'p')
  local samples_dir = dir .. '/samples'
  local paths = { dir .. '/statement.md', dir .. '/meta.json', samples_dir }
  for i = 1, #(samples or {}) do
    paths[#paths + 1] = string.format('%s/%d.in', samples_dir, i)
    paths[#paths + 1] = string.format('%s/%d.out', samples_dir, i)
  end
  for path, content in pairs(initial_files or {}) do
    if not safe_relative_path(path) then
      return false, 'refusing unsafe problem file path: ' .. tostring(path)
    end
    if type(content) ~= 'string' then
      return false, 'problem file content is not text: ' .. path
    end
    paths[#paths + 1] = dir .. '/' .. path
  end
  for _, path in ipairs(paths) do
    if path ~= samples_dir and not inside_workspace(dir, path) then
      return false, 'refusing workspace path outside root: ' .. path
    end
    local linked, link_path = symlink_in_workspace_path(dir, path)
    if linked then
      return false, 'refusing symbolic link in workspace path: ' .. link_path
    end
  end
  if not inside_workspace(dir, samples_dir) then
    return false, 'refusing workspace path outside root: ' .. samples_dir
  end
  vim.fn.mkdir(samples_dir, 'p')

  local statement_path = dir .. '/statement.md'
  local out = io.open(statement_path, 'w')
  if not out then
    return false, 'cannot write ' .. statement_path
  end
  out:write(markdown)
  out:close()

  local meta_path = dir .. '/meta.json'
  out = io.open(meta_path, 'w')
  if not out then
    return false, 'cannot write ' .. meta_path
  end
  out:write(vim.json.encode(meta))
  out:close()

  for i, sample in ipairs(samples or {}) do
    local input_path = string.format('%s/samples/%d.in', dir, i)
    if not path_exists(input_path) then
      local fin, ferr = io.open(input_path, 'w')
      if not fin then
        return false, 'cannot write ' .. input_path .. ': ' .. tostring(ferr)
      end
      fin:write(((sample.input or ''):gsub('\r\n', '\n')))
      fin:close()
    end

    local output_path = string.format('%s/samples/%d.out', dir, i)
    if not path_exists(output_path) then
      local fout, oerr = io.open(output_path, 'w')
      if not fout then
        return false, 'cannot write ' .. output_path .. ': ' .. tostring(oerr)
      end
      fout:write(((sample.output or ''):gsub('\r\n', '\n')))
      fout:close()
    end
  end

  for path, content in pairs(initial_files or {}) do
    local file_path = dir .. '/' .. path
    if not path_exists(file_path) then
      vim.fn.mkdir(vim.fn.fnamemodify(file_path, ':h'), 'p')
      if not inside_workspace(dir, file_path) then
        return false, 'refusing workspace path outside root: ' .. path
      end
      local file, err = io.open(file_path, 'w')
      if not file then
        return false, 'cannot write ' .. file_path .. ': ' .. tostring(err)
      end
      file:write(content)
      file:close()
    end
  end

  return true
end

--- Find meta.json walking up from `start` (a file or directory path).
function M.find(start)
  local path = start or vim.api.nvim_buf_get_name(0)
  if path == '' then
    path = vim.fn.getcwd()
  end
  path = vim.fn.fnamemodify(path, ':p')
  local dir = vim.fn.isdirectory(path) == 1 and path or vim.fn.fnamemodify(path, ':h')
  local meta_path = vim.fs.find('meta.json', { upward = true, path = dir, type = 'file' })[1]
  if not meta_path then
    return nil
  end
  local meta_stat = vim.uv.fs_lstat(meta_path)
  if not meta_stat or meta_stat.type == 'link' then
    return nil
  end
  local ok, meta = pcall(function()
    local fd = io.open(meta_path, 'r')
    local content = fd:read('*a')
    fd:close()
    return vim.json.decode(content)
  end)
  if not ok or type(meta) ~= 'table' or meta.psID == nil or meta.pID == nil then
    return nil
  end
  return { dir = vim.fn.fnamemodify(meta_path, ':h'), meta = meta, meta_path = meta_path }
end

function M.list()
  local paths = vim.fs.find(function(name)
    return name == 'meta.json'
  end, { path = config.get().workdir, type = 'file', limit = 10000 })
  local items = {}
  for _, path in ipairs(paths) do
    local ws = M.find(path)
    if ws then
      items[#items + 1] = ws
    end
  end
  table.sort(items, function(a, b)
    return tostring(a.meta.pulledAt or '') > tostring(b.meta.pulledAt or '')
  end)
  return items
end

function M.read_samples(ws_dir)
  local samples = {}
  local index_set = {}
  local sample_dir = ws_dir .. '/samples'
  local scanner = vim.uv.fs_scandir(sample_dir)
  if scanner then
    while true do
      local name, kind = vim.uv.fs_scandir_next(scanner)
      if not name then
        break
      end
      if kind == 'file' or kind == 'link' then
        local index = name:match('^(%d+)%.in$') or name:match('^(%d+)%.out$')
        if index then
          index_set[index] = true
        end
      end
    end
  end
  local indices = {}
  for token in pairs(index_set) do
    indices[#indices + 1] = { token = token, number = tonumber(token) }
  end
  table.sort(indices, function(a, b)
    return a.number == b.number and a.token < b.token or a.number < b.number
  end)
  local function read_sample(path)
    local stat = vim.uv.fs_lstat(path)
    if not stat or stat.type ~= 'file' or not inside_workspace(ws_dir, path) then
      return nil
    end
    local fd = io.open(path, 'r')
    if not fd then
      return nil
    end
    local content = fd:read('*a')
    fd:close()
    return content:gsub('\r\n', '\n')
  end
  for _, index in ipairs(indices) do
    local in_path = string.format('%s/%s.in', sample_dir, index.token)
    local out_path = string.format('%s/%s.out', sample_dir, index.token)
    local input = read_sample(in_path)
    local output = read_sample(out_path)
    samples[#samples + 1] = {
      input = input or '',
      output = output or '',
      name = string.format('样例 %s', index.token),
      missing_input = input == nil,
      missing_output = output == nil,
    }
  end
  return samples
end

--- Save modified buffers that belong to the workspace (plus an explicit extra
--- path) before an action reads files from disk. Runs in place: the window
--- layout, tab pages and focus are left exactly as they were, and autocmds are
--- skipped so a save hook can never rearrange the editor mid-action.
function M.save_modified(ws_dir, extra_path)
  local saved, failures = {}, {}
  local ws_root = ws_dir and (vim.fn.fnamemodify(ws_dir, ':p'):gsub('/+$', '')) or nil
  local ws_prefix = ws_root and (ws_root .. '/') or nil
  local target = extra_path and vim.fn.fnamemodify(extra_path, ':p') or nil

  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    if
      vim.api.nvim_buf_is_loaded(bufnr)
      and vim.bo[bufnr].modified
      and vim.bo[bufnr].buftype == ''
    then
      local name = vim.api.nvim_buf_get_name(bufnr)
      if name ~= '' then
        local path = vim.fn.fnamemodify(name, ':p')
        local relevant = (target ~= nil and path == target and inside_workspace(ws_dir, path))
          or (ws_prefix ~= nil and vim.startswith(path, ws_prefix) and inside_workspace(ws_dir, path))
        if relevant then
          if vim.bo[bufnr].readonly then
            failures[#failures + 1] = { path = path, error = 'buffer is read-only' }
          else
            local ok, err = pcall(vim.api.nvim_buf_call, bufnr, function()
              vim.cmd('silent noautocmd update')
            end)
            if ok and not vim.bo[bufnr].modified then
              saved[#saved + 1] = path
            else
              failures[#failures + 1] = { path = path, error = ok and 'buffer remains modified' or tostring(err) }
            end
          end
        end
      end
    end
  end
  return saved, failures
end

--- Pick the source file to build/submit: main.* first, else the only candidate.
function M.find_source(dir)
  local root = dir:gsub('/+$', '')
  local extensions = {
    'cpp', 'cc', 'cxx', 'c++', 'c', 'java', 'py', 'pyw', 'go', 'rs', 'js', 'mjs', 'cjs', 'kt', 'rb', 'sh',
    'lisp', 'cl', 'pas', 'hs', 'lua', 'cs', 'ml', 'php', 'pl', 'v', 'sv', 'sql',
  }
  local extension_order = {}
  for i, ext in ipairs(extensions) do
    extension_order[ext] = i
  end
  local candidates = {}
  for _, path in ipairs(vim.fs.find(function(name)
    local ext = name:match('%.([^%.]+)$')
    return ext and extension_order[ext:lower()] ~= nil
  end, { path = dir, type = 'file', limit = 10000 })) do
    local relative = path:sub(#root + 2):gsub('\\', '/')
    if not relative:match('^%.pintia%-build/') and inside_workspace(dir, path) then
      local ext = vim.fn.fnamemodify(path, ':e'):lower()
      candidates[#candidates + 1] = { path = path, extension_order = extension_order[ext] }
    end
  end
  table.sort(candidates, function(a, b)
    return a.extension_order == b.extension_order and a.path < b.path or a.extension_order < b.extension_order
  end)
  if #candidates == 0 then
    return nil
  end
  for _, item in ipairs(candidates) do
    local path = item.path
    if vim.fn.fnamemodify(path, ':t'):lower():match('^main%.') then
      return path
    end
  end
  for _, item in ipairs(candidates) do
    if vim.fn.fnamemodify(item.path, ':e'):lower() == 'java' then
      local fd = io.open(item.path, 'r')
      local source = fd and fd:read('*a') or ''
      if fd then fd:close() end
      if source:match('%f[%w_]static%s+void%s+main%s*%(') then
        return item.path
      end
    end
  end
  return #candidates == 1 and candidates[1].path or nil
end

--- Return regular source files for a compiler family, excluding generated
--- build output. Multi-file tasks often keep helpers beside the entry point.
function M.source_files(dir, language)
  local root = vim.fn.fnamemodify(dir, ':p'):gsub('/+$', '')
  local extension_families = {
    c = 'C', cpp = 'C++', cc = 'C++', cxx = 'C++', ['c++'] = 'C++', java = 'Java',
  }
  local files = {}
  for _, path in ipairs(vim.fs.find(function(name)
    local ext = name:match('%.([^%.]+)$')
    return ext and extension_families[ext:lower()] ~= nil
  end, { path = root, type = 'file', limit = 10000 })) do
    local relative = path:sub(#root + 2):gsub('\\', '/')
    local stat = vim.uv.fs_lstat(path)
    if stat and stat.type == 'file' and not relative:match('^%.pintia%-build/')
      and inside_workspace(root, path) then
      local ext = vim.fn.fnamemodify(path, ':e'):lower()
      local family = extension_families[ext]
      if family == language then
        files[#files + 1] = path
      end
    end
  end
  table.sort(files)
  return files
end

--- Fetch + pull a problem into its workspace. cb(err, { dir, markdown, meta }).
function M.pull(psID, pID, psName, cb)
  local statement = require('pintia.statement')

  api.problem(psID, pID, function(err, problem)
    if err then
      cb(err)
      return
    end
    local url = M.url_for(problem)
    local markdown = statement.render(problem, { psName = psName, url = url })
    local meta = M.meta_for(problem, psName, url)
    local dir = M.dir_for(psName or problem.problemSetId, problem)
    local multi = problem.problemConfig and problem.problemConfig.multipleFileProblemConfig
    local ok, werr = M.write(dir, markdown, meta, example_tests(problem), multi and multi.fileContents)
    if not ok then
      cb({ message = werr })
      return
    end
    cb(nil, { dir = dir, markdown = markdown, meta = meta, problem = problem })
  end)
end

return M
