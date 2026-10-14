-- Lightweight regression checks; run with:
-- nvim --headless -u NONE -l tests/qa.lua
local qa_data = vim.fn.tempname()
vim.fn.mkdir(qa_data, 'p')
vim.env.XDG_DATA_HOME = qa_data
vim.opt.rtp:prepend(vim.fn.getcwd())
vim.cmd('runtime plugin/pintia.lua')
assert(vim.fn.exists(':Pintia') == 2, 'the installed plugin file should expose the main command')
assert(vim.fn.exists(':PintiaSearch') == 2 and vim.fn.exists(':PintiaRefreshSearch') == 2,
  'cross-set search commands should be registered')

local submit = require('pintia.submit')
local api = require('pintia.api')
local original_api_request = api.request
local config = require('pintia.config')
local favorites = require('pintia.favorites')
local history = require('pintia.history')
local storage = require('pintia.storage')
local float = require('pintia.ui.float')
local picker = require('pintia.ui.picker')
local workspace = require('pintia.workspace')
local statement = require('pintia.statement')
local runner = require('pintia.runner')

do
  local search_index = require('pintia.search_index')
  local original_load_session = api.load_session
  api.load_session = function() return { id = 'qa-account-a', cookie = 'PTASession=qa-a' } end
  local entry = search_index.problem_entry({ id = 42, label = 'A1', title = 'Two Sum', score = '10', type = 'PROGRAMMING' },
    { id = 'set-a', name = '公开练习' })
  assert(entry.psID == 'set-a' and entry.pID == '42' and entry.score == 10)
  assert(search_index.save({ entry }))
  local loaded = search_index.load()
  assert(loaded and #loaded.entries == 1 and search_index.items(loaded)[1].label:find('Two Sum', 1, true))
  local path_a = search_index.path()
  api.load_session = function() return { id = 'qa-account-b', cookie = 'PTASession=qa-b' } end
  assert(search_index.path() ~= path_a and search_index.load() == nil,
    'search index files must be isolated between accounts')
  api.load_session = original_load_session
end

do
  local plugin = require('pintia.init')
  local search_index = require('pintia.search_index')
  local old_defer_fn = vim.defer_fn
  vim.defer_fn = function(callback) callback() end
  local old = { load_session = api.load_session, problem_sets = api.problem_sets,
    my_problem_sets = api.my_problem_sets, problem_summaries = api.problem_summaries, problem_list = api.problem_list }
  api.load_session = function() return { id = 'qa-refresh-account', cookie = 'PTASession=qa-refresh' } end
  api.problem_sets = function(cb) cb(nil, { { id = 'shared-set', name = '公开' }, { id = 'public-set', name = '公开题集' } }) end
  api.my_problem_sets = function(cb) cb(nil, { { id = 'shared-set', name = '加入的' }, { id = 'private-set', name = '我的题集' } }) end
  api.problem_summaries = function(id, cb) cb(nil, { PROGRAMMING = { total = 1 } }) end
  api.problem_list = function(id, page, limit, cb, kind)
    cb(nil, page == 0 and { { id = 'problem-' .. id, title = '题目 ' .. id, label = 'A', type = kind } } or {})
  end
  plugin.refresh_search(false)
  local refreshed = search_index.load()
  local set_ids = {}
  for _, entry in ipairs(refreshed.entries) do set_ids[entry.psID] = (set_ids[entry.psID] or 0) + 1 end
  assert(set_ids['public-set'] == 1 and set_ids['private-set'] == 1 and set_ids['shared-set'] == 1,
    'search refresh should merge and deduplicate public and personal sets')
  api.problem_sets = function(cb) cb({ message = 'offline' }) end
  api.my_problem_sets = function(cb) cb(nil, { { id = 'private-set', name = '我的题集' } }) end
  api.problem_summaries = function(id, cb) cb(nil, {}) end
  plugin.refresh_search(false)
  local partial = assert(search_index.load())
  local kept_public = false
  for _, entry in ipairs(partial.entries) do kept_public = kept_public or entry.psID == 'public-set' end
  assert(kept_public, 'failure to list public sets should preserve the old public index')
  local old_select, search_picker = picker.select, nil
  local cached_problem_sets = api.problem_sets
  api.problem_sets = function() error('offline search should not request problem sets') end
  picker.select = function(opts) search_picker = opts end
  plugin.search()
  api.problem_sets = cached_problem_sets
  assert(search_picker and #search_picker.items == #partial.entries,
    'search should open the saved index without making API requests')
  picker.select = old_select
  api.load_session, api.problem_sets, api.my_problem_sets = old.load_session, old.problem_sets, old.my_problem_sets
  api.problem_summaries, api.problem_list = old.problem_summaries, old.problem_list
  vim.defer_fn = old_defer_fn
end

assert(api._url_decode('ticket%2Bpart%2F1') == 'ticket+part/1', 'captcha query decoding must preserve encoded plus signs')
assert(api._url_decode('rand+space') == 'rand space', 'form-style query decoding must convert plus to space')
assert(api.language_of('answer.cxx') == 'C++ (g++)' and api.language_of('answer.pyw') == 'Python (python3)',
  'common C++ and Python source extensions should map to their language')
assert(api.language_of('answer.mjs') == 'JavaScript (node)' and runner.language_of('answer.c++') == 'C++',
  'Node module and C++ source extensions should be recognized consistently')
assert(api.is_pending({ queued = '0', submission = { status = 'ACCEPTED' } })
  and not api.is_pending({ queued = '-1', submission = { status = 'ACCEPTED' } })
  and api.is_pending('malformed'), 'judge polling should tolerate numeric-string and malformed status fields')
assert(api.language_of('answer.cs') == 'C# (mcs/mono)' and api.language_for('answer.cs', nil, 'MCS') == 'C# (mcs/mono)',
  'C# should display the local Mono toolchain selected by the Pintia MCS compiler')
assert(api.compiler_of('C# (dotnet)') == 'MCS', 'older C# preference names should remain compatible')
assert(statement.html_to_markdown('<img src="~/image.jpg">') == '![](https://images.ptausercontent.com/image.jpg)',
  'Pintia image paths must use the image CDN')
assert(statement.html_to_markdown('![](~/image.jpg)') == '![](https://images.ptausercontent.com/image.jpg)',
  'Pintia Markdown image paths must use the image CDN')
assert(statement.html_to_markdown('<img src="//cdn.example/image.png">') == '![](https://cdn.example/image.png)',
  'protocol-relative media URLs must remain valid')
assert(statement.html_to_markdown('<a href="javascript:alert(1)">unsafe link</a>') == 'unsafe link',
  'HTML links with executable URL schemes must be rendered as plain text')
assert(statement.html_to_markdown('[unsafe](data:text/html,hello)') == 'unsafe',
  'Markdown links with non-web executable schemes must be removed')
assert(statement.html_to_markdown('<a href="https://example.com">safe link</a>') == '[safe link](https://example.com)',
  'ordinary HTTPS links must remain clickable')
local code_markup = statement.html_to_markdown('```cpp\n#include <iostream>\nif (a < b) return 1;\n![](~/literal.png)\n```')
assert(code_markup:find('#include <iostream>', 1, true) and code_markup:find('if (a < b)', 1, true)
  and code_markup:find('![](~/literal.png)', 1, true), 'Markdown code blocks must not be rewritten as HTML or media')
local pre_markup = statement.html_to_markdown('<pre><span>#include &lt;vector&gt;</span>\nif (x &lt; 2) return 0;</pre>')
assert(pre_markup:find('#include <vector>', 1, true) and pre_markup:find('if (x < 2)', 1, true),
  'HTML pre blocks must preserve C++ angle brackets after conversion')
local pre_literal = statement.html_to_markdown('<pre>![](~/literal.png)</pre>')
assert(pre_literal:find('![](~/literal.png)', 1, true) and not pre_literal:find('images.ptausercontent', 1, true),
  'HTML pre blocks must not reinterpret code text as an image')
assert(statement.html_to_markdown('<code>vector&lt;int&gt;</code>') == '`vector<int>`', 'inline code must preserve angle brackets')
assert(statement.html_to_markdown('<code>![](~/literal.png)</code>') == '`![](~/literal.png)`',
  'inline code must not reinterpret Markdown image text')
local atomic_path = qa_data .. '/atomic.json'
assert(storage.write_private_json(atomic_path, { stable = true }))
local cyclic = {}; cyclic.self = cyclic
assert(not storage.write_private_json(atomic_path, cyclic), 'unencodable data should fail without replacing existing state')
local stable_fd = assert(io.open(atomic_path, 'r'))
local stable_data = vim.json.decode(stable_fd:read('*a'))
stable_fd:close()
assert(stable_data.stable == true and vim.fn.getfperm(atomic_path) == 'rw-------',
  'failed atomic saves should preserve the last complete private file')
local multi_statement = statement.render({ problemSetId = 'set-1', id = 'multi-1', type = 'MULTIPLE_FILE', title = 'Multi', score = 100,
  problemConfig = { multipleFileProblemConfig = { memoryLimit = 65536, timeLimit = 0 } } })
assert(multi_statement:find('内存 65536KB', 1, true) and not multi_statement:find('时限', 1, true),
  'multi-file memory should be shown without a misleading zero time limit')
local time_statement = statement.render({ problemSetId = 'set-1', id = 'p-1', type = 'PROGRAMMING', title = 'Timed', score = 1,
  problemConfig = { programmingProblemConfig = { timeLimit = 400, memoryLimit = 65536 } } })
assert(time_statement:find('时限 0.4s', 1, true), 'Pintia time limits are milliseconds and should render as seconds')
do
  local meta = workspace.meta_for({ problemSetId = 'set-1', id = 'multi-1', type = 'MULTIPLE_FILE',
    problemConfig = { multipleFileProblemConfig = {
      cpuCount = 1, template = 'GENERAL', compiles = { 'GXX' }, tools = { 'MAKE' },
      files = { { path = 'in01.txt', directory = false }, { path = 'src/', directory = true } },
      fileContents = { ['main.cpp'] = '' },
    } },
  })
  assert(meta.multipleFile.tools[1] == 'MAKE' and meta.multipleFile.files[1].path == 'in01.txt'
    and meta.multipleFile.compiles[1] == 'GXX' and meta.multipleFile.fileContents == nil,
    'multi-file workspace metadata should preserve build requirements without duplicating file contents')
end

local function contains(lines, expected)
  for _, line in ipairs(lines) do
    if line:find(expected, 1, true) then
      return true
    end
  end
  return false
end

assert(submit.format_result(nil)[1] == '判题结果缺失或格式不正确',
  'missing submission payloads should render a useful message instead of raising an exception')
do
  local malformed_judge_ok, malformed_judge_lines = pcall(submit.format_result, { submission = {
    status = 'RUNTIME_ERROR', judgeResponseContents = { 'bad item', { programmingJudgeResponseContent = {
      compilationResult = 'bad compilation record', testcaseJudgeResults = { ['0'] = false },
    } } },
  } })
  assert(malformed_judge_ok and contains(malformed_judge_lines, 'RE 运行时错误'),
    'malformed judge detail variants should not crash result rendering')
  assert(api.verdict_short({}) == '?' and api.verdict_name({}) == '未知'
    and api.status_of({ submission = { status = {} } }) == nil
    and api.is_pending({ submission = { status = {} } }),
    'malformed verdict fields should degrade to an unknown pending state')
end

local wrong_answer = {
  submission = {
    status = 'WRONG_ANSWER',
    score = 0,
    time = 1.25,
    memory = 1048576,
    cause = '答案格式存在问题',
    hints = { ['0'] = '样例 1' },
    judgeResponseContents = {
      {
        status = 'WRONG_ANSWER',
        programmingJudgeResponseContent = {
          compilationResult = { success = true, log = '', error = '' },
          checkerCompilationResult = { success = false, log = 'checker.cpp: missing include', error = '' },
          testcaseJudgeResults = {
            ['0'] = {
              result = 'WRONG_ANSWER', time = 0.1, memory = 1024, testcaseScore = 0,
              exitcode = 1, termsig = 0, exceed = 'OUTPUT_LIMIT',
              error = 'answer mismatch', checkerOutput = 'expected 42, got 41',
              stdout = '41\n', stderr = '', stdoutTruncated = false, stderrTruncated = false,
            },
          },
        },
      },
    },
  },
}

local formatted = submit.format_result(wrong_answer)
assert(contains(formatted, 'WA 答案错误'))
assert(contains(formatted, '100 ms  1 KB'), 'server testcase time and memory should be converted from seconds/bytes')
assert(contains(formatted, '总耗时 1250 ms · 峰值内存 1024 KB'),
  'overall submission time and peak memory should use Pintia units too')
assert(contains(formatted, '裁判程序编译失败:'))
assert(contains(formatted, 'checker.cpp: missing include'))
assert(contains(formatted, '错误提示: answer mismatch'))
assert(contains(formatted, '检查器反馈: expected 42, got 41'))
assert(contains(formatted, '退出码: 1'))
assert(contains(formatted, '触发限制: OUTPUT_LIMIT'))
assert(contains(formatted, '标准输出: 41'))
assert(contains(formatted, '样例 1'))
assert(contains(formatted, '判题说明: 答案格式存在问题'))
local ordered_cases = table.concat(submit.format_result({ submission = {
  status = 'WRONG_ANSWER', judgeResponseContents = { { programmingJudgeResponseContent = {
    testcaseJudgeResults = {
      ['1'] = { result = 'WRONG_ANSWER' }, ['10'] = { result = 'WRONG_ANSWER' }, ['2'] = { result = 'WRONG_ANSWER' },
    },
  } } },
} }), '\n')
assert(ordered_cases:find('用例 2', 1, true) < ordered_cases:find('用例 10', 1, true),
  'numeric testcase IDs should be displayed in natural order')
local multiple_file_result = submit.format_result({ submission = {
  status = 'RUNTIME_ERROR',
  judgeResponseContents = { { status = 'RUNTIME_ERROR', multipleFileJudgeResponseContent = {
    info = 'Verilog compile failed', stderr = 'syntax error', stdout = string.rep('输出', 2100),
  } } },
} })
assert(contains(multiple_file_result, '评测信息: Verilog compile failed'))
assert(contains(multiple_file_result, '标准错误: syntax error'))
assert(contains(multiple_file_result, '标准输出已截断（仅显示前 2000 字符）'),
  'long multi-file feedback should disclose local truncation')
local hidden_output = submit.format_result({ submission = {
  status = 'WRONG_ANSWER', judgeResponseContents = { { programmingJudgeResponseContent = {
    testcaseJudgeResults = { ['0'] = { result = 'WRONG_ANSWER', error = 'mismatch', showOutput = false,
      checkerOutput = 'hidden expected output', stdout = 'hidden user output', stderr = '' } },
  } } },
} })
assert(contains(hidden_output, '错误提示: mismatch'))
assert(not contains(hidden_output, 'hidden expected output') and not contains(hidden_output, 'hidden user output'),
  'result details must respect Pintia showOutput=false')
local long_error = submit.format_result({ submission = {
  status = 'RUNTIME_ERROR', judgeResponseContents = { { programmingJudgeResponseContent = {
    testcaseJudgeResults = { ['0'] = { result = 'RUNTIME_ERROR', error = string.rep('x', 1001) } },
  } } },
} })
assert(contains(long_error, '错误提示已截断（仅显示前 1000 字符）'),
  'locally shortened feedback should disclose that some text was hidden')
do
  local unicode_error = submit.format_result({ submission = {
    status = 'RUNTIME_ERROR', judgeResponseContents = { { programmingJudgeResponseContent = {
      testcaseJudgeResults = { ['0'] = { result = 'RUNTIME_ERROR', error = string.rep('错', 1100) } },
    } } },
  } })
  assert(contains(unicode_error, '错误提示已截断（仅显示前 1000 字符）')
    and vim.fn.strchars(unicode_error[3]) > 0,
    'feedback clipping should retain valid multi-byte characters')
end
do
  local oversized_log = submit.format_result({ submission = {
    status = 'COMPILE_ERROR', judgeResponseContents = { { programmingJudgeResponseContent = {
      compilationResult = { success = false, log = string.rep('compiler diagnostic\n', 150), error = '' },
    } } },
  } })
  assert(#oversized_log < 110 and contains(oversized_log, '详细输出已截断'),
    'very large server compiler logs should be clipped before filling the result window')
end
do
  local cases = {}
  for i = 1, 400 do
    cases[tostring(i)] = { result = 'WRONG_ANSWER', error = string.rep('x\n', 500) }
  end
  local bounded = submit.format_result({ submission = { status = 'WRONG_ANSWER',
    judgeResponseContents = { { programmingJudgeResponseContent = { testcaseJudgeResults = cases } } },
  } })
  local bytes = 0
  for _, line in ipairs(bounded) do bytes = bytes + #line + 1 end
  assert(#bounded <= 1001 and bytes <= 50100 and contains(bounded, '后续判题信息已省略'),
    'large judge responses should have a total output cap')
end

local request_opts
api.request = function(opts, cb)
  request_opts = opts
  cb(nil, { problemSets = { { id = 'set-1' } } })
end

api.my_problem_sets(function(err, sets)
  assert(not err and #sets == 1)
end)
assert(request_opts.query.filter:find('endAtAfter', 1, true))

api.my_problem_sets(function(err, sets)
  assert(not err and #sets == 1)
end, true)
assert(request_opts.query.filter == '{}')
api.result('custom-sid', true, function() end)
assert(request_opts.path:find('custom_test_data_submission=true', 1, true))
local original_result, original_defer = api.result, vim.defer_fn
local poll_calls, poll_final = 0, nil
api.result = function(_, _, cb)
  poll_calls = poll_calls + 1
  if poll_calls == 1 then
    cb({ error = 'Http.Curl', message = 'temporary network failure' })
  elseif poll_calls == 2 then
    cb(nil, { queued = 0, submission = { status = 'JUDGING' } })
  else
    cb(nil, { queued = -1, submission = { status = 'ACCEPTED' } })
  end
end
vim.defer_fn = function(callback) callback() end
submit.poll('poll-retry', false, nil, function(err, result) assert(not err); poll_final = result end)
assert(poll_calls == 3 and poll_final.submission.status == 'ACCEPTED', 'judge polling should recover from transient network errors')
api.result, vim.defer_fn = original_result, original_defer
local original_problem_list = api.problem_list
local seen_pages = {}
api.problem_list = function(_, page, _, cb)
  seen_pages[#seen_pages + 1] = page
  cb(nil, page == 0 and { { id = 'a' }, { id = 'b' } } or { { id = 'c' } })
end
local all_rows
api.all_problems('set-1', 'PROGRAMMING', function(err, rows)
  assert(not err)
  all_rows = rows
end, 2)
assert(#all_rows == 3 and seen_pages[1] == 0 and seen_pages[2] == 1, 'problem fetching must traverse all pages')
api.problem_list = function(_, page, _, cb)
  if page == 0 then cb(nil, { { id = 'a' } }) else cb({ message = 'second page failed' }) end
end
api.all_problems('set-1', 'PROGRAMMING', function(err, rows)
  assert(err and #rows == 1, 'page errors should preserve already fetched rows')
end, 1)
api.problem_list = original_problem_list
api.request = original_api_request
local original_system = vim.system
local captured_stdin
vim.system = function(argv, options, callback)
  assert(not vim.tbl_contains(argv, 'request-body-secret'), 'request body must not appear in process arguments')
  assert(vim.tbl_contains(argv, '@-'), 'curl must read request body from stdin')
  captured_stdin = options.stdin
  callback({ code = 0, stdout = '{"ok":true}\n200', stderr = '' })
  return { wait = function() return { code = 0, stdout = '{"ok":true}\n200', stderr = '' } end }
end
local request_done = false
api.request({ method = 'POST', path = '/test', no_cookie = true, body = { password = 'request-body-secret' } }, function(err, data)
  assert(not err and data.ok)
  request_done = true
end)
assert(vim.wait(1000, function() return request_done end, 10))
assert(captured_stdin:find('request-body-secret', 1, true))
vim.system = original_system
local headers_done, header_path = false, nil
vim.system = function(argv, _, callback)
  for i, arg in ipairs(argv) do
    if arg == '-D' then header_path = argv[i + 1] end
  end
  assert(header_path and vim.fn.getfperm(header_path) == 'rw-------', 'response headers containing session cookies must be private')
  local file = assert(io.open(header_path, 'w'))
  file:write('HTTP/1.1 200 OK\r\nSet-Cookie: PTASession=from-headers; Path=/\r\n\r\n')
  file:close()
  callback({ code = 0, stdout = '{"ok":true}\n200', stderr = '' })
  return { wait = function() return { code = 0, stdout = '{"ok":true}\n200', stderr = '' } end }
end
api.request_with_headers({ path = '/login', no_cookie = true }, function(err, data, headers)
  assert(not err and data.ok)
  assert(api.ptasession_from_headers(headers) == 'PTASession=from-headers;')
  headers_done = true
end)
assert(vim.wait(1000, function() return headers_done end, 10))
assert(vim.fn.filereadable(header_path) == 0, 'response header file must be removed after parsing')
vim.system = original_system
local server_error
vim.system = function(_, _, callback)
  callback({ code = 0, stdout = '{"error":"Wrong password"}\n401', stderr = '' })
  return { wait = function() return { code = 0, stdout = '{"error":"Wrong password"}\n401', stderr = '' } end }
end
api.request({ path = '/error', no_cookie = true }, function(err)
  server_error = err
end)
assert(vim.wait(1000, function() return server_error ~= nil end, 10))
assert(server_error.message == 'Wrong password', 'string server errors should be preserved for the user')
vim.system = original_system
do
  local null_server_error
  vim.system = function(_, _, callback)
    callback({ code = 0, stdout = '{"message":null,"error":null}\n400', stderr = '' })
    return { wait = function() return { code = 0, stdout = '{"message":null,"error":null}\n400', stderr = '' } end }
  end
  api.request({ path = '/null-error', no_cookie = true }, function(err) null_server_error = err end)
  assert(vim.wait(1000, function() return null_server_error ~= nil end, 10)
    and null_server_error.message == 'HTTP 400', 'null error fields should fall back to the HTTP status safely')
  vim.system = original_system
end
do
  local null_array_content
  vim.system = function(_, _, callback)
    local body = '{"submission":{"judgeResponseContents":[null,{"programmingJudgeResponseContent":{"testcaseJudgeResults":{}}}]}}'
    callback({ code = 0, stdout = body .. '\n200', stderr = '' })
    return { wait = function() return { code = 0, stdout = body .. '\n200', stderr = '' } end }
  end
  api.request({ path = '/null-array', no_cookie = true }, function(err, data)
    assert(not err)
    null_array_content = api.judge_content(data)
  end)
  assert(vim.wait(1000, function() return null_array_content ~= nil end, 10),
    'JSON null entries should not hide later judge response items')
  vim.system = original_system
end
do
  local envelope_error
  vim.system = function(_, _, callback)
    callback({ code = 0, stdout = '{"error":{"message":"Judge unavailable"}}\n200', stderr = '' })
    return { wait = function() return { code = 0, stdout = '{"error":{"message":"Judge unavailable"}}\n200', stderr = '' } end }
  end
  api.request({ path = '/error-envelope', no_cookie = true }, function(err) envelope_error = err end)
  assert(vim.wait(1000, function() return envelope_error ~= nil end, 10)
    and envelope_error.message == 'Judge unavailable',
    'API error envelopes should be surfaced even when the server returns HTTP 200')
  vim.system = original_system
end

local result_window = float.open({ lines = { 'result' }, width = 40, height = 5 })
assert(not vim.bo[result_window.buf].modifiable, 'result floats should be read-only by default')
assert(vim.fn.maparg('j', 'n', false, true).buffer == 1, 'float help promises j/k scrolling')
result_window.close()
local input_window = float.open({ lines = { '' }, width = 40, height = 5, modifiable = true })
assert(vim.bo[input_window.buf].modifiable, 'remote input floats must allow typing')
input_window.close()

local sample_root = vim.fn.tempname()
config.setup({ workdir = sample_root, session_file = sample_root .. '/session.json' })
local saved_before_config_test = vim.deepcopy(config.saved())
local config_writer = storage.write_private_json
storage.write_private_json = function() return false, 'simulated disk full' end
local config_save_ok = config.set_saved('picker', 'builtin')
assert(not config_save_ok and config.saved().picker == saved_before_config_test.picker,
  'failed settings saves should restore the previous in-memory preference')
storage.write_private_json = config_writer
assert(config.set_saved('picker', 'builtin') and config.saved().picker == 'builtin')
local config_fd = assert(io.open(config.config_path(), 'r'))
assert(vim.json.decode(config_fd:read('*a')).picker == 'builtin', 'settings should persist as a JSON object')
config_fd:close()
assert(config.set_saved('picker', saved_before_config_test.picker))
do
  local settings = require('pintia.ui.settings')
  local original_input, original_notify = vim.ui.input, vim.notify
  local notice
  vim.ui.input = function(_, cb) cb('1.5') end
  vim.notify = function(message) notice = message end
  settings.open()
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('jjjjj<CR>', true, false, true), 'xt', false)
  assert(config.get().poll_interval == config.defaults.poll_interval and notice:find('正整数', 1, true),
    'settings should reject fractional polling intervals without changing the saved value')
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('q', true, false, true), 'xt', false)
  vim.ui.input, vim.notify = original_input, original_notify
end
local alternate_source_dir = sample_root .. '/alternate-source'
vim.fn.mkdir(alternate_source_dir, 'p')
local alternate_source = assert(io.open(alternate_source_dir .. '/answer.mjs', 'w'))
alternate_source:write('console.log(1)\n')
alternate_source:close()
assert(workspace.find_source(alternate_source_dir) == alternate_source_dir .. '/answer.mjs',
  'workspace source discovery should include supported Node module extensions')
do
  local multi_source_dir = sample_root .. '/multi-source'
  vim.fn.mkdir(multi_source_dir .. '/nested', 'p')
  for path, content in pairs({
    ['main.cpp'] = 'int main() { return helper(); }\n',
    ['helper.cpp'] = 'int helper() { return 0; }\n',
    ['nested/ignored.c'] = 'int ignored;\n',
    ['Main.java'] = 'package demo.multi; class Main {}\n',
    ['Helper.java'] = 'package demo.multi; class Helper {}\n',
  }) do
    local file = assert(io.open(multi_source_dir .. '/' .. path, 'w'))
    file:write(content)
    file:close()
  end
  local cpp_sources = workspace.source_files(multi_source_dir, 'C++')
  local java_sources = workspace.source_files(multi_source_dir, 'Java')
  assert(#cpp_sources == 2 and cpp_sources[1]:find('helper.cpp', 1, true) and #java_sources == 2,
    'multi-file source discovery should collect regular sources by language and recurse into subdirectories')
  local multi_spec = runner.spec_for('C++', multi_source_dir .. '/main.cpp', multi_source_dir .. '/.pintia-build', cpp_sources)
  assert(vim.tbl_count(vim.tbl_filter(function(arg) return arg:match('%.cpp$') end, multi_spec.compile)) == 2,
    'C++ multi-file local builds should pass every same-language source to the compiler')
  local java_spec = runner.spec_for('Java', multi_source_dir .. '/Main.java', multi_source_dir .. '/.pintia-build', java_sources)
  assert(java_spec.run[4] == 'demo.multi.Main', 'Java launches should use the package-qualified entry class')
  local entry_dir = multi_source_dir .. '/java-entry'
  vim.fn.mkdir(entry_dir, 'p')
  for path, content in pairs({
    ['Solution.java'] = 'package demo; public class Solution { public static void main(String[] args) {} }\n',
    ['Helper.java'] = 'package demo; class Helper {}\n',
  }) do
    local fd = assert(io.open(entry_dir .. '/' .. path, 'w'))
    fd:write(content)
    fd:close()
  end
  assert(workspace.find_source(entry_dir) == entry_dir .. '/Solution.java',
    'Java entrypoint discovery should recognize a main method even when the class is not named Main')
end
assert(api.language_for('answer.py', nil, 'PYTHON2', 'C++ (g++)') == 'Python (python2)',
  'problem compiler metadata should select Python 2 for .py files')
assert(api.language_for('answer.cpp', nil, 'GXX', 'C++ (clang++)') == 'C++ (clang++)',
  'configured compiler preference should apply within the detected language family')
assert(api.language_for('answer.cpp', nil, 'CLANGXX', 'Python (python3)') == 'C++ (clang++)',
  'problem compiler metadata should select clang++ when the user default is another language')
assert(api.language_for('answer.unknown', nil, 'PYTHON2', 'C++ (g++)') == 'Python (python2)',
  'problem compiler metadata should be used when the source extension is unknown')
local source_py = sample_root .. '/answer.py'
local py_fd = assert(io.open(source_py, 'w'))
py_fd:write('print(1)\n')
py_fd:close()
local original_find, original_exam, original_api_submit, original_poll = workspace.find, api.ensure_exam, api.submit, submit.poll
local captured_submission
workspace.find = function() return { dir = sample_root, meta = {
  psID = 'set-python2', pID = 'problem-python2', type = 'PROGRAMMING', compiler = 'PYTHON2', title = 'Python 2',
} } end
api.ensure_exam = function(_, cb) cb(nil, { id = 'exam' }) end
api.submit = function(_, body, cb) captured_submission = body; cb(nil, { submissionId = 'submission-python2' }) end
submit.poll = function(_, _, _, cb) cb(nil, { submission = { status = 'ACCEPTED' } }) end
submit.submit({ file_path = source_py }, nil, function(err) assert(not err) end)
assert(captured_submission.details[1].programmingSubmissionDetail.compiler == 'PYTHON2',
  'remote submit should use the problem-selected Python 2 compiler')
workspace.find, api.ensure_exam, api.submit, submit.poll = original_find, original_exam, original_api_submit, original_poll
assert(api.save_session({ cookie = 'PTASession=fake;', account = 'test@example.invalid', password = 'test-only-secret' }))
assert(vim.fn.getfperm(config.get().session_file) == 'rw-------', 'saved session cookies must be private to the current user')
local session_writer = storage.write_private_json
storage.write_private_json = function() return false, 'simulated disk full' end
assert(not api.save_session({ cookie = 'PTASession=replacement;' }), 'session save should report an atomic write failure')
storage.write_private_json = session_writer
assert(api.load_session().cookie == 'PTASession=fake;', 'failed session writes must preserve the previous valid cookie')
vim.fn.setfperm(config.get().session_file, 'rw-r--r--')
local migrated_session = api.load_session()
assert(migrated_session and not migrated_session.password and not migrated_session.account)
assert(vim.fn.getfperm(config.get().session_file) == 'rw-------', 'legacy session migration must also restrict file permissions')
local session_file = assert(io.open(config.get().session_file, 'r'))
local persisted_session = session_file:read('*a')
session_file:close()
assert(not persisted_session:find('test-only-secret', 1, true), 'plaintext passwords must be removed from old session files')
assert(not api.save_session({ password = 'invalid-session-secret', account = 'legacy@example.invalid' }),
  'new sessions without a valid cookie must be rejected')
assert(storage.write_private_json(config.get().session_file,
  { password = 'invalid-session-secret', account = 'legacy@example.invalid' }))
assert(api.load_session() == nil)
local invalid_session_file = assert(io.open(config.get().session_file, 'r'))
local invalid_persisted = invalid_session_file:read('*a')
invalid_session_file:close()
assert(not invalid_persisted:find('invalid-session-secret', 1, true))
do
  assert(storage.write_private_json(config.get().session_file, {
    cookie = 42, password = 'malformed-legacy-secret', account = 'legacy@example.invalid',
  }))
  assert(api.load_session() == nil)
  local cleaned_legacy_file = assert(io.open(config.get().session_file, 'r'))
  local cleaned_legacy = vim.json.decode(cleaned_legacy_file:read('*a'))
  cleaned_legacy_file:close()
  assert(not cleaned_legacy.password and not cleaned_legacy.account and cleaned_legacy.cookie == nil,
    'legacy plaintext credentials must be scrubbed even when the saved cookie is malformed')
end
assert(storage.write_private_json(config.get().session_file, { cookie = 42 }))
assert(api.load_session() == nil, 'malformed persisted session cookies should not crash authenticated requests')
assert(not api.save_session({ cookie = 'PTASession=bad\nCookie;' }), 'new session cookies must reject control characters')
assert(not api.save_session({ cookie = 42 }), 'new session cookies must be strings')
assert(api.save_session({ cookie = 'PTASession=user-1;', id = 'user-1' }))
do
  local original_request = api.request
  local pending_signout, signout_done
  api.request = function(opts, cb)
    assert(opts.method == 'DELETE' and opts.path == '/api/u/info')
    pending_signout = cb
  end
  signout_done = false
  api.sign_out(function() signout_done = true end)
  assert(api.load_session() == nil and not signout_done,
    'logout should clear local authentication immediately while its remote request is pending')
  pending_signout(nil, {})
  assert(signout_done, 'logout should still report completion after the server responds')
  api.request = original_request
  assert(api.save_session({ cookie = 'PTASession=user-1;', id = 'user-1' }))
end
local curl_done, curl_config = false, nil
vim.system = function(argv, _, callback)
  assert(not vim.tbl_contains(argv, 'Cookie: PTASession=user-1;'), 'session cookies must not appear in curl arguments')
  for i, arg in ipairs(argv) do
    if arg == '--config' then curl_config = argv[i + 1] end
  end
  assert(curl_config, 'authenticated curl requests must use a private config file')
  local config_file = assert(io.open(curl_config, 'r'))
  local config_text = config_file:read('*a')
  config_file:close()
  assert(config_text:find('Cookie: PTASession=user-1;', 1, true))
  assert(vim.fn.getfperm(curl_config) == 'rw-------', 'cookie config must be private to the current user')
  callback({ code = 0, stdout = '{"ok":true}\n200', stderr = '' })
  return { wait = function() return { code = 0, stdout = '{"ok":true}\n200', stderr = '' } end }
end
api.request({ path = '/private-test' }, function(err, data)
  assert(not err and data.ok)
  curl_done = true
end)
assert(vim.wait(1000, function() return curl_done end, 10))
assert(vim.fn.filereadable(curl_config) == 0, 'temporary cookie config must be removed after request')
vim.system = original_system
local process_error
vim.system = function() error('simulated curl launch failure') end
api.request({ path = '/spawn-failure' }, function(err)
  process_error = err
end)
assert(process_error and process_error.message:find('simulated curl launch failure', 1, true),
  'async API spawn errors should be returned through the callback')
local header_options, header_error
header_options = { path = '/spawn-failure' }
api.request_with_headers(header_options, function(err) header_error = err end)
assert(header_error and header_options.headers_file == nil,
  'header request spawn errors should clean temporary files and return through the callback')
local sync_data, sync_error = api.request_sync({ path = '/spawn-failure' })
assert(not sync_data and sync_error and sync_error.message:find('simulated curl launch failure', 1, true),
  'sync API spawn errors should be returned instead of throwing')
vim.system = original_system
history.record_submission('sid-1', { psID = 'set-1', pID = 'problem-1' }, 'Problem')
history.record_submission('sid-custom', { psID = 'set-1', pID = 'problem-1' }, 'Problem', true)
assert(#history.submissions() == 2)
assert(history.submissions()[1].custom == true)
assert(vim.fn.getfperm((config.get().session_file:gsub('session%.json$', 'history.json'))) == 'rw-------',
  'submission history should be written atomically with private permissions')
assert(api.save_session({ cookie = 'PTASession=user-2;', id = 'user-2' }))
assert(#history.submissions() == 0, 'submission history must not leak between signed-in accounts')
assert(api.save_session({ cookie = 'PTASession=user-1;', id = 'user-1' }))
assert(#history.submissions() == 2, 'each account must retain its own submission history')
do
  local history_path = vim.fn.fnamemodify(config.get().session_file, ':h') .. '/history.json'
  local history_fd = assert(io.open(history_path, 'r'))
  local original_data = vim.json.decode(history_fd:read('*a'))
  history_fd:close()
  assert(storage.write_private_json(history_path, { version = 2, accounts = {
    ['user-1'] = { recent = { 'bad entry' }, submissions = { 'bad entry' }, last_verdict = 'bad entry' },
  } }))
  local malformed_history = history.load()
  assert(#malformed_history.recent == 0 and #malformed_history.submissions == 0 and not malformed_history.last_verdict,
    'malformed local history entries should be ignored instead of crashing the dashboard')
  assert(storage.write_private_json(history_path, original_data))
end
local added_ok, added = favorites.toggle({ psID = 'set-1', pID = 'problem-1', title = 'Problem' })
assert(added_ok and added and favorites.contains('set-1', 'problem-1'))
assert(vim.fn.getfperm(vim.fn.stdpath('data') .. '/pintia/favorites.json') == 'rw-------',
  'favorites should be written atomically with private permissions')
do
  local numeric_added_ok, numeric_added = favorites.toggle({ psID = 42, pID = 7, title = 'Numeric IDs' })
  assert(numeric_added_ok and numeric_added and favorites.contains('42', '7'),
    'favorite IDs should match consistently when Pintia returns numbers or strings')
  assert(select(2, favorites.toggle({ psID = '42', pID = '7' })) == false,
    'toggling a string ID should remove a favorite stored from numeric IDs')
end
local original_private_write = storage.write_private_json
storage.write_private_json = function() return false, 'simulated disk full' end
local favorite_save_ok = favorites.toggle({ psID = 'set-1', pID = 'problem-1' })
assert(not favorite_save_ok and favorites.contains('set-1', 'problem-1'),
  'failed favorite removal should roll back the in-memory state')
local clear_save_ok = favorites.clear()
assert(not clear_save_ok and favorites.contains('set-1', 'problem-1'),
  'failed favorite clearing should restore the previous list')
storage.write_private_json = original_private_write
assert(api.save_session({ cookie = 'PTASession=user-2;', id = 'user-2' }))
assert(not favorites.contains('set-1', 'problem-1'), 'favorites must be isolated between accounts')
assert(api.save_session({ cookie = 'PTASession=user-1;', id = 'user-1' }))
assert(favorites.contains('set-1', 'problem-1'))
do
  assert(api.account_key({ cookie = 'PTASession=anonymous-a;' }) ~= api.account_key({ cookie = 'PTASession=anonymous-b;' })
    and api.account_key({ cookie = 'PTASession=anonymous-a;' }):find('anonymous%-a') == nil,
    'cookie-only account keys should be distinct and must not reveal their authentication cookie')
  assert(api.save_session({ cookie = 'PTASession=cookie-only-a;' }))
  assert(favorites.toggle({ psID = 'cookie-set', pID = 'cookie-problem' }))
  history.record_submission('cookie-only-a-submission', { psID = 'set-cookie', pID = 'problem-a' }, 'A')
  assert(favorites.contains('cookie-set', 'cookie-problem') and #history.submissions() == 1,
    'cookie-only sessions should retain their own favorites and submission history')
  assert(api.save_session({ cookie = 'PTASession=cookie-only-b;' }))
  assert(not favorites.contains('cookie-set', 'cookie-problem') and #history.submissions() == 0,
    'cookie-only account data must not leak between different sessions')
  assert(api.save_session({ cookie = 'PTASession=user-1;', id = 'user-1' }))
end
local pintia = require('pintia')
local picker = require('pintia.ui.picker')
do
  pintia.register_commands()
  assert(vim.fn.exists(':Pintia') == 2 and vim.fn.exists(':PintiaMyProblemSets') == 2
    and vim.fn.exists(':PintiaTest') == 2,
    'the plugin entrypoint should register its dashboard and user-facing commands')
  pintia.setup({ command_prefix = 'PTA', workdir = sample_root, session_file = sample_root .. '/session.json' })
  assert(vim.fn.exists(':Pintia') == 0 and vim.fn.exists(':PTA') == 2 and vim.fn.exists(':PTAMyProblemSets') == 2,
    'changing the configured prefix should replace the old command set immediately')
  pintia.setup({ command_prefix = 'Pintia', workdir = sample_root, session_file = sample_root .. '/session.json' })
end
do
  local original_sign_out, original_notify = api.sign_out, vim.notify
  local notice
  api.sign_out = function(cb) cb({ message = 'offline' }) end
  vim.notify = function(message) notice = message end
  pintia.logout()
  assert(notice:find('本地会话已清除', 1, true) and notice:find('offline', 1, true),
    'logout should distinguish a cleared local session from a failed remote sign-out')
  api.sign_out, vim.notify = original_sign_out, original_notify
end
do
  if vim.fn.executable('javac') == 1 and vim.fn.executable('java') == 1 then
    local java_dir = qa_data .. '/java-multi-build'
    vim.fn.mkdir(java_dir .. '/src/demo', 'p')
    local main = assert(io.open(java_dir .. '/src/demo/Main.java', 'w'))
    main:write('package demo; public class Main { public static void main(String[] args) { System.out.println(Helper.value()); } }\n')
    main:close()
    local helper = assert(io.open(java_dir .. '/src/demo/Helper.java', 'w'))
    helper:write('package demo; class Helper { static int value() { return 42; } }\n')
    helper:close()
    local java_results, java_output
    assert(runner.run({ ws_dir = java_dir, file_path = java_dir .. '/src/demo/Main.java', language = 'Java',
      source_files = { java_dir .. '/src/demo/Helper.java', java_dir .. '/src/demo/Main.java' },
      tests = { { input = '', output = '42\n' } },
    }, { on_done = function(results, output) java_results, java_output = results, output end }))
    assert(vim.wait(10000, function() return java_results ~= nil end, 10), 'packaged Java smoke test should complete')
    assert(not java_output and java_results[1].pass,
      'packaged multi-file Java local test should compile, launch its qualified main class, and pass')
  end
end
do
  local original_load_session, original_checkin, original_checkin_status, original_notify, original_relogin =
    api.load_session, api.checkin, api.checkin_status, vim.notify, pintia.try_auto_relogin
  local checkin_calls, notice = 0, nil
  api.load_session = function() return nil end
  api.checkin = function() checkin_calls = checkin_calls + 1 end
  vim.notify = function(message) notice = message end
  pintia.checkin()
  assert(checkin_calls == 0 and notice:find(':PintiaLogin', 1, true),
    'daily check-in should ask the user to log in instead of making an anonymous API request')
  api.load_session = function() return { id = 'qa-user' } end
  api.checkin_status = function(cb) cb(nil, { exists = false }) end
  api.checkin = function(cb)
    checkin_calls = checkin_calls + 1
    cb(nil, { rewards = { DAILY_CHECK_IN = { rewards = { { purchaseObjectType = 'COIN', amount = 2 } } } } })
  end
  pintia.checkin()
  assert(notice:find('COIN × 2', 1, true), 'successful check-in should display the reward returned by Pintia')
  api.checkin_status = function(cb) cb(nil, { exists = true, rewardContent = { rewards = { { purchaseObjectType = 'COIN', amount = 2 } } } }) end
  api.checkin = function() error('already checked in should not submit another claim') end
  pintia.checkin()
  assert(notice:find('今日已签到', 1, true), 'check-in should report the current status and reward without repeating a claim')
  local initial_checkin_calls, status_calls = checkin_calls, 0
  api.checkin_status = function(cb)
    status_calls = status_calls + 1
    if status_calls == 1 then cb({ code = 401, message = 'expired' })
    else cb(nil, { exists = true }) end
  end
  pintia.try_auto_relogin = function(cb)
    vim.schedule(function() cb(true) end)
    return true
  end
  pintia.checkin()
  assert(vim.wait(1000, function() return status_calls == 2 end, 10)
    and checkin_calls == initial_checkin_calls,
    'check-in should recheck its state after automatic re-login before submitting a claim')
  api.load_session, api.checkin, api.checkin_status, vim.notify, pintia.try_auto_relogin =
    original_load_session, original_checkin, original_checkin_status, original_notify, original_relogin
end
assert(pintia._build_completion_source('int solution() {\n/* 你的代码将被嵌在这里 */\n}\nint main() {}', 'return 42;')
  == 'int solution() {\nreturn 42;\n}\nint main() {}',
  'function completion should replace a C block-comment placeholder')
assert(pintia._build_completion_source('int solution() {\n// YOUR CODE HERE\n}\nint main() {}', 'return 42;')
  == 'int solution() {\nreturn 42;\n}\nint main() {}',
  'function completion should remove line-comment placeholders instead of commenting out the solution')
assert(pintia._build_completion_source('def solution():\n    # 你的代码\n\nif __name__ == "__main__": pass', '    return 42')
  == 'def solution():\n    return 42\n\nif __name__ == "__main__": pass',
  'function completion should replace Python comment placeholders')
do
  local original_load_session, original_public_sets = api.load_session, api.problem_sets
  local original_my_sets, original_picker_select = api.my_problem_sets, picker.select
  local selected_options
  api.load_session = function() return { id = 'qa-user' } end
  api.problem_sets = function(cb)
    cb(nil, { { id = 'public-1', name = 'Public' }, { id = 'owned-1', name = 'Duplicate public' } })
  end
  api.my_problem_sets = function(cb, include_ended)
    cb(nil, { { id = 'owned-1', name = include_ended and 'Historical personal' or 'Personal' } })
  end
  picker.select = function(opts) selected_options = opts end
  pintia.problem_sets()
  assert(selected_options and #selected_options.items == 2
    and selected_options.items[1].data.psID == 'owned-1'
    and selected_options.items[2].data.psID == 'public-1',
    'the problem-set picker should include personal sets and avoid duplicate public entries')
  selected_options = nil
  pintia.my_problem_sets()
  assert(selected_options and selected_options.title == '选择题集范围')
  selected_options.on_select({ data = { include_ended = true } })
  assert(selected_options.title == '我加入的全部题集' and selected_options.items[1].data.psID == 'owned-1',
    'the personal-set flow should expose and display historical sets')
  api.load_session, api.problem_sets = original_load_session, original_public_sets
  api.my_problem_sets, picker.select = original_my_sets, original_picker_select
end
local original_workspace_functions = {
  find = workspace.find, find_source = workspace.find_source, list = workspace.list, pull = workspace.pull,
}
local original_statement_open = statement.open
local recent_workspace_dir = qa_data .. '/recent-workspace'
vim.fn.mkdir(recent_workspace_dir, 'p')
local previous_cwd = vim.fn.getcwd()
workspace.find = function() return {
  dir = recent_workspace_dir,
  meta = { psID = 'recent-set', pID = 'recent-problem', title = 'Recent problem' },
} end
workspace.find_source = function() return nil end
statement.open = function() return 1 end
pintia.open_workspace({ psID = 'recent-set', pID = 'recent-problem', label = 'A1' })
assert(history.recent(1)[1].key == history.ref_key({ psID = 'recent-set', pID = 'recent-problem' }),
  'opening an existing workspace should refresh the recent history')
assert(vim.fn.getcwd() == recent_workspace_dir, 'opening an existing workspace should set its local working directory')
vim.cmd('tcd ' .. vim.fn.fnameescape(previous_cwd))
do
  local offline_workspace_dir = qa_data .. '/offline-recent-workspace'
  vim.fn.mkdir(offline_workspace_dir, 'p')
  local statement_file = assert(io.open(offline_workspace_dir .. '/statement.md', 'w'))
  statement_file:write('# Offline recent')
  statement_file:close()
  local remote_pull_calls = 0
  workspace.find = function() return nil end
  workspace.find_source = function() return nil end
  workspace.list = function() return { {
    dir = offline_workspace_dir,
    meta = { psID = 12, pID = 34, title = 'Offline recent' },
  } } end
  workspace.pull = function() remote_pull_calls = remote_pull_calls + 1 end
  pintia.open_workspace({ psID = '12', pID = '34' })
  assert(vim.fn.getcwd() == offline_workspace_dir and remote_pull_calls == 0,
    'recent and favorite refs should reopen matching local workspaces without requiring network access')
  vim.cmd('tcd ' .. vim.fn.fnameescape(previous_cwd))
end
workspace.find, workspace.find_source, workspace.list, workspace.pull, statement.open =
  original_workspace_functions.find, original_workspace_functions.find_source,
  original_workspace_functions.list, original_workspace_functions.pull, original_statement_open
assert(picker._subsequence_match('Pintia', '拼题A Pintia') and picker._subsequence_match('一', '一题'),
  'picker matching should handle both ASCII and CJK text')
assert(not picker._subsequence_match('一', '中' .. vim.fn.nr2char(0x4E80)),
  'picker matching must compare whole Unicode characters rather than UTF-8 bytes')
do
  local rows = {}
  for i = 1, 5660 do rows[i] = { label = string.format('公开题集 %02d  A%d  题目 %d', i % 23, i, i) } end
  local large_picker = picker.open({ title = 'large search', items = rows, on_select = function() end })
  assert(large_picker and large_picker.close, 'the built-in picker should handle the live public catalogue size')
  large_picker.close()
end
do
local secondary_key_fired = false
picker.open({ items = { { label = 'favorite' } }, on_select = function() end,
  on_secondary = function() secondary_key_fired = true end, secondary_key = '<C-d>' })
vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<C-d>', true, false, true), 'xt', false)
assert(vim.wait(1000, function() return secondary_key_fired end, 10),
  'the favorites removal key should dispatch from the actual built-in picker')
  local action_page
  picker.open({ items = { { label = 'problem' } }, page = 2, max_page = 3,
    fetch_page = function(_, cb) cb({ { label = 'problem page three' } }, 3) end,
    on_select = function() end,
    actions = { { key = '<C-s>', label = 'favorite', on_select = function(_, page) action_page = page end } } })
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<C-f>', true, false, true), 'xt', false)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<C-s>', true, false, true), 'xt', false)
  assert(vim.wait(1000, function() return action_page ~= nil end, 10) and action_page == 3,
    'additional picker actions should receive the current page after navigation')
  local action_name
  picker.open({ items = { { label = 'problem' } }, on_select = function() end, actions = {
    { key = '<C-r>', label = 'refresh', on_select = function() action_name = 'refresh' end },
    { key = '<C-s>', label = 'favorite', on_select = function() action_name = 'favorite' end },
  } })
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<C-r>', true, false, true), 'xt', false)
  assert(vim.wait(1000, function() return action_name ~= nil end, 10) and action_name == 'refresh',
    'multiple picker action bindings must keep their own callbacks')
end
do
  local page_requests = 0
  local page_picker = picker.open({ items = {}, max_page = 2, fetch_page = function(page, cb)
    page_requests = page_requests + 1
    assert(page == 2, 'next-page navigation should request the second page')
    cb({ { label = 'page two' } }, 2)
  end, on_select = function() end })
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<C-b>', true, false, true), 'xt', false)
  assert(page_requests == 0, 'picker should not reload the current first page when moving backward')
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<C-f>', true, false, true), 'xt', false)
  assert(vim.wait(1000, function() return page_requests == 1 end, 10), 'picker should load the next available page')
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<C-f>', true, false, true), 'xt', false)
  assert(page_requests == 1, 'picker should not request pages beyond the reported maximum')
  page_picker.close()
end
do
  local pending_page
  local page_picker = picker.open({ items = {}, max_page = 2, fetch_page = function(_, cb) pending_page = cb end,
    on_select = function() end })
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes('<C-f>', true, false, true), 'xt', false)
  assert(vim.wait(1000, function() return pending_page ~= nil end, 10), 'picker should start its page request')
  page_picker.close()
  local callback_ok = pcall(pending_page, { { label = 'late response' } }, 2)
  assert(callback_ok, 'a late page response should be ignored after the picker closes')
end
local original_picker_select, original_picker_mode, original_picker_open = picker.select, picker.mode, picker.open
local action_picker_options
picker.mode = function() return 'ui' end
picker.open = function(opts) action_picker_options = opts end
picker.select({ items = {}, on_secondary = function() end })
assert(action_picker_options ~= nil, 'pickers with secondary actions should fall back from vim.ui.select')
action_picker_options = nil
picker.select({ items = {}, actions = { { key = '<C-s>', on_select = function() end } } })
assert(action_picker_options ~= nil, 'pickers with additional actions should fall back from vim.ui.select')
picker.mode = function() return 'ui' end
local paged_picker_options
picker.open = function(opts) paged_picker_options = opts end
picker.select({ items = {}, fetch_page = function() end })
assert(paged_picker_options ~= nil, 'paginated pickers should fall back to the built-in UI even with an external provider')
picker.mode, picker.open = original_picker_mode, original_picker_open
local favorites_picker_options
picker.select = function(opts) favorites_picker_options = opts end
pintia.favorites()
assert(favorites_picker_options and favorites_picker_options.secondary_key == '<C-d>',
  'favorites picker should expose a direct remove action')
local original_favorite_notify = vim.notify
vim.notify = function() end
favorites_picker_options.on_secondary(favorites_picker_options.items[1])
vim.notify = original_favorite_notify
assert(not favorites.contains('set-1', 'problem-1'), 'removing from the favorites picker should persist immediately')
picker.select = original_picker_select
favorites.toggle({ psID = 'set-1', pID = 'problem-1', title = 'Problem' })
local original_current_user, original_status_float = api.current_user, float.open
local status_lines
api.current_user = function(cb) cb(nil, { id = 'user-1', nickname = 'QA' }) end
float.open = function(opts) status_lines = opts.lines end
pintia.status()
assert(contains(status_lines, '账号: QA（user-1）'), 'status should display the current account')
local current_user_calls = 0
api.current_user = function() current_user_calls = current_user_calls + 1 end
api.clear_session()
pintia.status()
assert(current_user_calls == 0, 'status should not call the authenticated endpoint without a session')
assert(contains(status_lines, '账号: 未登录（:PintiaLogin）'))
do
  local dashboard_calls = 0
  api.current_user = function() dashboard_calls = dashboard_calls + 1 end
  require('pintia.ui.dashboard').open({})
  assert(dashboard_calls == 0, 'dashboard should skip authenticated account requests when there is no session')
  vim.api.nvim_win_close(vim.api.nvim_get_current_win(), true)
end
do
  local original_load_session, original_relogin, original_float = api.load_session, pintia.try_auto_relogin, float.open
  local calls, status_lines = 0, nil
  api.load_session = function() return { id = 'user-1', nickname = 'Stored' } end
  api.current_user = function(cb)
    calls = calls + 1
    if calls == 1 then cb({ code = 401, message = 'expired' })
    else cb(nil, { id = 'user-1', nickname = 'Recovered' }) end
  end
  float.open = function(opts)
    status_lines = opts.lines
    return { set = function(lines) status_lines = lines end }
  end
  pintia.try_auto_relogin = function(cb) cb(true); return true end
  pintia.status()
  assert(contains(status_lines, '账号: Stored（user-1）') and not contains(status_lines, '账号: 未登录'),
    'status should refresh after automatic login recovers an expired session: ' .. vim.inspect(status_lines))
  api.load_session, pintia.try_auto_relogin, float.open = original_load_session, original_relogin, original_float
end
do
  local old_load, old_my_sets, old_select, old_relogin = api.load_session, api.my_problem_sets, picker.select, pintia.try_auto_relogin
  local pages, calls = {}, 0
  local selections = {}
  api.load_session = function() return { id = 'user-1' } end
  api.my_problem_sets = function(cb, include_ended)
    calls = calls + 1
    pages[#pages + 1] = include_ended
    if calls == 1 then cb({ code = 401, message = 'expired' })
    else cb(nil, { { id = 'old-set', name = 'Old set' } }) end
  end
  picker.select = function(opts) selections[#selections + 1] = opts end
  pintia.try_auto_relogin = function(cb)
    vim.schedule(function() cb(true) end)
    return true
  end
  pintia.my_problem_sets()
  selections[1].on_select(selections[1].items[2])
  assert(vim.wait(1000, function() return #selections == 2 end, 10)
    and calls == 2 and pages[1] == true and pages[2] == true,
    'my-set browsing should preserve the selected active/history range across automatic re-login')
  api.load_session, api.my_problem_sets, picker.select, pintia.try_auto_relogin = old_load, old_my_sets, old_select, old_relogin
end
api.save_session({ cookie = 'PTASession=user-1;', id = 'user-1', nickname = 'QA' })
do
  local dashboard = require('pintia.ui.dashboard')
  local original_load_session, original_relogin = api.load_session, pintia.try_auto_relogin
  local current_user_calls = 0
  api.load_session = function() return { id = 'user-1' } end
  api.current_user = function(cb)
    current_user_calls = current_user_calls + 1
    if current_user_calls == 1 then cb({ code = 401, message = 'expired' })
    else cb(nil, { id = 'user-1', nickname = 'Recovered' }) end
  end
  pintia.try_auto_relogin = function(cb) cb(true); return true end
  dashboard.open({})
  local dashboard_buf = vim.api.nvim_get_current_buf()
  local dashboard_lines = vim.api.nvim_buf_get_lines(dashboard_buf, 0, -1, false)
  assert(contains(dashboard_lines, '账号 Recovered'),
    'dashboard should refresh its account actions after automatic login recovers an expired session')
  local expected_dashboard_height = math.max(1, math.min(#dashboard_lines + 1, vim.o.lines - 4))
  assert(vim.api.nvim_win_get_height(vim.api.nvim_get_current_win()) == expected_dashboard_height,
    'dashboard should resize after login adds account-specific actions')
  vim.api.nvim_win_close(vim.api.nvim_get_current_win(), true)
  api.load_session, pintia.try_auto_relogin = original_load_session, original_relogin
  api.current_user = original_current_user
end
api.current_user, float.open = original_current_user, original_status_float
local previous_buf = vim.api.nvim_get_current_buf()
local standalone_buf = vim.fn.bufadd(source_py)
vim.fn.bufload(standalone_buf)
vim.api.nvim_set_current_buf(standalone_buf)
local original_remote_float, original_remote_notify = float.open, vim.notify
local remote_window_opened, remote_notice = false, nil
float.open = function() remote_window_opened = true end
vim.notify = function(message) remote_notice = message end
pintia.remote_test()
assert(not remote_window_opened and remote_notice:find('题目工作区', 1, true), 'remote test should require a Pintia workspace before opening input')
local submission_window_opened = false
float.open = function() submission_window_opened = true end
submit.run(source_py, 'submit')
assert(not submission_window_opened, 'standalone files should be rejected before starting a submit flow')
local original_workspace_find = workspace.find
workspace.find = function() return { meta = { type = 'MULTIPLE_FILE' } } end
submit.run(source_py, 'submit')
assert(not submission_window_opened, 'unsupported multi-file submissions should be rejected before opening a result window')
workspace.find = original_workspace_find
do
  local feedback_dir = sample_root .. '/feedback-workspace'
  assert(workspace.write(feedback_dir, 'statement', {
    psID = 'feedback-set', pID = 'feedback-problem', type = 'PROGRAMMING', compiler = 'GXX', title = 'Feedback',
  }, {}, {}))
  local source_path = feedback_dir .. '/main.cpp'
  local source_fd = assert(io.open(source_path, 'w'))
  source_fd:write('int main() { return 0; }\n')
  source_fd:close()
  local old_open, old_submit, old_notify = float.open, submit.submit, vim.notify
  local rendered
  float.open = function(opts)
    rendered = opts.lines
    return { set = function(lines) rendered = vim.deepcopy(lines) end }
  end
  submit.submit = function(_, _, cb)
    cb(nil, { submissionId = 'sid-feedback', submission = { status = 'WRONG_ANSWER', judgeResponseContents = {
      { programmingJudgeResponseContent = { testcaseJudgeResults = {
        ['0'] = { result = 'WRONG_ANSWER', error = 'test mismatch' },
      } } },
    } } })
  end
  vim.notify = function() end
  submit.run(source_path, 'submit')
  assert(contains(rendered, '错误提示: test mismatch'),
    'Wrong Answer feedback from Pintia should be visible in the final submission window')
  float.open, submit.submit, vim.notify = old_open, old_submit, old_notify
end
do
  local cwd_workspace = sample_root .. '/cwd-submit-workspace'
  assert(workspace.write(cwd_workspace, 'statement', {
    psID = 'cwd-set', pID = 'cwd-problem', type = 'PROGRAMMING', compiler = 'GXX', title = 'CWD submit',
  }, {}, {}))
  local cwd_source = assert(io.open(cwd_workspace .. '/main.cpp', 'w'))
  cwd_source:write('int main() {}\n')
  cwd_source:close()
  local old_cwd = vim.fn.getcwd()
  vim.cmd('tcd ' .. vim.fn.fnameescape(cwd_workspace))
  local original_float_open, original_submit = float.open, submit.submit
  local captured_submit
  float.open = function() return { set = function() end } end
  submit.submit = function(opts) captured_submit = opts end
  submit.run(nil, 'submit')
  assert(captured_submit and captured_submit.file_path == cwd_workspace .. '/main.cpp',
    'submit should find the local source from cwd when the current buffer is outside the workspace')
  float.open, submit.submit = original_float_open, original_submit
  vim.cmd('tcd ' .. vim.fn.fnameescape(old_cwd))
end
do
  local link_submit_ws = sample_root .. '/linked-submit-workspace'
  local external_submit_source = sample_root .. '/external-submit.cpp'
  assert(workspace.write(link_submit_ws, 'statement', { psID = 'set-submit', pID = 'problem-submit' }, {}, {}))
  local external_file = assert(io.open(external_submit_source, 'w'))
  external_file:write('int main() {}\n')
  external_file:close()
  local linked_submit_source = link_submit_ws .. '/main.cpp'
  assert(vim.uv.fs_symlink(external_submit_source, linked_submit_source))
  local submit_notice
  vim.notify = function(message) submit_notice = message end
  submission_window_opened = false
  submit.run(linked_submit_source, 'submit')
  assert(not submission_window_opened and submit_notice:find('拒绝提交工作区之外', 1, true),
    'remote submit should refuse to read and upload source symlinks outside the workspace')
  local submit_error
  submit.submit({ file_path = linked_submit_source }, nil, function(err) submit_error = err end)
  assert(submit_error and submit_error.message:find('拒绝提交工作区之外', 1, true),
    'the submit API should independently enforce workspace source boundaries')
  vim.notify = original_remote_notify
end
float.open, vim.notify = original_remote_float, original_remote_notify
vim.api.nvim_set_current_buf(previous_buf)
local original_public_sets, original_my_sets, original_select = api.problem_sets, api.my_problem_sets, picker.select
local merged_picker
api.problem_sets = function(cb)
  cb(nil, { { id = 'public', name = 'Public' }, { id = 'shared', name = 'Shared' } })
end
api.my_problem_sets = function(cb, include_ended)
  assert(not include_ended, 'main picker should only include active personal sets')
  cb(nil, { { id = 'private', name = 'Private' }, { id = 'private', name = 'Private duplicate' }, { id = 'shared', name = 'Shared' } })
end
picker.select = function(opts) merged_picker = opts end
pintia.problem_sets()
assert(#merged_picker.items == 3, 'main picker should merge and de-duplicate public and personal sets')
assert(merged_picker.items[1].label:find('★', 1, true), 'personal sets should be visibly marked')
local original_notify = vim.notify
local messages = {}
vim.notify = function(message) messages[#messages + 1] = message end
api.problem_sets = function(cb) cb(nil, { { id = 'public', name = 'Public' } }) end
api.my_problem_sets = function(cb) cb({ message = '401 expired' }) end
pintia.problem_sets()
assert(#merged_picker.items == 1 and merged_picker.items[1].data.psID == 'public', 'personal API errors must not hide public sets')
assert(messages[1]:find('401 expired', 1, true))
do
  local old_public, old_personal, old_select, old_relogin = api.problem_sets, api.my_problem_sets, picker.select, pintia.try_auto_relogin
  local personal_calls, refreshed
  api.problem_sets = function(cb) cb(nil, { { id = 'public', name = 'Public' } }) end
  api.my_problem_sets = function(cb)
    personal_calls = (personal_calls or 0) + 1
    if personal_calls == 1 then cb({ code = 401, message = 'expired' })
    else cb(nil, { { id = 'private', name = 'Private' } }) end
  end
  picker.select = function(opts) refreshed = opts end
  pintia.try_auto_relogin = function(cb)
    vim.schedule(function() cb(true) end)
    return true
  end
  pintia.problem_sets()
  assert(vim.wait(1000, function() return refreshed ~= nil end, 10)
    and personal_calls == 2 and #refreshed.items == 2,
    'expired personal-set requests should retry after a successful automatic re-login')
  api.problem_sets, api.my_problem_sets, picker.select, pintia.try_auto_relogin = old_public, old_personal, old_select, old_relogin
end
api.problem_sets = function(cb) cb({ message = 'offline' }) end
api.my_problem_sets = function(cb) cb({ message = 'offline' }) end
pintia.problem_sets()
assert(messages[#messages]:find('题集加载失败，请检查网络', 1, true),
  'an empty catalogue caused by request failures should explain the failure instead of claiming no sets exist')
vim.notify = original_notify
local original_summaries, original_problem_list = api.problem_summaries, api.problem_list
api.problem_summaries = function(_, cb)
  cb(nil, { PROGRAMMING = { total = 201 }, CODE_COMPLETION = { total = 1 }, MULTIPLE_FILE = { total = 1 } })
end
favorites.toggle({ psID = 'other-set', pID = 'PROGRAMMING', title = 'Unrelated' })
favorites.toggle({ psID = 'set-all-types', pID = 'PROGRAMMING', title = 'Favorited here' })
api.problem_list = function(_, page, _, cb, problem_type)
  if page == 0 then
    cb(nil, { { id = problem_type, title = problem_type, label = 'A' } })
  else
    cb(nil, problem_type == 'PROGRAMMING' and { { id = 'second-page', title = 'Second page', label = 'B' } } or {})
  end
end
pintia.problems('set-all-types', 'All types')
assert(#merged_picker.items == 3, 'problem picker should include programming, function, and multi-file problem types')
assert(contains(vim.tbl_map(function(item) return item.label end, merged_picker.items), '[多文件题]'))
assert(merged_picker.items[1].label:find('★', 1, true) and not merged_picker.items[2].label:find('★', 1, true),
  'favorite stars should be scoped to both problem set and problem ID')
assert(type(merged_picker.fetch_page) == 'function', 'large problem sets should expose lazy pagination')
local second_page, second_page_max
merged_picker.fetch_page(2, function(items, max_page) second_page, second_page_max = items, max_page end)
assert(second_page_max == 2 and #second_page == 1 and second_page[1].data.pID == 'second-page',
  'problem pagination should fetch only the requested page across supported types')
do
  local first, reopened, requested_page
  local old_select, old_summaries, old_problem_list = picker.select, api.problem_summaries, api.problem_list
  picker.select = function(opts)
    if first then reopened = opts else first = opts end
  end
  api.problem_summaries = function(_, cb)
    cb(nil, { PROGRAMMING = { total = 401 } })
  end
  api.problem_list = function(_, page, _, cb, problem_type)
    requested_page = page
    cb(nil, problem_type == 'PROGRAMMING' and { { id = 'bookmark-from-list', title = 'Bookmarked from list', label = 'C' } } or {})
  end
  pintia.problems('set-bookmark', 'Bookmark set', 2)
  assert(first.page == 2 and requested_page == 1,
    'reopened problem pickers should fetch and label the requested page')
  first.actions[1].on_select(first.items[1], 3)
  assert(reopened.page == 3 and reopened.items[1].label:find('★', 1, true),
    'the problem picker should bookmark an item and preserve its current page')
  favorites.toggle({ psID = 'set-bookmark', pID = 'bookmark-from-list' })
  picker.select, api.problem_summaries, api.problem_list = old_select, old_summaries, old_problem_list
end
api.problem_summaries, api.problem_list = original_summaries, original_problem_list
favorites.toggle({ psID = 'other-set', pID = 'PROGRAMMING' })
favorites.toggle({ psID = 'set-all-types', pID = 'PROGRAMMING' })
local last_picker = merged_picker
local problem_list_notice
vim.notify = function(message) problem_list_notice = message end
api.problem_summaries = function(_, cb) cb(nil, { PROGRAMMING = { total = 1 } }) end
api.problem_list = function(_, _, _, cb) cb({ message = 'temporary failure' }) end
pintia.problems('set-unavailable', 'Unavailable')
assert(problem_list_notice:find('题目列表加载失败', 1, true) and merged_picker == last_picker,
  'an unavailable first page should report a loading error instead of claiming the set is empty')
api.problem_summaries, api.problem_list = original_summaries, original_problem_list
vim.notify = original_notify
local original_float_open, original_submit_poll = float.open, submit.poll
local watch_lines
float.open = function(opts)
  watch_lines = opts.lines
  return { set = function(lines) watch_lines = lines end }
end
submit.poll = function(_, _, _, cb)
  cb({ message = 'judge poll timed out' }, { submission = { status = 'JUDGING' } })
end
pintia.watch('sid-timeout')
assert(table.concat(watch_lines, '\n'):find('judge poll timed out', 1, true), 'watch must display poll errors even when partial results exist')
submit.poll, float.open = original_submit_poll, original_float_open
do
  local original_try, original_poll, original_open = pintia.try_auto_relogin, submit.poll, float.open
  local calls = 0
  float.open = function(opts)
    watch_lines = opts.lines
    return { set = function(lines) watch_lines = lines end, close = function() end }
  end
  submit.poll = function(_, _, _, cb)
    calls = calls + 1
    if calls == 1 then
      cb({ code = 401, message = 'HTTP 401' })
    else
      cb(nil, { submission = { status = 'ACCEPTED' } })
    end
  end
  pintia.try_auto_relogin = function(cb)
    vim.schedule(function() cb(true) end)
    return true
  end
  pintia.watch('sid-auth')
  assert(vim.wait(1000, function() return calls == 2 end, 10)
    and table.concat(watch_lines, '\n'):find('AC 答案正确', 1, true),
    'watch should resume the same submission after a successful automatic re-login')
  pintia.try_auto_relogin, submit.poll, float.open = original_try, original_poll, original_open
end
local custom_watch
float.open = function(opts) return { set = function() end } end
submit.poll = function(_, custom) custom_watch = custom end
pintia.register_commands()
vim.api.nvim_cmd({ cmd = 'PintiaWatch', args = { 'sid-custom', 'custom' } }, {})
assert(custom_watch == true, 'the watch command should select the custom-test result endpoint')
submit.poll, float.open = original_submit_poll, original_float_open
picker.select = original_select
api.problem_sets, api.my_problem_sets = original_public_sets, original_my_sets
local range_picker, personal_picker
local select_picker = picker.select
local list_my_sets = api.my_problem_sets
picker.select = function(opts)
  if opts.title == '选择题集范围' then
    range_picker = opts
    opts.on_select(opts.items[2])
  else
    personal_picker = opts
  end
end
api.my_problem_sets = function(cb, include_ended)
  assert(include_ended == true, 'the historical-set choice should request ended sets')
  cb(nil, { { id = 'past', name = 'Past set' }, { id = 'past', name = 'Duplicate' } })
end
pintia.my_problem_sets()
assert(range_picker.items[2].data.include_ended and personal_picker.title == '我加入的全部题集'
  and #personal_picker.items == 1,
  'personal set browsing should use the configured picker for its range and results')
picker.select, api.my_problem_sets = select_picker, list_my_sets
local load_session = api.load_session
api.load_session = function() return nil end
local no_session_notice
vim.notify = function(message) no_session_notice = message end
local picker_before_login = false
picker.select = function() picker_before_login = true end
pintia.my_problem_sets()
assert(not picker_before_login and no_session_notice:find(':PintiaLogin', 1, true),
  'personal problem set browsing should explain login is required before showing its picker')
config.setup({ workdir = sample_root, session_file = sample_root .. '/session.json', command_prefix = 'PTA' })
pintia.my_problem_sets()
assert(no_session_notice:find(':PTALogin', 1, true), 'login hints should respect the configured command prefix')
config.setup({ workdir = sample_root, session_file = sample_root .. '/session.json', command_prefix = 'Pintia' })
picker.select, api.load_session, vim.notify = select_picker, load_session, original_notify
vim.fn.mkdir(sample_root .. '/samples', 'p')
for path, contents in pairs({
  [sample_root .. '/samples/1.in'] = 'first\r\n',
  [sample_root .. '/samples/1.out'] = 'answer 1\r\n',
  [sample_root .. '/samples/3.in'] = 'third\r\n',
  [sample_root .. '/samples/3.out'] = 'answer 3\r\n',
  [sample_root .. '/samples/100.in'] = 'hundred\r\n',
  [sample_root .. '/samples/100.out'] = 'answer 100\r\n',
}) do
  local file = assert(io.open(path, 'w'))
  file:write(contents)
  file:close()
end
local samples = workspace.read_samples(sample_root)
assert(#samples == 3, 'sample files after a deleted sample number and sample 99 must still load')
assert(samples[2].name == '样例 3' and samples[2].input == 'third\n')
assert(samples[3].name == '样例 100' and samples[3].input == 'hundred\n')
local unreadable_workspace = sample_root .. '/unreadable-sample'
local unreadable_sample = unreadable_workspace .. '/samples/1.in'
vim.fn.mkdir(unreadable_workspace .. '/samples', 'p')
local unreadable_fd = assert(io.open(unreadable_sample, 'w'))
unreadable_fd:write('keep existing sample')
unreadable_fd:close()
vim.fn.setfperm(unreadable_sample, '---------')
local preserve_ok = workspace.write(unreadable_workspace, 'statement', { psID = 'set', pID = 'problem' }, {
  { input = 'replacement', output = 'new output' },
}, {})
assert(preserve_ok, 're-pulling a workspace should tolerate an existing unreadable sample')
vim.fn.setfperm(unreadable_sample, 'rw-------')
local preserved_fd = assert(io.open(unreadable_sample, 'r'))
assert(preserved_fd:read('*a') == 'keep existing sample', 're-pulling must never replace an existing unreadable sample')
preserved_fd:close()
local incomplete_samples_dir = qa_data .. '/incomplete-samples'
vim.fn.mkdir(incomplete_samples_dir .. '/samples', 'p')
local orphan_input = assert(io.open(incomplete_samples_dir .. '/samples/2.in', 'w'))
orphan_input:write('input')
orphan_input:close()
local orphan_output = assert(io.open(incomplete_samples_dir .. '/samples/4.out', 'w'))
orphan_output:write('output')
orphan_output:close()
local incomplete_samples = workspace.read_samples(incomplete_samples_dir)
assert(#incomplete_samples == 2 and incomplete_samples[1].missing_output and incomplete_samples[2].missing_input,
  'sample discovery should report both kinds of unmatched input/output files')
do
  local linked_sample_dir = qa_data .. '/linked-samples'
  local outside_sample = qa_data .. '/outside-sample.out'
  vim.fn.mkdir(linked_sample_dir .. '/samples', 'p')
  local outside_fd = assert(io.open(outside_sample, 'w'))
  outside_fd:write('outside answer')
  outside_fd:close()
  local input_fd = assert(io.open(linked_sample_dir .. '/samples/1.in', 'w'))
  input_fd:write('input')
  input_fd:close()
  assert(vim.uv.fs_symlink(outside_sample, linked_sample_dir .. '/samples/1.out'))
  local linked_samples = workspace.read_samples(linked_sample_dir)
  assert(#linked_samples == 1 and linked_samples[1].missing_output and linked_samples[1].output == '',
    'sample reads must reject symbolic links that could point outside a workspace')
end
local padded_samples_dir = qa_data .. '/padded-samples'
vim.fn.mkdir(padded_samples_dir .. '/samples', 'p')
local padded_input = assert(io.open(padded_samples_dir .. '/samples/001.in', 'w'))
padded_input:write('padded')
padded_input:close()
local padded_output = assert(io.open(padded_samples_dir .. '/samples/001.out', 'w'))
padded_output:write('answer')
padded_output:close()
local padded_samples = workspace.read_samples(padded_samples_dir)
assert(#padded_samples == 1 and padded_samples[1].name == '样例 001' and padded_samples[1].input == 'padded',
  'sample discovery should open files whose numeric indices include leading zeroes')
do
  local save_dir = qa_data .. '/save-failure-workspace'
  vim.fn.mkdir(save_dir, 'p')
  local save_path = save_dir .. '/main.cpp'
  local save_buf = vim.fn.bufadd(save_path)
  vim.api.nvim_buf_set_lines(save_buf, 0, -1, false, { 'int main() {}' })
  vim.bo[save_buf].modified = true
  local original_vim_cmd = vim.cmd
  vim.cmd = function(command)
    if command == 'silent noautocmd update' then error('simulated disk write failure') end
    return original_vim_cmd(command)
  end
  local saved, save_failures = workspace.save_modified(save_dir, save_path)
  vim.cmd = original_vim_cmd
  assert(#saved == 0 and #save_failures == 1 and vim.bo[save_buf].modified,
    'failed buffer writes must be reported and must not be treated as saved')
  vim.cmd = original_vim_cmd
  vim.bo[save_buf].readonly = true
  local readonly_saved, readonly_failures = workspace.save_modified(save_dir, save_path)
  assert(#readonly_saved == 0 and #readonly_failures == 1
    and readonly_failures[1].error == 'buffer is read-only',
    'read-only modified workspace buffers must block submits instead of silently using stale disk content')
  vim.api.nvim_buf_delete(save_buf, { force = true })
end
assert(workspace.extract_driver({ content = '```cpp\nint main() { return 0; }\n```' }) == 'int main() { return 0; }',
  'driver extraction must handle code blocks without the optional heading')
assert(workspace.url_for({ problemSetId = 'set', id = 'p', type = 'PROGRAMMING' }):find('/type/7?', 1, true)
  and workspace.url_for({ problemSetId = 'set', id = 'p', type = 'CODE_COMPLETION' }):find('/type/6?', 1, true)
  and workspace.url_for({ problemSetId = 'set', id = 'p', type = 'MULTIPLE_FILE' }):find('/type/9?', 1, true),
  'problem URLs should use the Pintia route assigned to each problem type')
assert(workspace.url_for({ problemSetId = 'set', id = 'p', type = 'ESSAY' }) == 'https://pintia.cn/problem-sets/set',
  'unknown problem types should link to their set instead of a wrong programming route')
do
  local long_slug = vim.fn.fnamemodify(workspace.dir_for('set', {
    problemSetId = 'set', id = 'p', label = string.rep('😀', 24), title = string.rep('😀', 60),
  }), ':t')
  assert(#long_slug <= 240 and vim.fn.strchars(long_slug) > 0,
    'long non-BMP problem titles should fit a safe filesystem component without splitting UTF-8 characters')
  local original_has = vim.fn.has
  vim.fn.has = function(feature) return feature == 'win32' and 1 or original_has(feature) end
  local windows_slug = vim.fn.fnamemodify(workspace.dir_for('set', {
    problemSetId = 'set', id = 'p', title = 'CON',
  }), ':t')
  vim.fn.has = original_has
  assert(windows_slug ~= 'CON', 'Windows workspace folder names must avoid reserved device names')
end
assert(not workspace.dir_for('Set\nName', { problemSetId = 'set', label = 'A1', title = 'Problem\nTitle' }):find('[\r\n]'),
  'problem titles and set names should not inject line breaks into workspace paths')
local ws_dir = sample_root .. '/problem-workspace'
vim.fn.mkdir(ws_dir, 'p')
local metadata = assert(io.open(ws_dir .. '/meta.json', 'w'))
metadata:write(vim.json.encode({ psID = 'set-1', pID = 'problem-1' }))
metadata:close()
local source = assert(io.open(ws_dir .. '/main.cpp', 'w'))
source:write('int main() {}\n')
source:close()
local source_buf = vim.fn.bufadd(ws_dir .. '/main.cpp')
vim.fn.bufload(source_buf)
vim.api.nvim_set_current_buf(source_buf)
pintia.remote_test()
local remote_input_buf = vim.api.nvim_get_current_buf()
local esc_normal, esc_insert = false, false
for _, map in ipairs(vim.api.nvim_buf_get_keymap(remote_input_buf, 'n')) do
  if map.lhs == '<Esc>' then esc_normal = true end
end
for _, map in ipairs(vim.api.nvim_buf_get_keymap(remote_input_buf, 'i')) do
  if map.lhs == '<Esc>' then esc_insert = true end
end
assert(esc_normal and esc_insert, 'remote test input should close with Esc in normal and insert modes')
vim.api.nvim_win_close(vim.api.nvim_get_current_win(), true)
vim.api.nvim_buf_delete(remote_input_buf, { force = true })
vim.api.nvim_set_current_buf(source_buf)
assert(workspace.find(ws_dir) and workspace.find(ws_dir .. '/main.cpp'), 'workspace lookup must accept both directory and file paths')
local listed_workspace = false
for _, listed in ipairs(workspace.list()) do
  if listed.dir == ws_dir then listed_workspace = true end
end
assert(listed_workspace, 'workspace listing must discover nested metadata')
do
  local linked_problem = { problemSetId = 'linked-set', id = 'linked-problem', label = 'A1', title = 'Linked source',
    type = 'PROGRAMMING', score = 10, content = '', problemConfig = { programmingProblemConfig = {} } }
  local linked_problem_dir = workspace.dir_for(nil, linked_problem)
  vim.fn.mkdir(linked_problem_dir, 'p')
  local external_starter = sample_root .. '/external-starter.cpp'
  local starter_file = assert(io.open(external_starter, 'w'))
  starter_file:write('preserve this source')
  starter_file:close()
  assert(vim.uv.fs_symlink(external_starter, linked_problem_dir .. '/main.cpp'))
  local original_problem_api = api.problem
  api.problem = function(_, _, cb) cb(nil, linked_problem) end
  local pull_notice
  local notify_for_pull = vim.notify
  vim.notify = function(message) pull_notice = message end
  pintia.pull_cmd(linked_problem.problemSetId, linked_problem.id)
  api.problem, vim.notify = original_problem_api, notify_for_pull
  local preserved_starter = assert(io.open(external_starter, 'r'))
  assert(preserved_starter:read('*a') == 'preserve this source' and pull_notice:find('拒绝在工作区之外', 1, true),
    'pulling a problem should never overwrite a source symlink that points outside its workspace: ' .. tostring(pull_notice))
  preserved_starter:close()
  vim.api.nvim_set_current_buf(source_buf)
end
do
  local linked_source_ws = sample_root .. '/linked-source-workspace'
  local external_source = sample_root .. '/external-source.cpp'
  vim.fn.mkdir(linked_source_ws, 'p')
  local external_file = assert(io.open(external_source, 'w'))
  external_file:write('int main() {}\n')
  external_file:close()
  assert(vim.uv.fs_symlink(external_source, linked_source_ws .. '/main.cpp'))
  assert(workspace.find_source(linked_source_ws) == nil,
    'workspace source discovery should ignore source symlinks that escape the workspace')
  local metadata_target = assert(io.open(external_source .. '.json', 'w'))
  metadata_target:write(vim.json.encode({ psID = 'external', pID = 'external' }))
  metadata_target:close()
  assert(vim.uv.fs_symlink(external_source .. '.json', linked_source_ws .. '/meta.json'))
  assert(workspace.find(linked_source_ws) == nil, 'workspace discovery should ignore metadata symlinks')
  local linked_buf = vim.fn.bufadd(linked_source_ws .. '/main.cpp')
  vim.fn.bufload(linked_buf)
  vim.api.nvim_buf_set_lines(linked_buf, 0, -1, false, { 'int main() { return 1; }' })
  vim.bo[linked_buf].modified = true
  assert(#workspace.save_modified(linked_source_ws) == 0, 'saving a workspace should not follow source symlinks outside its root')
  local preserved_external = assert(io.open(external_source, 'r'))
  assert(preserved_external:read('*a') == 'int main() {}\n', 'external source files must remain untouched')
  preserved_external:close()
  vim.api.nvim_buf_delete(linked_buf, { force = true })
end
vim.fn.mkdir(ws_dir .. '/samples', 'p')
local edited_sample = assert(io.open(ws_dir .. '/samples/1.out', 'w'))
edited_sample:write('user expected output\n')
edited_sample:close()
assert(workspace.write(ws_dir, 'updated statement', { psID = 'set-1', pID = 'problem-1' }, {
  { input = 'remote input\n', output = 'remote output\n' },
}))
local preserved_sample = assert(io.open(ws_dir .. '/samples/1.out', 'r'))
assert(preserved_sample:read('*a') == 'user expected output\n', 'pulling again must preserve edited sample answers')
preserved_sample:close()
assert(workspace.write(ws_dir, 'statement', { psID = 'set-1', pID = 'problem-1' }, {}, {
  ['src/h_adder.v'] = 'module h_adder; endmodule\n',
}))
local file_picker
local original_file_picker = picker.select
picker.select = function(opts) file_picker = opts end
pintia.files()
local nested_item
for _, item in ipairs(file_picker.items) do
  if item.label == 'src/h_adder.v' then nested_item = item end
end
assert(nested_item, 'workspace file picker should expose nested files')
file_picker.on_select(nested_item)
assert(vim.api.nvim_buf_get_name(0) == nested_item.data, 'selecting a workspace file should open it')
vim.api.nvim_set_current_buf(source_buf)
picker.select = original_file_picker
local nested_ws_dir = sample_root .. '/nested-workspace'
vim.fn.mkdir(nested_ws_dir .. '/src', 'p')
local nested_source = assert(io.open(nested_ws_dir .. '/src/h_adder.v', 'w'))
nested_source:write('module h_adder; endmodule\n')
nested_source:close()
assert(workspace.find_source(nested_ws_dir) == nested_ws_dir .. '/src/h_adder.v', 'workspace discovery must find nested multi-file sources')
local glob_char_dir = sample_root .. '/problem [demo]'
vim.fn.mkdir(glob_char_dir .. '/samples', 'p')
local glob_source = assert(io.open(glob_char_dir .. '/main.cpp', 'w'))
glob_source:write('int main() {}\n')
glob_source:close()
local glob_input = assert(io.open(glob_char_dir .. '/samples/1.in', 'w'))
glob_input:write('path safe')
glob_input:close()
assert(workspace.find_source(glob_char_dir) == glob_char_dir .. '/main.cpp'
  and workspace.read_samples(glob_char_dir)[1].input == 'path safe',
  'workspace paths containing glob metacharacters should still resolve source and samples')
local build_only_dir = sample_root .. '/build-only-workspace'
vim.fn.mkdir(build_only_dir .. '/.pintia-build', 'p')
local generated_source = assert(io.open(build_only_dir .. '/.pintia-build/completion.cpp', 'w'))
generated_source:write('generated')
generated_source:close()
assert(workspace.find_source(build_only_dir) == nil, 'generated build sources must not become user sources')
local sql_ws = sample_root .. '/sql-workspace'
vim.fn.mkdir(sql_ws, 'p')
local sql_file = assert(io.open(sql_ws .. '/answer.sql', 'w'))
sql_file:write('SELECT 1;\n')
sql_file:close()
assert(workspace.find_source(sql_ws) == sql_ws .. '/answer.sql' and api.language_of(sql_ws .. '/answer.sql') == 'SQL (SQL)',
  'SQL files should be discoverable for remote submission')
local safe_ok, safe_err = workspace.write(ws_dir, 'statement', { psID = 'set-1', pID = 'problem-1' }, {}, {
  ['../../outside.txt'] = 'must not escape the workspace',
})
assert(not safe_ok and safe_err:find('unsafe', 1, true), 'server-provided files must not escape the workspace')
do
  local nul_path_ok = workspace.write(ws_dir, 'statement', { psID = 'set-1', pID = 'problem-1' }, {}, {
    ['initial\0.cpp'] = 'invalid filename',
  })
  assert(not nul_path_ok, 'server-provided filenames with control bytes must be rejected')
  local original_has = vim.fn.has
  vim.fn.has = function(feature) return feature == 'win32' and 1 or original_has(feature) end
  local stream_path_ok = workspace.write(ws_dir, 'statement', { psID = 'set-1', pID = 'problem-1' }, {}, {
    ['nested/source:private.cpp'] = 'alternate data stream',
  })
  local device_path_ok = workspace.write(ws_dir, 'statement', { psID = 'set-1', pID = 'problem-1' }, {}, {
    ['CON.txt'] = 'reserved Windows device name',
  })
  local trailing_path_ok = workspace.write(ws_dir, 'statement', { psID = 'set-1', pID = 'problem-1' }, {}, {
    ['name. '] = 'ambiguous Windows filename',
  })
  vim.fn.has = original_has
  assert(not stream_path_ok and not device_path_ok and not trailing_path_ok,
    'Windows alternate streams, device names, and trailing dots/spaces in server-provided paths must be rejected')
end
local outside_dir = sample_root .. '/outside'
vim.fn.mkdir(outside_dir, 'p')
local symlink_ok = vim.uv.fs_symlink(outside_dir, ws_dir .. '/escape', { dir = true })
if symlink_ok then
  local linked_parent = sample_root .. '/linked-set-dir'
  assert(vim.uv.fs_symlink(outside_dir, linked_parent, { dir = true }))
  local parent_write = workspace.write(linked_parent .. '/problem', 'statement',
    { psID = 'set-link', pID = 'problem-link' }, {}, {})
  assert(not parent_write and vim.fn.filereadable(outside_dir .. '/problem/statement.md') == 0,
    'workspace creation must reject a symlinked problem-set parent')
  vim.fn.delete(linked_parent)
  local linked_workspace = sample_root .. '/linked-workspace-dir'
  assert(vim.uv.fs_symlink(outside_dir, linked_workspace, { dir = true }))
  local workspace_write = workspace.write(linked_workspace, 'statement',
    { psID = 'set-link', pID = 'problem-link' }, {}, {})
  assert(not workspace_write, 'workspace creation must reject a symlink at the problem directory itself')
  vim.fn.delete(linked_workspace)
  local symlink_write, symlink_error = workspace.write(ws_dir, 'statement', { psID = 'set-1', pID = 'problem-1' }, {}, {
    ['escape/secret.txt'] = 'must remain outside',
  })
  assert(not symlink_write and symlink_error:find('outside root', 1, true), 'symlinked paths must not escape the workspace')
  local protected_statement = outside_dir .. '/statement-target.md'
  local target_file = assert(io.open(protected_statement, 'w'))
  target_file:write('keep this content')
  target_file:close()
  vim.fn.delete(ws_dir .. '/statement.md')
  local statement_link = vim.uv.fs_symlink(protected_statement, ws_dir .. '/statement.md')
  if statement_link then
    local statement_write = workspace.write(ws_dir, 'overwrite attempt', { psID = 'set-1', pID = 'problem-1' }, {}, {})
    assert(not statement_write, 'statement symlinks must not redirect workspace writes outside the root')
    local preserved = assert(io.open(protected_statement, 'r'))
    assert(preserved:read('*a') == 'keep this content', 'statement symlinks must leave outside files untouched')
    preserved:close()
    vim.fn.delete(ws_dir .. '/statement.md')
  end
  local original_source = assert(io.open(ws_dir .. '/main.cpp', 'r'))
  local source_before_link = original_source:read('*a')
  original_source:close()
  assert(vim.uv.fs_symlink(ws_dir .. '/main.cpp', ws_dir .. '/statement.md'))
  local internal_link_write = workspace.write(ws_dir, 'overwrite attempt', { psID = 'set-1', pID = 'problem-1' }, {}, {})
  local source_after_link = assert(io.open(ws_dir .. '/main.cpp', 'r'))
  assert(not internal_link_write and source_after_link:read('*a') == source_before_link,
    'statement symlinks must not overwrite another file even when the target stays inside the workspace')
  source_after_link:close()
  vim.fn.delete(ws_dir .. '/statement.md')
  local linked_samples_ws = sample_root .. '/linked-samples-write-workspace'
  assert(workspace.write(linked_samples_ws, 'statement', { psID = 'set-link', pID = 'sample-write' }, {}, {}))
  vim.fn.delete(linked_samples_ws .. '/samples', 'rf')
  local linked_samples = vim.uv.fs_symlink(outside_dir, linked_samples_ws .. '/samples', { dir = true })
  if linked_samples then
    local sample_write = workspace.write(linked_samples_ws, 'statement', { psID = 'set-link', pID = 'sample-write' }, {
      { input = 'outside', output = 'outside' },
    }, {})
    assert(not sample_write, 'samples directory symlinks must not redirect remote sample writes outside the root')
    vim.fn.delete(linked_samples_ws .. '/samples')
  end
end
local sample_link_ws = sample_root .. '/sample-link-workspace'
assert(workspace.write(sample_link_ws, 'statement', { psID = 'set-link', pID = 'problem-link' }, {}, {}))
local sample_link_outside = sample_root .. '/sample-link-outside'
vim.fn.mkdir(sample_link_outside, 'p')
vim.fn.delete(sample_link_ws .. '/samples', 'rf')
assert(vim.uv.fs_symlink(sample_link_outside, sample_link_ws .. '/samples', { dir = true }))
local link_source = assert(io.open(sample_link_ws .. '/main.cpp', 'w'))
link_source:write('int main(){}\n')
link_source:close()
local link_buf = vim.fn.bufadd(sample_link_ws .. '/main.cpp')
vim.fn.bufload(link_buf)
vim.api.nvim_set_current_buf(link_buf)
local sample_notice
local notify_for_sample = vim.notify
vim.notify = function(message) sample_notice = message end
pintia.new_sample()
vim.notify = notify_for_sample
assert(vim.fn.isdirectory(sample_link_outside) == 1 and #vim.fn.readdir(sample_link_outside) == 0
  and sample_notice:find('工作区之外', 1, true), 'new sample creation must reject a samples symlink that escapes its workspace')
vim.api.nvim_set_current_buf(source_buf)
do
  local padded_workspace = sample_root .. '/padded-sample-workspace'
  assert(workspace.write(padded_workspace, 'statement', { psID = 'set-padded', pID = 'problem-padded' }, {}, {}))
  vim.fn.mkdir(padded_workspace .. '/samples', 'p')
  for _, path in ipairs({ padded_workspace .. '/samples/001.in', padded_workspace .. '/samples/001.out' }) do
    local file = assert(io.open(path, 'w'))
    file:write('existing')
    file:close()
  end
  local padded_source = assert(io.open(padded_workspace .. '/main.cpp', 'w'))
  padded_source:write('int main() {}\n')
  padded_source:close()
  vim.cmd('tabnew')
  local padded_buf = vim.fn.bufadd(padded_workspace .. '/main.cpp')
  vim.fn.bufload(padded_buf)
  vim.api.nvim_set_current_buf(padded_buf)
  pintia.new_sample()
  assert(vim.fn.filereadable(padded_workspace .. '/samples/2.in') == 1
    and vim.fn.filereadable(padded_workspace .. '/samples/2.out') == 1,
    'new samples should skip numeric indices that exist with leading zeroes')
  vim.cmd('tabclose!')
  vim.api.nvim_set_current_buf(source_buf)
end
do
  local unsafe_build_workspace = sample_root .. '/unsafe-build-workspace'
  local unsafe_build_target = sample_root .. '/unsafe-build-target'
  vim.fn.mkdir(unsafe_build_workspace, 'p')
  vim.fn.mkdir(unsafe_build_target, 'p')
  assert(vim.uv.fs_symlink(unsafe_build_target, unsafe_build_workspace .. '/.pintia-build', { dir = true }))
  local build_dir, build_error = workspace.prepare_build_dir(unsafe_build_workspace)
  assert(not build_dir and build_error:find('outside workspace', 1, true), 'workspace helper should reject symlink build directories')
  local runner_message
  assert(not runner.run({ ws_dir = unsafe_build_workspace, file_path = ws_dir .. '/main.cpp', language = 'Python', tests = {} }, {
    on_done = function(_, message) runner_message = message end,
  }))
  assert(runner_message and runner_message:find('无法安全使用本地构建目录', 1, true),
    'runner should reject a build-directory symlink before invoking a compiler')
  local linked_artifact_workspace = sample_root .. '/linked-build-artifact-workspace'
  vim.fn.mkdir(linked_artifact_workspace .. '/.pintia-build', 'p')
  assert(vim.uv.fs_symlink(unsafe_build_target, linked_artifact_workspace .. '/.pintia-build/program'))
  local safe_build_dir, artifact_error = workspace.prepare_build_dir(linked_artifact_workspace)
  assert(not safe_build_dir and artifact_error:find('symbolic link', 1, true),
    'build preparation should refuse linked compiler output targets')
end
local ws_meta = assert(io.open(ws_dir .. '/meta.json', 'r'))
local original_meta = vim.json.decode(ws_meta:read('*a'))
ws_meta:close()
local configured_meta = vim.tbl_extend('force', original_meta, { type = 'PROGRAMMING', compiler = 'PYTHON2', timeLimit = 1000 })
local updated_meta = assert(io.open(ws_dir .. '/meta.json', 'w'))
updated_meta:write(vim.json.encode(configured_meta))
updated_meta:close()
local py_source_path = ws_dir .. '/answer.py'
local py_source_file = assert(io.open(py_source_path, 'w'))
py_source_file:write('print(1)\n')
py_source_file:close()
local py_source_buf = vim.fn.bufadd(py_source_path)
vim.fn.bufload(py_source_buf)
vim.api.nvim_set_current_buf(py_source_buf)
local original_float_open, original_runner_run = float.open, runner.run
local local_test_options
float.open = function() return { set = function() end } end
runner.run = function(opts) local_test_options = opts end
pintia.test()
assert(local_test_options and local_test_options.language == 'Python 2', 'local test should use the problem compiler for Python files')
runner.run, float.open = original_runner_run, original_float_open
local restore_meta = assert(io.open(ws_dir .. '/meta.json', 'w'))
restore_meta:write(vim.json.encode(original_meta))
restore_meta:close()
do
  local multi_dir = sample_root .. '/multi-test-workspace'
  assert(workspace.write(multi_dir, 'statement', {
    psID = 'multi-set', pID = 'multi-problem', type = 'MULTIPLE_FILE', compiler = 'GXX', timeLimit = 1000,
    label = 'M1', title = 'Multi file',
  }, { { input = '', output = 'ok\n' } }, {}))
  for path, content in pairs({
    ['main.cpp'] = 'int helper(); int main() { return helper(); }\n',
    ['helper.cpp'] = 'int helper() { return 0; }\n',
  }) do
    local fd = assert(io.open(multi_dir .. '/' .. path, 'w'))
    fd:write(content)
    fd:close()
  end
  local multi_buf = vim.fn.bufadd(multi_dir .. '/main.cpp')
  vim.fn.bufload(multi_buf)
  vim.api.nvim_set_current_buf(multi_buf)
  local old_open, old_run = float.open, runner.run
  local opts_seen
  float.open = function() return { set = function() end } end
  runner.run = function(opts) opts_seen = opts end
  pintia.test()
  assert(opts_seen and opts_seen.language == 'C++' and #opts_seen.source_files == 2,
    'PintiaTest should route multi-file C++ workspaces through the multi-source runner')
  local meta_path = multi_dir .. '/meta.json'
  local read_meta = assert(io.open(meta_path, 'r'))
  local meta = vim.json.decode(read_meta:read('*a'))
  read_meta:close()
  local notify, old_notify = nil, vim.notify
  vim.notify = function(message) notify = message end
  meta.multipleFile = { tools = { 7, { unexpected = true }, 'MAKE' }, files = {} }
  local write_meta = assert(io.open(meta_path, 'w'))
  write_meta:write(vim.json.encode(meta))
  write_meta:close()
  opts_seen = nil
  pintia.test()
  assert(not opts_seen and notify:find('MAKE', 1, true),
    'PintiaTest should explain when a multi-file task requires a platform build tool')
  meta.multipleFile = { tools = {}, files = { { path = 'in01.txt' }, { path = 'out.txt' } } }
  write_meta = assert(io.open(meta_path, 'w'))
  write_meta:write(vim.json.encode(meta))
  write_meta:close()
  notify = nil
  pintia.test()
  assert(not opts_seen and notify:find('文件读写判题', 1, true),
    'PintiaTest should reject file-based multi-file judging rather than compare misleading stdio')
  vim.notify = old_notify
  float.open, runner.run = old_open, old_run
end
vim.api.nvim_set_current_buf(source_buf)
local original_executable = vim.fn.executable
local missing_tool_message
vim.fn.executable = function() return 0 end
assert(not runner.run({ ws_dir = ws_dir, file_path = ws_dir .. '/main.cpp', language = 'C++', tests = {} }, {
  on_done = function(_, message) missing_tool_message = message end,
}))
assert(missing_tool_message and missing_tool_message:find('缺少本地工具', 1, true), 'missing local tools should produce a readable error')
vim.fn.executable = original_executable
local original_system = vim.system
local spawn_failure_message
vim.fn.executable = function() return 1 end
vim.system = function() error('simulated process creation failure') end
assert(not runner.run({ ws_dir = ws_dir, file_path = ws_dir .. '/main.cpp', language = 'C++', tests = {} }, {
  on_done = function(_, message) spawn_failure_message = message end,
}))
assert(spawn_failure_message and spawn_failure_message:find('启动失败', 1, true), 'spawn failures should finish the run cleanly')
vim.fn.executable, vim.system = original_executable, original_system
vim.fn.executable = function() return 1 end
local mismatch_result
local runner_cwd
vim.system = function(_, opts, callback)
  runner_cwd = opts.cwd
  vim.schedule(function() callback({ code = 0, stdout = 'first\nactual value\n', stderr = '' }) end)
  return { kill = function() end }
end
assert(runner.run({ ws_dir = ws_dir, file_path = ws_dir .. '/main.py', language = 'Python', tests = {
  { input = '', output = 'first\nexpected value\n' },
} }, { on_done = function(results) mismatch_result = results[1] end }))
assert(vim.wait(1000, function() return mismatch_result ~= nil end, 10)
  and mismatch_result.diff_line == 2 and mismatch_result.expected_line == 'expected value'
  and mismatch_result.actual_line == 'actual value' and runner_cwd == ws_dir,
  'local tests should identify output differences and execute from the problem workspace')
local timeout_result
vim.system = function(_, _, callback)
  vim.schedule(function() callback({ code = 124, signal = 15, stdout = '', stderr = '' }) end)
  return { kill = function() end }
end
assert(runner.run({ ws_dir = ws_dir, file_path = ws_dir .. '/main.py', language = 'Python', tests = { { input = '', output = '' } } }, {
  on_done = function(results) timeout_result = results[1] end,
}))
assert(vim.wait(1000, function() return timeout_result ~= nil end, 10)
  and timeout_result.error:find('运行超时', 1, true), 'local process timeouts should be reported distinctly')
local clipped_result
vim.system = function(_, opts, callback)
  opts.stdout(nil, string.rep('x', 1024 * 1024 + 20))
  vim.schedule(function() callback({ code = 0 }) end)
  return { kill = function() end }
end
assert(runner.run({ ws_dir = ws_dir, file_path = ws_dir .. '/main.py', language = 'Python', tests = {
  { input = '', output = '' },
} }, { on_done = function(results) clipped_result = results[1] end }))
assert(vim.wait(1000, function() return clipped_result ~= nil end, 10)
  and clipped_result.output_truncated, 'local test output must be capped to keep runaway output from exhausting memory')
vim.fn.executable, vim.system = original_executable, original_system
do
local pending_process, first_run_done, rejected_message, cancelled_result_seen
vim.system = function(_, _, callback)
  pending_process = callback
  return { kill = function() end }
end
assert(runner.run({ ws_dir = ws_dir, file_path = ws_dir .. '/main.cpp', language = 'Python', tests = { { input = '', output = '' } } }, {
  on_done = function(_, _, cancelled) first_run_done = cancelled end,
  on_result = function() cancelled_result_seen = true end,
}))
assert(not runner.run({ ws_dir = ws_dir, file_path = ws_dir .. '/main.cpp', language = 'Python', tests = {} }, {
  on_done = function(_, message) rejected_message = message end,
}), 'runner should reject overlapping test runs')
assert(rejected_message and rejected_message:find('正在运行', 1, true))
assert(runner.cancel())
pending_process({ code = 143, stdout = '', stderr = '' })
assert(vim.wait(1000, function() return first_run_done ~= nil end, 10) and first_run_done,
  'cancelling the active test should finish it as cancelled')
assert(not cancelled_result_seen, 'cancelling a process should not misreport its termination signal as a test result')
vim.system = original_system
end
do
  if vim.fn.executable('g++') == 1 then
    local multi_dir = qa_data .. '/multi-build'
    vim.fn.mkdir(multi_dir, 'p')
    local main = assert(io.open(multi_dir .. '/main.cpp', 'w'))
    main:write('#include <iostream>\nint twice(int); int main() { std::cout << twice(21) << "\\n"; }\n')
    main:close()
    local helper = assert(io.open(multi_dir .. '/helper.cpp', 'w'))
    helper:write('int twice(int value) { return value * 2; }\n')
    helper:close()
    local build_results, build_output
    assert(runner.run({ ws_dir = multi_dir, file_path = multi_dir .. '/main.cpp', language = 'C++',
      source_files = { multi_dir .. '/helper.cpp', multi_dir .. '/main.cpp' },
      tests = { { input = '', output = '42\n' } },
    }, { on_done = function(results, output) build_results, build_output = results, output end }))
    assert(vim.wait(10000, function() return build_results ~= nil end, 10), 'multi-file C++ smoke test should complete')
    assert(not build_output and build_results[1].pass,
      'multi-file C++ local test should link helper sources and pass the sample')
  end
end
do
  local old_columns, old_lines = vim.o.columns, vim.o.lines
  vim.o.columns, vim.o.lines = 20, 10
  local picker_ok, picker_state = pcall(picker.open, { title = 'small screen', items = {}, on_select = function() end })
  assert(picker_ok and picker_state, 'built-in picker should remain openable on tiny editor dimensions')
  picker_state.close()
  local float_ok, float_state = pcall(float.open, { title = 'small screen', lines = { 'test' }, width = 76, height = 20 })
  assert(float_ok and float_state, 'result windows should remain openable on narrow editor dimensions')
  float_state.close()
  local settings_ok = pcall(require('pintia.ui.settings').open)
  assert(settings_ok, 'settings window should remain openable on narrow editor dimensions')
  assert(not vim.bo[vim.api.nvim_get_current_buf()].modifiable,
    'settings should remain a read-only menu instead of accepting accidental text edits')
  vim.api.nvim_win_close(vim.api.nvim_get_current_win(), true)
  api.load_session = function() return nil end
  assert(pcall(require('pintia.ui.dashboard').open, {}), 'dashboard should remain openable on narrow editor dimensions')
  vim.api.nvim_win_close(vim.api.nvim_get_current_win(), true)
  api.load_session = load_session
  vim.o.columns, vim.o.lines = old_columns, old_lines
end
vim.fn.delete(sample_root, 'rf')
vim.fn.delete(qa_data, 'rf')

print('pintia.nvim QA regression checks passed')
