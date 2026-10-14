--- Submit the current solution (or run it against custom test data) and
--- follow the verdict in a floating window.
local api = require('pintia.api')
local config = require('pintia.config')
local float = require('pintia.ui.float')
local history = require('pintia.history')
local workspace = require('pintia.workspace')

local M = {}

local function utf8_chars(text, max_chars)
  if vim.fn.strchars(text) <= max_chars then
    return text
  end
  return vim.fn.strcharpart(text, 0, max_chars)
end

local function buffer_content(path)
  -- Prefer the live buffer (unsaved edits included), fall back to disk.
  for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(bufnr)
    if name ~= '' and vim.fn.fnamemodify(name, ':p') == vim.fn.fnamemodify(path, ':p') then
      local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
      return table.concat(lines, '\n') .. '\n'
    end
  end
  local fd = io.open(path, 'r')
  if not fd then
    return nil
  end
  local content = fd:read('*a')
  fd:close()
  return content
end

--- Poll a submission until the verdict is final.
--- progress(result) fires on every change; cb(err, result) ends it.
function M.poll(submissionID, custom, progress, cb)
  local deadline = os.time() + config.get().judge_timeout
  local last_status = nil
  local retry_count = 0

  local function tick()
    api.result(submissionID, custom, function(err, data)
      if err then
        local code = tonumber(err.code)
        local retryable = err.error == 'Http.Curl' or code == 429 or (code and code >= 500 and code < 600)
        if retryable and os.time() <= deadline then
          retry_count = retry_count + 1
          local delay = math.min(config.get().poll_interval * (2 ^ math.min(retry_count - 1, 3)), 15000)
          vim.defer_fn(tick, delay)
        else
          cb(err)
        end
        return
      end
      retry_count = 0
      local status = api.status_of(data)
      if status ~= last_status then
        last_status = status
        if progress then
          progress(data)
        end
      end
      if not api.is_pending(data) then
        cb(nil, data)
        return
      end
      if os.time() > deadline then
        cb({ message = '等待判题超时（提交 ' .. tostring(submissionID) .. ' 仍在 ' .. (status or '?') .. '）' }, data)
        return
      end
      vim.defer_fn(tick, config.get().poll_interval)
    end)
  end

  tick()
end

--- Submit `path` for the problem described in the workspace's meta.json.
--- opts: { file_path, language?, custom_input? } — custom_input makes it a
--- server-side test run instead of a real submission.
function M.submit(opts, progress, cb)
  local ws = workspace.find(opts.file_path)
  if not ws then
    cb({ message = '未找到工作区（meta.json）：先用 :PintiaPull 拉题' })
    return
  end
  if ws.meta.type == 'MULTIPLE_FILE' then
    cb({ message = '多文件题暂不支持远程提交' })
    return
  end

  local file = opts.file_path or workspace.find_source(ws.dir)
  if not file then
    cb({ message = '工作区内没有源码文件' })
    return
  end
  if not workspace.inside_workspace(ws.dir, file) then
    cb({ message = '拒绝提交工作区之外的源码文件' })
    return
  end

  local language = opts.language or api.language_for(file, vim.bo.filetype, ws.meta.compiler, config.get().default_language)
  local compiler = api.compiler_of(language)
  if not compiler then
    cb({ message = '无法判断语言（' .. tostring(language) .. '），请检查扩展名或 :PintiaSetup' })
    return
  end

  local source = buffer_content(file)
  if not source then
    cb({ message = '读取源码失败：' .. file })
    return
  end

  api.ensure_exam(ws.meta.psID, function(err, exam)
    if err then
      cb(err)
      return
    end
    if not exam or not exam.id then
      cb({ message = '无法获取/创建题集的 exam' })
      return
    end

    local detail_field = (ws.meta.type == 'CODE_COMPLETION') and 'codeCompletionSubmissionDetail' or 'programmingSubmissionDetail'
    local detail = {
      problemId = '0',
      problemSetProblemId = ws.meta.pID,
    }
    detail[detail_field] = { compiler = compiler, program = source }
    local custom = opts.custom_input ~= nil
    if custom then
      detail.customTestData = { hasCustomTestData = true, content = opts.custom_input }
    end

    api.submit(exam.id, { problemType = ws.meta.type or 'PROGRAMMING', details = { detail } }, function(serr, submission)
      if serr then
        cb(serr)
        return
      end
      local sid = submission and submission.submissionId
      if not sid then
        cb({ message = '提交响应缺少 submissionId：' .. vim.inspect(submission) })
        return
      end
      history.record_submission(sid, { psID = ws.meta.psID, pID = ws.meta.pID, label = ws.meta.label }, ws.meta.title, custom)
      M.poll(sid, custom, progress, function(perr, result)
        cb(perr, vim.tbl_extend('force', result or {}, { submissionId = sid }))
      end)
    end)
  end)
end

--- Pretty-print a submission result: status, compile log, per-case feedback.
function M.format_result(result)
  if type(result) ~= 'table' or type(result.submission) ~= 'table' then
    return { '判题结果缺失或格式不正确' }
  end
  local lines = {}
  local function append_log(title, text)
    text = vim.trim(text or '')
    if text == '' then
      return
    end
    if title and title ~= '' then
      lines[#lines + 1] = title
    end
    local clipped = vim.fn.strchars(text) > 10000
    local parts = vim.split(utf8_chars(text, 10000), '\n', { plain = true })
    local shown = math.min(#parts, 100)
    for i = 1, shown do
      lines[#lines + 1] = '  ' .. parts[i]
    end
    if clipped or #parts > shown then
      lines[#lines + 1] = '  详细输出已截断（最多 100 行或 10000 字符）'
    end
  end
  local function combine_logs(first, second)
    first, second = first or '', second or ''
    return first .. (first ~= '' and second ~= '' and '\n' or '') .. second
  end
  local function time_ms(value)
    local number = tonumber(value)
    return number and tostring(math.floor(number * 1000 + 0.5)) or tostring(value or '?')
  end
  local function memory_kb(value)
    local number = tonumber(value)
    return number and string.format('%g', number / 1024) or tostring(value or '?')
  end
  local status = api.status_of(result)
  lines[#lines + 1] = string.format('状态: %s %s%s',
    api.verdict_short(status), api.verdict_name(status),
    (result.submission and result.submission.score) and (' · 得分 ' .. tostring(result.submission.score)) or '')

  local submission = result and result.submission or {}
  local total_metrics = {}
  if submission.time ~= nil then
    total_metrics[#total_metrics + 1] = '总耗时 ' .. time_ms(submission.time) .. ' ms'
  end
  if submission.memory ~= nil then
    total_metrics[#total_metrics + 1] = '峰值内存 ' .. memory_kb(submission.memory) .. ' KB'
  end
  if #total_metrics > 0 then
    lines[#lines + 1] = table.concat(total_metrics, ' · ')
  end
  local responses = type(submission.judgeResponseContents) == 'table' and submission.judgeResponseContents or {}
  local response = type(responses[1]) == 'table' and responses[1] or {}
  local jr = api.judge_content(result)
  if jr then
    local comp = type(jr.compilationResult) == 'table' and jr.compilationResult or nil
    if comp then
      lines[#lines + 1] = comp.success and '编译通过' or '编译失败:'
      append_log('', combine_logs(comp.log, comp.error))
    end
    local checker = type(jr.checkerCompilationResult) == 'table' and jr.checkerCompilationResult or nil
    if checker then
      local title = checker.success and '裁判程序编译信息:' or '裁判程序编译失败:'
      append_log(title, combine_logs(checker.log, checker.error))
    end
    local case_results = type(jr.testcaseJudgeResults) == 'table' and jr.testcaseJudgeResults or {}
    local cases = {}
    for key, value in pairs(case_results) do
      if type(value) == 'table' then
        cases[#cases + 1] = { key = key, label = tostring(key), number = tonumber(key) }
      end
    end
    table.sort(cases, function(a, b)
      if a.number and b.number then
        return a.number == b.number and a.label < b.label or a.number < b.number
      end
      return a.label < b.label
    end)
    for _, case in ipairs(cases) do
      local tc = case_results[case.key]
      local hint = type(submission.hints) == 'table' and submission.hints[case.key] or nil
      lines[#lines + 1] = string.format('  用例 %s%s  %s  %s ms  %s KB%s', case.label,
        hint and (' · ' .. tostring(hint)) or '', tostring(tc.result), time_ms(tc.time), memory_kb(tc.memory),
        tc.testcaseScore ~= nil and ('  ' .. tostring(tc.testcaseScore) .. '分') or '')
      if tc.result ~= 'ACCEPTED' and ((tonumber(tc.exitcode) or 0) ~= 0 or (tonumber(tc.termsig) or 0) ~= 0) then
        lines[#lines + 1] = string.format('    退出码: %s · 信号: %s', tostring(tc.exitcode or 0), tostring(tc.termsig or 0))
      end
      if tc.result ~= 'ACCEPTED' and type(tc.exceed) == 'string' and tc.exceed ~= '' and tc.exceed ~= 'UNKNOWN_TESTCASE_EXCEED' then
        lines[#lines + 1] = '    触发限制: ' .. tc.exceed
      end
      local fields = {
        { '错误提示', tc.error, true },
        { '检查器反馈', tc.checkerOutput, tc.showOutput ~= false },
        { '标准输出', tc.stdout, tc.showOutput ~= false },
        { '标准错误', tc.stderr, tc.showOutput ~= false },
      }
      local has_error = type(tc.error) == 'string' and tc.error ~= ''
      local has_checker_output = type(tc.checkerOutput) == 'string' and tc.checkerOutput ~= ''
      if tc.result ~= 'ACCEPTED' or has_error or has_checker_output then
        for _, field in ipairs(fields) do
          local value = field[3] and type(field[2]) == 'string' and vim.trim(field[2]) or ''
          if value ~= '' then
            local locally_truncated = vim.fn.strchars(value) > 1000
            value = utf8_chars(value, 1000)
            lines[#lines + 1] = '    ' .. field[1] .. ': ' .. value:gsub('\n', '\n      ')
            if locally_truncated then
              lines[#lines + 1] = '    ' .. field[1] .. '已截断（仅显示前 1000 字符）'
            end
          end
        end
        if tc.stdoutTruncated then
          lines[#lines + 1] = '    标准输出已截断'
        end
        if tc.stderrTruncated then
          lines[#lines + 1] = '    标准错误已截断'
        end
      end
    end
  end
  local multiple_file = response.multipleFileJudgeResponseContent
  if type(multiple_file) == 'table' then
    for _, field in ipairs({ { '评测信息', multiple_file.info }, { '标准错误', multiple_file.stderr }, { '标准输出', multiple_file.stdout } }) do
      local value = type(field[2]) == 'string' and vim.trim(field[2]) or ''
      if value ~= '' then
        local clipped = vim.fn.strchars(value) > 2000
        value = utf8_chars(value, 2000)
        lines[#lines + 1] = field[1] .. ': ' .. value:gsub('\n', '\n  ')
        if clipped then
          lines[#lines + 1] = field[1] .. '已截断（仅显示前 2000 字符）'
        end
      end
    end
  end
  local cause = type(submission.cause) == 'string' and vim.trim(submission.cause) or ''
  if cause ~= '' then
    local clipped = vim.fn.strchars(cause) > 2000
    cause = utf8_chars(cause, 2000)
    lines[#lines + 1] = '判题说明: ' .. cause:gsub('\n', '\n  ')
    if clipped then
      lines[#lines + 1] = '判题说明已截断（仅显示前 2000 字符）'
    end
  end
  -- Some Pintia response variants put feedback on the outer judge response.
  local response_status = response.status
  if response_status and response_status ~= status then
    lines[#lines + 1] = '判题状态: ' .. api.verdict_name(response_status)
  end
  local max_lines, max_bytes = 1000, 50000
  local shown, bytes = {}, 0
  for _, line in ipairs(lines) do
    for _, part in ipairs(vim.split(line, '\n', { plain = true, trimempty = false })) do
      if #shown >= max_lines or bytes + #part + 1 > max_bytes then
        shown[#shown + 1] = '… 后续判题信息已省略（最多 1000 行或 50000 字节）'
        return shown
      end
      shown[#shown + 1] = part
      bytes = bytes + #part + 1
    end
  end
  return shown
end

local function is_auth_error(err)
  return err ~= nil and (err.code == 401 or (err.message or ''):find('401') ~= nil)
end

--- High level command body: float window with progress, judge detail at the end.
--- mode = 'submit' | 'test'; test_input is required for 'test'.
function M.run(file_path, mode, test_input, retried)
  local file = file_path
  if file == nil or file == '' then
    local ws = workspace.find(vim.api.nvim_buf_get_name(0)) or workspace.find(vim.fn.getcwd())
    if ws then
      file = workspace.find_source(ws.dir)
    end
    file = file or vim.api.nvim_buf_get_name(0)
  end
  if file == '' or vim.fn.filereadable(file) == 0 then
    vim.notify('pintia: 当前 buffer 不是文件，或工作区里没有源码', vim.log.levels.WARN)
    return
  end

  local ws = workspace.find(file)
  if not ws then
    vim.notify('pintia: 当前文件不在题目工作区中，请先用 :PintiaPull 拉取题目', vim.log.levels.WARN)
    return
  end
  if ws.meta.type == 'MULTIPLE_FILE' then
    vim.notify('pintia: 多文件题暂不支持远程提交', vim.log.levels.WARN)
    return
  end
  if not workspace.inside_workspace(ws.dir, file) then
    vim.notify('pintia: 拒绝提交工作区之外的源码文件', vim.log.levels.ERROR)
    return
  end
  local title = ws.meta.title or vim.fn.fnamemodify(file, ':t')
  local short = vim.fn.fnamemodify(file, ':t')

  -- Persist pending edits before submitting; the write is in-place.
  local saved, save_failures = workspace.save_modified(ws.dir, file)
  if #save_failures > 0 then
    vim.notify('pintia: 有工作区文件无法保存，请修复后再提交：'
      .. vim.fn.fnamemodify(save_failures[1].path, ':t') .. ' (' .. save_failures[1].error .. ')', vim.log.levels.ERROR)
    return
  end

  local verb = mode == 'test' and '测试' or '提交'
  local win = float.open({
    title = verb .. ' · ' .. short,
    width = 84,
    height = 16,
    lines = { verb .. ' ' .. short .. ' → ' .. title, '', '  等待评测机…' },
    follow = true,
  })

  local log = { verb .. ' ' .. short .. ' → ' .. title }
  if #saved > 0 then
    log[#log + 1] = '已保存到磁盘'
  end
  log[#log + 1] = ''

  M.submit({ file_path = file, custom_input = mode == 'test' and (test_input or '') or nil }, function(poll_data)
    local status = api.status_of(poll_data)
    log[#log] = string.format('  %s %s', api.verdict_short(status), api.verdict_name(status))
    win.set(log)
  end, function(err, result)
    if is_auth_error(err) and not retried then
      log[#log] = '  需要登录…'
      win.set(log)
      local started = require('pintia').try_auto_relogin(function(ok)
        if ok then
          win.close()
          local sid = result and result.submissionId
          if sid then
            require('pintia').watch(sid, mode == 'test')
          else
            M.run(file, mode, test_input, true)
          end
        else
          log[#log + 1] = '  自动登录失败，请 :PintiaLogin 后重试'
          win.set(log)
        end
      end)
      if started then
        log[#log] = '  登录态失效，正在自动重新登录（需要完成验证码）…'
      else
        log[#log] = '  登录态失效，请 :PintiaLogin'
      end
      win.set(log)
      return
    end
    if err and not result then
      log[#log] = '  ✗ ' .. (err.message or err.error or '失败')
      win.set(log)
      vim.notify('pintia: ' .. (err.message or '失败'), vim.log.levels.ERROR)
      return
    end
    if err then
      log[#log] = '  ✗ ' .. (err.message or err.error or '失败')
      win.set(log)
    end
    if not result then
      return
    end

    local status = api.status_of(result)
    history.set_last_verdict(result.submissionId, api.verdict_short(status), api.verdict_name(status))
    history.set_submission_verdict(result.submissionId, api.verdict_short(status), api.verdict_name(status))
    for _, line in ipairs(M.format_result(result)) do
      log[#log + 1] = line
    end
    win.set(log)
    vim.notify(string.format('pintia: %s %s %s', verb, api.verdict_short(status), api.verdict_name(status)),
      status == 'ACCEPTED' and vim.log.levels.INFO or vim.log.levels.WARN)
  end)
end

return M
