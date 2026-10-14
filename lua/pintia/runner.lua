--- Local runner: compile the solution and run it against samples / judge data.
local M = {}
local workspace = require('pintia.workspace')

local specs = {
  C = { compile = { 'gcc', '-O2', '-o', '{build}/program', '{files}' }, run = { '{build}/program' } },
  ['C (clang)'] = { compile = { 'clang', '-O2', '-o', '{build}/program', '{files}' }, run = { '{build}/program' } },
  ['C++'] = { compile = { 'g++', '-O2', '-o', '{build}/program', '{files}' }, run = { '{build}/program' } },
  ['C++ (clang++)'] = { compile = { 'clang++', '-O2', '-o', '{build}/program', '{files}' }, run = { '{build}/program' } },
  Java = { compile = { 'javac', '-encoding', 'UTF-8', '-d', '{build}', '{files}' }, run = { 'java', '-cp', '{build}', '{class}' } },
  ['Python 2'] = { run = { 'python2', '{file}' } },
  Python = { run = { 'python3', '{file}' } },
  Ruby = { run = { 'ruby', '{file}' } },
  Bash = { run = { 'bash', '{file}' } },
  CommonLisp = { run = { 'sbcl', '--script', '{file}' } },
  Pascal = { compile = { 'fpc', '-o{build}/program', '{file}' }, run = { '{build}/program' } },
  Haskell = { compile = { 'ghc', '-outputdir', '{build}', '-o', '{build}/program', '{file}' }, run = { '{build}/program' } },
  Lua = { run = { 'lua', '{file}' } },
  ['C#'] = { compile = { 'mcs', '-out:{build}/program.exe', '{file}' }, run = { 'mono', '{build}/program.exe' } },
  JavaScript = { run = { 'node', '{file}' } },
  OCaml = { compile = { 'ocamlc', '-o', '{build}/program', '{file}' }, run = { '{build}/program' } },
  PHP = { run = { 'php', '{file}' } },
  Perl = { run = { 'perl', '{file}' } },
  Kotlin = { compile = { 'kotlinc', '{file}', '-include-runtime', '-d', '{build}/program.jar' }, run = { 'java', '-jar', '{build}/program.jar' } },
  Rust = { compile = { 'rustc', '-O', '-o', '{build}/program', '{file}' }, run = { '{build}/program' } },
  Go = { run = { 'go', 'run', '{file}' } },
}

--- Map a file name / filetype to a judge language name.
function M.language_of(path, filetype)
  local ext = vim.fn.fnamemodify(path, ':e'):lower()
  local by_ext = {
    c = 'C', cpp = 'C++', cc = 'C++', cxx = 'C++', ['c++'] = 'C++', java = 'Java',
    py = 'Python', pyw = 'Python', php = 'PHP', go = 'Go', rb = 'Ruby', sh = 'Bash',
    lisp = 'CommonLisp', cl = 'CommonLisp', pas = 'Pascal', hs = 'Haskell',
    lua = 'Lua', cs = 'C#', js = 'JavaScript', pl = 'Perl', kt = 'Kotlin',
    rs = 'Rust', ml = 'OCaml', mjs = 'JavaScript', cjs = 'JavaScript',
  }
  if by_ext[ext] then
    return by_ext[ext]
  end
  local by_ft = {
    c = 'C', cpp = 'C++', java = 'Java', python = 'Python', php = 'PHP', go = 'Go',
    ruby = 'Ruby', sh = 'Bash', lisp = 'CommonLisp', pascal = 'Pascal',
    haskell = 'Haskell', lua = 'Lua', cs = 'C#', javascript = 'JavaScript',
    perl = 'Perl', kotlin = 'Kotlin', rust = 'Rust', ocaml = 'OCaml',
  }
  return filetype and by_ft[filetype] or nil
end

local function expand(argv, ctx)
  local out = {}
  for _, part in ipairs(argv) do
    if part == '{files}' then
      vim.list_extend(out, ctx.files or { ctx.file })
    else
      out[#out + 1] = (part:gsub('{(%w+)}', function(key)
        return ctx[key] or ''
      end))
    end
  end
  return out
end

local function java_class_name(file)
  local class = vim.fn.fnamemodify(file, ':t:r')
  local fd = io.open(file, 'r')
  if not fd then
    return class
  end
  local source = fd:read('*a')
  fd:close()
  local package = source:match('^%s*package%s+([%w_%.]+)%s*;')
    or source:match('[\r\n]%s*package%s+([%w_%.]+)%s*;')
  return package and package .. '.' .. class or class
end

function M.spec_for(language, file, build_dir, source_files)
  local spec = specs[language]
  if not spec then
    return nil
  end
  local ctx = {
    file = file,
    build = build_dir,
    class = language == 'Java' and java_class_name(file) or vim.fn.fnamemodify(file, ':t:r'),
    files = source_files and #source_files > 0 and source_files or { file },
  }
  return {
    compile = spec.compile and expand(spec.compile, ctx) or nil,
    run = expand(spec.run, ctx),
  }
end

local function normalize(text)
  text = (text or ''):gsub('\r\n', '\n')
  local lines = {}
  for line in (text .. '\n'):gmatch('(.-)\n') do
    lines[#lines + 1] = (line:gsub('%s+$', ''))
  end
  while #lines > 0 and lines[#lines] == '' do
    table.remove(lines)
  end
  return table.concat(lines, '\n')
end
M.normalize = normalize

local current = { handle = nil, cancelled = false, running = false }

local function spawn(argv, opts, callback)
  local stdout, stderr = {}, {}
  local stdout_bytes, stderr_bytes = 0, 0
  local stdout_truncated, stderr_truncated = false, false
  local limit = 1024 * 1024
  local function capture(chunks, data, count, truncated)
    if not data then
      return count, truncated
    end
    local remaining = limit - count
    if remaining > 0 then
      local part = data:sub(1, remaining)
      chunks[#chunks + 1] = part
      count = count + #part
    end
    if #data > math.max(remaining, 0) then
      truncated = true
    end
    return count, truncated
  end
  opts.stdout = function(_, data)
    stdout_bytes, stdout_truncated = capture(stdout, data, stdout_bytes, stdout_truncated)
  end
  opts.stderr = function(_, data)
    stderr_bytes, stderr_truncated = capture(stderr, data, stderr_bytes, stderr_truncated)
  end
  local ok, handle = pcall(vim.system, argv, opts, function(result)
    -- Test doubles may return the complete fields directly without invoking
    -- the streaming callbacks; real vim.system uses the callbacks instead.
    if #stdout == 0 and type(result.stdout) == 'string' then
      stdout_bytes, stdout_truncated = capture(stdout, result.stdout, stdout_bytes, stdout_truncated)
    end
    if #stderr == 0 and type(result.stderr) == 'string' then
      stderr_bytes, stderr_truncated = capture(stderr, result.stderr, stderr_bytes, stderr_truncated)
    end
    result.stdout = table.concat(stdout)
    result.stderr = table.concat(stderr)
    result.output_truncated = stdout_truncated or stderr_truncated
    callback(result)
  end)
  if not ok then
    return nil, tostring(handle)
  end
  return handle
end

function M.cancel()
  if not current.running then
    return false
  end
  current.cancelled = true
  if current.handle then
    pcall(function() current.handle:kill(15) end)
  end
  return true
end

-- ---------------------------------------------------------------------------

--- Run every test case sequentially.
--- opts: { ws_dir, file_path (or content), language, tests, time_limit }
--- callbacks: on_start(n_total), on_result(index, result), on_done(results, compile_output)
function M.run(opts, callbacks)
  callbacks = callbacks or {}
  if current.running then
    if callbacks.on_done then
      callbacks.on_done({}, '已有一组本地测试正在运行；请等待完成或先执行 :PintiaCancelTest')
    end
    return false
  end

  local build_dir, build_err = workspace.prepare_build_dir(opts.ws_dir)
  if not build_dir then
    if callbacks.on_done then
      callbacks.on_done({}, '无法安全使用本地构建目录: ' .. tostring(build_err))
    end
    return false
  end

  local source_files = opts.source_files
  if source_files then
    for _, path in ipairs(source_files) do
      local stat = vim.uv.fs_lstat(path)
      if not workspace.inside_workspace(opts.ws_dir, path) or not stat or stat.type ~= 'file' then
        if callbacks.on_done then
          callbacks.on_done({}, '拒绝编译工作区之外或非普通文件: ' .. tostring(path))
        end
        return false
      end
    end
  end
  local spec = M.spec_for(opts.language, opts.file_path, build_dir, source_files)
  if not spec then
    if callbacks.on_done then
      callbacks.on_done({}, 'unsupported language: ' .. tostring(opts.language))
    end
    return false
  end

  local required = {}
  if spec.compile then
    required[#required + 1] = spec.compile[1]
  end
  local run_command = spec.run[1]
  if run_command and run_command:sub(1, #build_dir) ~= build_dir then
    required[#required + 1] = run_command
  end
  for _, command in ipairs(required) do
    if vim.fn.executable(command) ~= 1 then
      if callbacks.on_done then
        callbacks.on_done({}, '缺少本地工具: ' .. command)
      end
      return false
    end
  end

  current.cancelled = false
  current.running = true
  local results = {}

  local function finish(compile_output)
    local cancelled = current.cancelled
    current.handle = nil
    current.running = false
    if callbacks.on_done then
      callbacks.on_done(results, compile_output, cancelled)
    end
  end

  local function run_tests()
    local timeout_ms = math.max((opts.time_limit or 1) * 1000 + 1000, 5000)
    local index = 0

    local function next_case()
      if current.cancelled then
        finish(nil)
        return
      end
      index = index + 1
      local test = opts.tests[index]
      if not test then
        finish(nil)
        return
      end

      local started = vim.uv.hrtime()
      local handle, spawn_err = spawn(spec.run, { cwd = opts.ws_dir, stdin = test.input or '', text = true, timeout = timeout_ms }, function(result)
        vim.schedule(function()
          if current.cancelled then
            finish(nil)
            return
          end
          local elapsed_ms = math.floor((vim.uv.hrtime() - started) / 1e6)
          local entry = {
            index = index,
            name = test.name or ('#' .. index),
            pass = false,
            elapsed_ms = elapsed_ms,
            output_truncated = result.output_truncated,
          }
          if result.code == 124 then
            entry.error = string.format('运行超时（%.2f 秒）', timeout_ms / 1000)
          elseif result.code ~= 0 then
            entry.error = string.format('exit %d%s', result.code, result.stderr ~= '' and (': ' .. vim.trim((result.stderr or ''):sub(1, 300))) or '')
          else
            local actual = normalize(result.stdout)
            local expected = normalize(test.output)
            entry.pass = actual == expected
            entry.actual = actual
            entry.expected = expected
            if not entry.pass then
              local actual_lines = vim.split(actual, '\n', { plain = true, trimempty = false })
              local expected_lines = vim.split(expected, '\n', { plain = true, trimempty = false })
              for line = 1, math.max(#actual_lines, #expected_lines) do
                if actual_lines[line] ~= expected_lines[line] then
                  entry.diff_line = line
                  entry.actual_line = actual_lines[line] or '<文件结束>'
                  entry.expected_line = expected_lines[line] or '<文件结束>'
                  break
                end
              end
            end
          end
          results[#results + 1] = entry
          if callbacks.on_result then
            callbacks.on_result(index, entry)
          end
          next_case()
        end)
      end)
      if not handle then
        local entry = { index = index, name = test.name or ('#' .. index), pass = false, error = '启动失败: ' .. spawn_err }
        results[#results + 1] = entry
        if callbacks.on_result then
          callbacks.on_result(index, entry)
        end
        next_case()
        return
      end
      current.handle = handle
    end

    next_case()
  end

  if spec.compile then
    if callbacks.on_compile then
      callbacks.on_compile()
    end
    local handle, spawn_err = spawn(spec.compile, { cwd = opts.ws_dir, text = true, timeout = 60000 }, function(result)
      vim.schedule(function()
        if current.cancelled then
          finish(nil)
          return
        end
        if result.code == 124 then
          finish('编译超时（60 秒）')
          return
        end
        if result.code ~= 0 then
          local output = vim.trim((result.stderr or '') .. (result.stdout or ''))
          finish(output .. (result.output_truncated and '\n[编译输出已截断]' or ''))
          return
        end
        run_tests()
      end)
    end)
    if not handle then
      finish('启动失败: ' .. spawn_err)
      return false
    end
    current.handle = handle
  else
    run_tests()
  end
  return true
end

return M
