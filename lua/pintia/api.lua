--- HTTP client for the Pintia (拼题A) JSON API.
---
--- Talks to https://pintia.cn through `curl`, with the login cookie stored in a
--- JSON file — the same `PTASession` cookie the web frontend uses. Every
--- request carries the cookie so the session survives restarts.
local config = require('pintia.config')
local storage = require('pintia.storage')

local M = {}

local function valid_session_cookie(cookie)
  return type(cookie) == 'string' and cookie:match('^PTASession=') ~= nil
    and cookie:find('[%z\1-\31\127]') == nil
end

M.base_url = 'https://pintia.cn'
M.passport_url = 'https://passport.pintia.cn'

--- Submission statuses that mean "still judging".
local PENDING_STATUSES = { WAITING = true, JUDGING = true }

--- Human-readable verdicts for a judgeResponse status.
local VERDICTS = {
  OVERRIDDEN = { short = 'VR', name = '已被覆盖' },
  WAITING = { short = 'WT', name = '等待评测' },
  JUDGING = { short = 'JG', name = '正在评测' },
  COMPILE_ERROR = { short = 'CE', name = '编译错误' },
  ACCEPTED = { short = 'AC', name = '答案正确' },
  PARTIAL_ACCEPTED = { short = 'PA', name = '部分正确' },
  PRESENTATION_ERROR = { short = 'PE', name = '格式错误' },
  WRONG_ANSWER = { short = 'WA', name = '答案错误' },
  MULTIPLE_ERROR = { short = 'ME', name = '多种错误' },
  TIME_LIMIT_EXCEEDED = { short = 'TLE', name = '运行超时' },
  MEMORY_LIMIT_EXCEEDED = { short = 'MLE', name = '内存超限' },
  NON_ZERO_EXIT_CODE = { short = 'RE', name = '非零返回' },
  SEGMENTATION_FAULT = { short = 'SG', name = '段错误' },
  FLOAT_POINT_EXCEPTION = { short = 'FE', name = '浮点错误' },
  OUTPUT_LIMIT_EXCEEDED = { short = 'OLE', name = '输出超限' },
  INTERNAL_ERROR = { short = 'IE', name = '内部错误' },
  RUNTIME_ERROR = { short = 'RE', name = '运行时错误' },
}

function M.verdict_name(status)
  if type(status) ~= 'string' or status == '' then
    return '未知'
  end
  local v = VERDICTS[status]
  return v and v.name or status
end

function M.verdict_short(status)
  if type(status) ~= 'string' or status == '' then
    return '?'
  end
  local v = VERDICTS[status]
  return v and v.short or status:sub(1, 3)
end

--- A submission is done when the queue drained (queued == -1) and the judge
--- left WAITING/JUDGING — mirrors the VS Code extension's polling condition.
function M.is_pending(result)
  if type(result) ~= 'table' then
    return true
  end
  local queued = tonumber(result.queued)
  if queued and queued >= 0 then
    return true
  end
  local submission = type(result.submission) == 'table' and result.submission or nil
  local status = submission and submission.status
  return type(status) ~= 'string' or PENDING_STATUSES[status] == true
end

-- ---------------------------------------------------------------------------
-- session storage
-- ---------------------------------------------------------------------------

function M.load_session()
  local path = config.get().session_file
  if vim.fn.filereadable(path) == 0 then
    return nil
  end
  local ok, data = pcall(function()
    local fd = io.open(path, 'r')
    local content = fd:read('*a')
    fd:close()
    return vim.json.decode(content)
  end)
  if not ok or type(data) ~= 'table' then
    return nil
  end
  -- Older versions persisted password-login credentials in plaintext. Keep
  -- only the session cookie on disk; password relogin is process-local.
  local has_legacy_credentials = data.password ~= nil or data.account ~= nil
  local needs_private_mode = vim.fn.has('win32') ~= 1 and vim.fn.getfperm(path) ~= 'rw-------'
  if has_legacy_credentials or needs_private_mode then
    data.password = nil
    data.account = nil
    if data.cookie ~= nil and not valid_session_cookie(data.cookie) then
      data.cookie = nil
    end
    local saved = storage.write_private_json(path, data)
    if not saved then
      vim.notify('pintia: 无法安全更新会话文件，请检查文件权限', vim.log.levels.ERROR)
      return nil
    end
  end
  if not valid_session_cookie(data.cookie) then
    return nil
  end
  return data
end

function M.save_session(session)
  if type(session) ~= 'table' or not valid_session_cookie(session.cookie) then
    return false, 'invalid session data'
  end
  -- A PTASession cookie authenticates as the user; preserve the previous file
  -- if writing the replacement fails or the process exits mid-write.
  return storage.write_private_json(config.get().session_file, session)
end

function M.clear_session()
  vim.fn.delete(config.get().session_file)
end

--- Stable local namespace for per-account data. Old or cookie-only sessions
--- may not have a user ID; hash the cookie instead of sharing a global bucket.
function M.account_key(session)
  session = session or M.load_session()
  if type(session) == 'table' and session.id ~= nil and tostring(session.id) ~= '' then
    return tostring(session.id)
  end
  if type(session) == 'table' and valid_session_cookie(session.cookie) then
    return 'session:' .. vim.fn.sha256(session.cookie)
  end
  return 'local'
end

-- ---------------------------------------------------------------------------
-- low level
-- ---------------------------------------------------------------------------

local function curl_base()
  return { 'curl', '-sS', '--max-time', '60', '-H', 'Accept: application/json;charset=UTF-8', '-H', 'Content-Type: application/json;charset=UTF-8', '-H', 'Accept-Language: zh-CN' }
end

local function with_cookie(argv, opts)
  local session = M.load_session()
  if session and session.cookie then
    local cookie = session.cookie:gsub('\\', '\\\\'):gsub('"', '\\"')
    if cookie:find('[\r\n]') then
      return nil, 'invalid newline in session cookie'
    end
    local path = vim.fn.tempname() .. '.curl'
    local fd, err = vim.uv.fs_open(path, 'wx', 384)
    if not fd then
      return nil, 'cannot create protected curl config: ' .. tostring(err)
    end
    local config_line = 'header = "Cookie: ' .. cookie .. '"\n'
    local written, write_err = vim.uv.fs_write(fd, config_line, 0)
    vim.uv.fs_close(fd)
    if write_err or written ~= #config_line then
      os.remove(path)
      return nil, 'cannot write protected curl config: ' .. tostring(write_err or 'short write')
    end
    opts.cookie_config_file = path
    vim.list_extend(argv, { '--config', path })
  end
  return argv
end

local function cleanup_request(opts)
  opts.headers_file = nil
  if opts.cookie_config_file then
    os.remove(opts.cookie_config_file)
    opts.cookie_config_file = nil
  end
end

local function create_private_file(path)
  local fd, err = vim.uv.fs_open(path, 'wx', 384)
  if not fd then
    return false, err
  end
  vim.uv.fs_close(fd)
  return true
end

--- JSON null decodes to vim.NIL, which is truthy in Lua and breaks string
--- concatenation, `and` chains and vim.json.encode. Convert it (recursively)
--- to real nil so callers never see it.
local function clean_nil(value)
  if value == vim.NIL then
    return nil
  end
  if type(value) == 'table' then
    if vim.islist(value) then
      local compact = {}
      for _, item in ipairs(value) do
        local cleaned = clean_nil(item)
        if cleaned ~= nil then
          compact[#compact + 1] = cleaned
        end
      end
      return compact
    end
    for key, item in pairs(value) do
      value[key] = clean_nil(item)
    end
  end
  return value
end

--- Split "<body>\n<status>" (curl -w) into its parts.
local function split_status(stdout)
  local nl = stdout:match('.*()\n')
  if not nl then
    return stdout, nil
  end
  local body = stdout:sub(1, nl - 1)
  local status = tonumber(stdout:sub(nl + 1))
  return body, status
end

--- Pintia answers plain JSON (no envelope). err is { code, error, message }.
local function unwrap(body, status)
  local ok, data = pcall(vim.json.decode, body)
  if not ok or type(data) ~= 'table' then
    if status and status >= 400 then
      return nil, { code = status, error = 'Http.' .. tostring(status), message = 'server returned HTTP ' .. status }
    end
    return nil, { code = -1, error = 'Api.InvalidResponse', message = 'unexpected (non-JSON) response' }
  end
  data = clean_nil(data)
  if status and status >= 400 then
    local body_error = type(data.error) == 'table' and data.error.message or (type(data.error) == 'string' and data.error)
    local msg = data.message or body_error or ('HTTP ' .. status)
    local code = type(data.error) == 'table' and (data.error.code or data.error.message) or nil
    return nil, { code = status, error = code or ('Http.' .. tostring(status)), message = msg }
  end
  if type(data.error) == 'table' and (data.error.code or data.error.message) then
    local code = data.error.code or 'Api.Error'
    return nil, { code = code, error = code, message = data.error.message or 'request failed' }
  end
  if type(data.error) == 'string' and data.error ~= '' then
    return nil, { code = 'Api.Error', error = 'Api.Error', message = data.error }
  end
  return clean_nil(data), nil
end

local function build_url(path, query)
  local url = path:match('^https?://') and path or (M.base_url .. path)
  if query then
    local parts = {}
    for k, v in pairs(query) do
      if v ~= nil and v ~= '' then
        parts[#parts + 1] = k .. '=' .. vim.uri_encode(tostring(v))
      end
    end
    if #parts > 0 then
      url = url .. (url:find('?', 1, true) and '&' or '?') .. table.concat(parts, '&')
    end
  end
  return url
end

local function build_argv(opts)
  local args = { '-w', '\n%{http_code}' }
  if opts.method == 'POST' then
    args[#args + 1] = '-X'
    args[#args + 1] = 'POST'
  elseif opts.method == 'DELETE' then
    args[#args + 1] = '-X'
    args[#args + 1] = 'DELETE'
  end
  if opts.body then
    -- Keep login passwords and submitted source out of curl's process argv.
    args[#args + 1] = '--data-binary'
    args[#args + 1] = '@-'
  end
  if opts.headers_file then
    args[#args + 1] = '-D'
    args[#args + 1] = opts.headers_file
  end
  args[#args + 1] = build_url(opts.path, opts.query)
  local argv = curl_base()
  vim.list_extend(argv, args)
  if opts.no_cookie then
    return argv
  end
  return with_cookie(argv, opts)
end

local function system_options(opts)
  return {
    text = true,
    stdin = opts.body and vim.json.encode(opts.body) or nil,
  }
end

--- Async request capturing response headers; cb(err, data, headers_text).
function M.request_with_headers(opts, cb)
  -- avoid vim.fn.tempname(): the caller may be in a fast event context.
  -- Windows builds set TEMP/TMP instead of TMPDIR.
  local dir = os.getenv('TMPDIR') or os.getenv('TEMP') or os.getenv('TMP') or '/tmp'
  dir = dir:gsub('[\\/]+$', '')
  local tmp = string.format('%s/pintia-headers-%d', dir, vim.uv.hrtime())
  local created, create_err = create_private_file(tmp)
  if not created then
    cb({ error = 'Http.HeaderFile', message = 'cannot create protected header file: ' .. tostring(create_err) }, nil)
    return
  end
  opts.headers_file = tmp
  local argv, build_err = build_argv(opts)
  if not argv then
    os.remove(tmp)
    cleanup_request(opts)
    cb({ error = 'Http.CurlConfig', message = build_err }, nil)
    return
  end
  local ok, spawn_err = pcall(vim.system, argv, system_options(opts), function(result)
    vim.schedule(function()
      local headers = {}
      local fd = io.open(tmp, 'r')
      if fd then
        headers = fd:read('*a') or ''
        fd:close()
      end
      os.remove(tmp)
      cleanup_request(opts)
      if result.code ~= 0 then
        cb({ code = result.code, error = 'Http.Curl', message = (result.stderr or ''):gsub('%s+$', '') }, nil)
        return
      end
      local body, status = split_status(result.stdout or '')
      local data, err = unwrap(body, status)
      cb(err, data, headers)
    end)
  end)
  if not ok then
    os.remove(tmp)
    cleanup_request(opts)
    cb({ error = 'Http.Curl', message = tostring(spawn_err) }, nil)
  end
end

--- Find the PTASession cookie in a raw Set-Cookie header dump.
function M.ptasession_from_headers(headers)
  if not headers then
    return nil
  end
  for line in headers:gmatch('[^\r\n]+') do
    local sc = line:match('^[Ss]et%-[Cc]ookie:%s*(.+)$')
    if sc then
      for part in sc:gmatch('[^;]+') do
        local kv = vim.trim(part)
        if kv:match('^PTASession=') then
          return kv .. ';'
        end
      end
    end
  end
  return nil
end

--- Async request. cb(err, data). opts: { method, path, query, body }
function M.request(opts, cb)
  local argv, build_err = build_argv(opts)
  if not argv then
    cb({ error = 'Http.CurlConfig', message = build_err }, nil)
    return
  end
  local ok, spawn_err = pcall(vim.system, argv, system_options(opts), function(result)
    vim.schedule(function()
      cleanup_request(opts)
      if result.code ~= 0 then
        cb({ code = result.code, error = 'Http.Curl', message = (result.stderr or ''):gsub('%s+$', '') }, nil)
        return
      end
      local body, status = split_status(result.stdout or '')
      local data, err = unwrap(body, status)
      cb(err, data)
    end)
  end)
  if not ok then
    cleanup_request(opts)
    cb({ error = 'Http.Curl', message = tostring(spawn_err) }, nil)
  end
end

--- Synchronous request (blocking); returns (data, err).
function M.request_sync(opts)
  local argv, build_err = build_argv(opts)
  if not argv then
    return nil, { error = 'Http.CurlConfig', message = build_err }
  end
  local ok, process = pcall(vim.system, argv, system_options(opts))
  if not ok then
    cleanup_request(opts)
    return nil, { error = 'Http.Curl', message = tostring(process) }
  end
  local wait_ok, result = pcall(function() return process:wait() end)
  if not wait_ok then
    cleanup_request(opts)
    return nil, { error = 'Http.Curl', message = tostring(result) }
  end
  cleanup_request(opts)
  if result.code ~= 0 then
    return nil, { code = result.code, error = 'Http.Curl', message = (result.stderr or ''):gsub('%s+$', '') }
  end
  local body, status = split_status(result.stdout or '')
  return unwrap(body, status)
end

-- ---------------------------------------------------------------------------
-- login flows
-- ---------------------------------------------------------------------------

--- Account/password login (pintia web 登录接口).
--- account may be an e-mail address or a phone number.
--- ticket/randStr come from the Tencent TCaptcha challenge (see M.captcha_ticket).
--- cb(err, user, cookie).
function M.login_password(account, password, ticket, randStr, cb)
  local body = { password = password, rememberMe = true, ticket = ticket, randStr = randStr }
  if account:find('@', 1, true) then
    body.email = account
  else
    body.phone = account
  end
  M.request_with_headers({ method = 'POST', path = M.passport_url .. '/api/users/sessions', body = body, no_cookie = true }, function(err, data, headers)
    if err then
      if err.message == 'Wrong Captcha' or (err.error or ''):find('GATEWAY') then
        cb({ error = 'Captcha', message = '极验/腾讯验证码校验失败或已过期，请重试' })
        return
      end
      cb(err)
      return
    end
    local cookie = M.ptasession_from_headers(headers)
    if not cookie then
      cb({ error = 'Api.InvalidResponse', message = '响应中没有 PTASession cookie' })
      return
    end
    cb(nil, data and data.user, cookie)
  end)
end

-- ---------------------------------------------------------------------------
-- Tencent TCaptcha relay (used to satisfy the web login's captcha requirement)
-- ---------------------------------------------------------------------------

local TCAPTCHA_APPID = '194593025'

local function captcha_page()
  return [[<!DOCTYPE html>
<html><head><meta charset="utf-8"><title>拼题A 验证码</title>
<style>body{font-family:sans-serif;text-align:center;padding:40px;background:#f5f5f5}#msg{margin-top:20px;color:#333}</style>
<script src="https://turing.captcha.qcloud.com/TCaptcha.js"></script>
</head><body>
<h2>请完成验证码（拼题A 登录所需）</h2>
<button id="btn" style="font-size:18px;padding:10px 24px">点击进行验证</button>
<div id="msg"></div>
<script>
window.addEventListener('load', function() {
  var btn = document.getElementById('btn');
  var msg = document.getElementById('msg');
  var captcha;
  try {
    captcha = new TencentCaptcha(']] .. TCAPTCHA_APPID .. [[', function(res) {
      if (res.ret === 0) {
        fetch('/done?ticket=' + encodeURIComponent(res.ticket || '') + '&randStr=' + encodeURIComponent(res.randstr || ''))
          .then(function() {
            document.body.innerHTML = '<h2>✅ 验证完成，请回到 Neovim</h2>';
          });
      } else if (res.ret === 2) {
        msg.innerText = '已取消验证';
      } else {
        msg.innerText = '验证失败(' + (res.ret || '') + '): ' + (res.errorCode || 'unknown');
      }
    });
  } catch (e) {
    msg.innerText = '验证码加载失败: ' + e;
  }
  btn.addEventListener('click', function() { captcha && captcha.show(); });
});
</script></body></html>]]
end

local function url_decode(s)
  return (s:gsub('%+', ' '):gsub('%%(%x%x)', function(hex)
    return string.char(tonumber(hex, 16))
  end))
end

M._url_decode = url_decode

--- Open a browser window with just the captcha challenge and wait for the
--- user to solve it. cb(err, ticket, randStr).
function M.captcha_ticket(cb)
  local server = vim.uv.new_tcp()
  local ok, bind_err = server:bind('127.0.0.1', 0)
  if not ok then
    cb({ error = 'Server', message = '无法启动本地服务: ' .. tostring(bind_err) })
    return
  end
  local addr = server:getsockname()
  local port = addr and addr.port
  local done = false
  local function finish(err, ticket, randStr)
    if done then
      return
    end
    done = true
    pcall(function() server:close() end)
    -- uv callbacks run in a fast event context; defer user-facing work.
    vim.schedule(function()
      cb(err, ticket, randStr)
    end)
  end

  server:listen(128, function(listen_err)
    if listen_err then
      finish({ error = 'Server', message = tostring(listen_err) })
      return
    end
    local client = vim.uv.new_tcp()
    server:accept(client)
    local buf = ''
    client:read_start(function(rerr, chunk)
      if rerr or not chunk then
        pcall(function() client:close() end)
        return
      end
      buf = buf .. chunk
      if not buf:find('\r\n\r\n', 1, true) then
        return
      end
      local request_line = buf:match('^([^\r\n]+)') or ''
      local path = request_line:match('^%S+%s+(%S+)') or '/'
      local body, content_type
      if path:sub(1, 6) == '/done?' then
        local q = path:sub(7)
        local ticket = q:match('ticket=([^&]*)')
        local randStr = q:match('randStr=([^&]*)')
        if ticket and randStr then
          finish(nil, url_decode(ticket), url_decode(randStr))
        end
        body = '<html><body>ok</body></html>'
        content_type = 'text/html'
      else
        body = captcha_page()
        content_type = 'text/html; charset=utf-8'
      end
      local resp = 'HTTP/1.1 200 OK\r\nContent-Type: ' .. content_type .. '\r\nContent-Length: ' .. #body .. '\r\nConnection: close\r\n\r\n' .. body
      client:write(resp, function()
        pcall(function() client:close() end)
      end)
    end)
  end)

  local url = string.format('http://127.0.0.1:%d/captcha', port)
  local opened = false
  if vim.fn.has('mac') == 1 then
    opened = pcall(vim.fn.jobstart, { 'open', url }, { detach = true })
  elseif vim.fn.has('win32') == 1 then
    opened = pcall(vim.fn.jobstart, { 'cmd', '/c', 'start', url }, { detach = true })
  else
    opened = pcall(vim.fn.jobstart, { 'xdg-open', url }, { detach = true })
  end
  if not opened then
    vim.notify('pintia: 请手动在浏览器打开验证码页面: ' .. url, vim.log.levels.WARN)
  end
  vim.notify('pintia: 验证码页面已打开，请完成验证 (' .. url .. ')', vim.log.levels.INFO)
  vim.defer_fn(function()
    finish({ error = 'Timeout', message = '验证码验证超时' })
  end, 300000)
end

--- WeChat QR login: step 1, fetch the authorize url + state.
function M.wechat_auth_url(cb)
  M.request({ path = M.passport_url .. '/api/oauth/wechat/official-account/auth-url', no_cookie = true }, cb)
end

--- WeChat QR login: step 2, poll state.
function M.wechat_state(state, cb)
  M.request({ path = M.passport_url .. '/api/oauth/wechat/official-account/state/' .. state, no_cookie = true }, cb)
end

--- WeChat QR login: step 3, fetch scanned user (needs exact casing path:
--- /api/oauth/wechat/state/{state}/user).
function M.wechat_user(state, cb)
  M.request({ path = M.passport_url .. '/api/oauth/wechat/state/' .. state .. '/user', no_cookie = true }, function(err, data)
    if err then
      cb(err)
      return
    end
    cb(nil, data and data.user)
  end)
end

--- WeChat QR login: step 4, create the session; cb(err, user, cookie).
function M.wechat_login_users(state, userId, cb)
  M.request_with_headers({
    method = 'POST',
    path = M.passport_url .. '/api/users/sessions/state/' .. state .. '/login_users/' .. userId,
    no_cookie = true,
  }, function(err, data, headers)
    if err then
      cb(err)
      return
    end
    local cookie = M.ptasession_from_headers(headers)
    if not cookie then
      cb({ error = 'Api.InvalidResponse', message = '响应中没有 PTASession cookie' })
      return
    end
    cb(nil, data and data.user, cookie)
  end)
end

-- ---------------------------------------------------------------------------
-- endpoints
-- ---------------------------------------------------------------------------

function M.current_user(cb)
  M.request({ path = M.passport_url .. '/api/u/current' }, function(err, data)
    if err then
      cb(err)
      return
    end
    cb(nil, data and data.user)
  end)
end

--- User actions and daily check-in.
function M.checkin(cb)
  M.request({ method = 'POST', path = '/api/users/checkin' }, cb)
end

function M.checkin_status(cb)
  M.request({ path = '/api/users/rewards/DAILY_CHECK_IN' }, cb)
end

function M.sign_out(cb)
  M.request({ method = 'DELETE', path = '/api/u/info' }, function(err, data)
    if cb then
      cb(err, data)
    end
  end)
  -- The request argv has already captured its cookie. Clear local auth now so
  -- an offline server cannot leave the editor appearing signed in.
  M.clear_session()
end

--- All always-available problem sets (public catalogue).
function M.problem_sets(cb)
  M.request({ path = '/api/problem-sets/always-available' }, function(err, data)
    if err then
      cb(err)
      return
    end
    local sets = {}
    local seen = {}
    for _, item in ipairs((data and data.problemSets) or {}) do
      if not seen[item.id] then
        seen[item.id] = true
        sets[#sets + 1] = item
      end
    end
    cb(nil, sets)
  end)
end

--- Problem sets the logged-in user joined/created. `include_ended` also
--- returns historical sets, which the public catalogue does not include.
function M.my_problem_sets(cb, include_ended)
  -- Empty Lua tables encode as [] in Neovim; the API requires an object {}.
  local filter = include_ended and '{}' or vim.json.encode({ endAtAfter = os.date('!%Y-%m-%dT%H:%M:%SZ') })
  M.request({ path = '/api/problem-sets', query = { filter = filter } }, function(err, data)
    if err then
      cb(err)
      return
    end
    cb(nil, (data and data.problemSets) or {})
  end)
end

function M.problem_summaries(psID, cb)
  M.request({ path = '/api/problem-sets/' .. psID .. '/problem-summaries' }, function(err, data)
    if err then
      cb(err)
      return
    end
    cb(nil, (data and data.summaries) or {})
  end)
end

--- Problems of a problem set, one page (0-based) of at most `limit`.
--- problem_type: PROGRAMMING, CODE_COMPLETION, MULTIPLE_FILE, ...
function M.problem_list(psID, page, limit, cb, problem_type)
  M.request({
    path = '/api/problem-sets/' .. psID .. '/exam-problem-list',
    query = { problem_type = problem_type or 'PROGRAMMING', page = page or 0, limit = limit or 200 },
  }, function(err, data)
    if err then
      cb(err)
      return
    end
    cb(nil, (data and data.problemSetProblems) or {})
  end)
end

--- Fetch every page of a problem type. The site caps each response, so a
--- single large problem set must not silently hide everything after page 0.
function M.all_problems(psID, problem_type, cb, limit)
  limit = limit or 200
  local all, page = {}, 0
  local function fetch()
    if page >= 1000 then
      cb({ error = 'Api.TooManyPages', message = '题集题目页数超过安全上限' }, all)
      return
    end
    M.problem_list(psID, page, limit, function(err, rows)
      if err then
        cb(err, all)
        return
      end
      vim.list_extend(all, rows or {})
      if #(rows or {}) < limit then
        cb(nil, all)
        return
      end
      page = page + 1
      fetch()
    end, problem_type)
  end
  fetch()
end

function M.problem(psID, pID, cb)
  M.request({ path = '/api/problem-sets/' .. psID .. '/exam-problems/' .. pID }, function(err, data)
    if err then
      cb(err)
      return
    end
    if data and data.problemSetProblem then
      data.problemSetProblem.organization = data.organization
      cb(nil, data.problemSetProblem)
    else
      cb({ error = 'Api.InvalidResponse', message = '题目详情缺失' })
    end
  end)
end

function M.exams(psID, cb)
  M.request({ path = '/api/problem-sets/' .. psID .. '/exams' }, function(err, data)
    if err then
      cb(err)
      return
    end
    cb(nil, data)
  end)
end

function M.create_exam(psID, cb)
  M.request({ method = 'POST', path = '/api/problem-sets/' .. psID .. '/exams' }, cb)
end

--- Fetch the exam, creating one when missing (mirrors the web flow).
function M.ensure_exam(psID, cb)
  M.exams(psID, function(err, data)
    if err then
      cb(err)
      return
    end
    if data and data.exam and data.exam.id then
      cb(nil, data.exam)
      return
    end
    M.create_exam(psID, function(cerr)
      if cerr then
        cb(cerr)
        return
      end
      M.exams(psID, function(err2, data2)
        if err2 then
          cb(err2)
          return
        end
        cb(nil, data2 and data2.exam)
      end)
    end)
  end)
end

--- POST /api/exams/{examID}/submissions; body is an IProblemCode-shaped table.
function M.submit(examID, body, cb)
  M.request({ method = 'POST', path = '/api/exams/' .. examID .. '/submissions', body = body }, function(err, data)
    if err then
      cb(err)
      return
    end
    if data and data.error and data.error.message then
      cb({ error = data.error.code or 'Api.Error', message = data.error.message })
      return
    end
    cb(nil, data)
  end)
end

--- Poll a submission. custom = true uses the custom-test-data endpoint.
function M.result(submissionID, custom, cb)
  local suffix = custom and '?custom_test_data_submission=true' or ''
  M.request({ path = '/api/submissions/' .. submissionID .. suffix }, cb)
end

function M.last_submission(psID, pID, cb)
  M.request({
    path = '/api/problem-sets/' .. psID .. '/last-submissions',
    query = { problem_set_problem_id = pID },
  }, function(err, data)
    if err then
      cb(err)
      return
    end
    cb(nil, data and data.submission)
  end)
end

-- ---------------------------------------------------------------------------
-- compilers (mirror of vscode-pintia's langCompilerMapping)
-- ---------------------------------------------------------------------------

M.LANGUAGE_COMPILER = {
  ['C (gcc)'] = 'GCC',
  ['C++ (g++)'] = 'GXX',
  ['C (clang)'] = 'CLANG',
  ['C++ (clang++)'] = 'CLANGXX',
  ['Java (javac)'] = 'JAVAC',
  ['Python (python2)'] = 'PYTHON2',
  ['Python (python3)'] = 'PYTHON3',
  ['Ruby (ruby)'] = 'RUBY',
  ['Bash (bash)'] = 'BASH',
  ['CommonLisp (sbcl)'] = 'CLISP',
  ['Pascal (fpc)'] = 'FPC',
  ['Go (go)'] = 'GO',
  ['Haskell (ghc)'] = 'GHC',
  ['Lua (lua)'] = 'LUA',
  ['C# (mcs/mono)'] = 'MCS',
  ['JavaScript (node)'] = 'NODE',
  ['OCaml (ocamlc)'] = 'OCAMLC',
  ['PHP (php)'] = 'PHP',
  ['Perl (perl)'] = 'PERL',
  ['Kotlin (kotlinc)'] = 'KOTLIN',
  ['Rust (rustc)'] = 'RUST',
  ['SQL (SQL)'] = 'SQL',
}

local COMPILER_LANGUAGE = {}
for language, compiler in pairs(M.LANGUAGE_COMPILER) do
  COMPILER_LANGUAGE[compiler] = language
end
-- Keep old saved settings valid while showing the actual local toolchain.
COMPILER_LANGUAGE.MCS = 'C# (mcs/mono)'

local EXT_LANGUAGE = {
  c = 'C (gcc)', cpp = 'C++ (g++)', cc = 'C++ (g++)', cxx = 'C++ (g++)', ['c++'] = 'C++ (g++)',
  java = 'Java (javac)', py = 'Python (python3)', pyw = 'Python (python3)', rb = 'Ruby (ruby)',
  sh = 'Bash (bash)', go = 'Go (go)', lua = 'Lua (lua)', php = 'PHP (php)',
  pl = 'Perl (perl)', kt = 'Kotlin (kotlinc)', rs = 'Rust (rustc)',
  js = 'JavaScript (node)', mjs = 'JavaScript (node)', cjs = 'JavaScript (node)', sql = 'SQL (SQL)', hs = 'Haskell (ghc)',
  cs = 'C# (mcs/mono)', ml = 'OCaml (ocamlc)', pas = 'Pascal (fpc)',
  lisp = 'CommonLisp (sbcl)', cl = 'CommonLisp (sbcl)',
}

local FT_LANGUAGE = {
  c = 'C (gcc)', cpp = 'C++ (g++)', java = 'Java (javac)', python = 'Python (python3)',
  ruby = 'Ruby (ruby)', sh = 'Bash (bash)', go = 'Go (go)', lua = 'Lua (lua)',
  php = 'PHP (php)', perl = 'Perl (perl)', kotlin = 'Kotlin (kotlinc)',
  rust = 'Rust (rustc)', javascript = 'JavaScript (node)', sql = 'SQL (SQL)',
  lisp = 'CommonLisp (sbcl)', pascal = 'Pascal (fpc)', haskell = 'Haskell (ghc)',
  cs = 'C# (mcs/mono)', ocaml = 'OCaml (ocamlc)',
}

--- Best-effort "language label" for a source file: extension first, then ft.
function M.language_of(path, filetype)
  local ext = vim.fn.fnamemodify(path, ':e'):lower()
  if EXT_LANGUAGE[ext] then
    return EXT_LANGUAGE[ext]
  end
  if filetype and FT_LANGUAGE[filetype] then
    return FT_LANGUAGE[filetype]
  end
  return nil
end

function M.compiler_of(language_label)
  if language_label == 'C# (dotnet)' then
    return 'MCS'
  end
  return M.LANGUAGE_COMPILER[language_label]
end

--- Prefer the user-selected compiler within the detected language family,
--- then the problem compiler, then the extension or user fallback.
function M.language_for(path, filetype, problem_compiler, fallback)
  local inferred = M.language_of(path, filetype)
  local preferred = COMPILER_LANGUAGE[problem_compiler]
  local function family(language)
    return language and vim.trim(language:match('^([^%(]+)') or language) or nil
  end
  if inferred and fallback and family(inferred) == family(fallback) then
    return fallback
  end
  if inferred and preferred and family(inferred) == family(preferred) then
    return preferred
  end
  return inferred or preferred or fallback
end

-- ---------------------------------------------------------------------------
-- formatting helpers shared by submit/watch/dashboard
-- ---------------------------------------------------------------------------

--- Extract the programming judge content (compilation + per-case results).
function M.judge_content(result)
  local submission = result and result.submission
  local contents = type(submission) == 'table' and submission.judgeResponseContents or nil
  if type(contents) ~= 'table' then
    return nil
  end
  for _, content in ipairs(contents) do
    if type(content) == 'table' then
      if type(content.programmingJudgeResponseContent) == 'table' then
        return content.programmingJudgeResponseContent
      end
      if type(content.codeCompletionJudgeResponseContent) == 'table' then
        return content.codeCompletionJudgeResponseContent
      end
    end
  end
  return nil
end

function M.status_of(result)
  if type(result) ~= 'table' or type(result.submission) ~= 'table' then
    return nil
  end
  return type(result.submission.status) == 'string' and result.submission.status or nil
end

return M
