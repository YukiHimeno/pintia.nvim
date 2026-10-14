--- pintia.nvim: 拼题A (pintia.cn) inside Neovim.
---
--- 题面进 buffer、提交/自定义测试进浮动窗、判题进度实时跟进，全部走站点
--- 自身的 JSON API（与网页前端同一套接口），会话保存在本地文件里。
local api = require('pintia.api')
local config = require('pintia.config')
local float = require('pintia.ui.float')
local history = require('pintia.history')
local favorites = require('pintia.favorites')
local search_index = require('pintia.search_index')
local picker = require('pintia.ui.picker')
local statement = require('pintia.statement')
local submit = require('pintia.submit')
local workspace = require('pintia.workspace')

local M = {}

local function save_session(session)
  local ok, err = api.save_session(session)
  if not ok then
    vim.notify('pintia: 无法安全保存登录会话，请检查 session_file 权限' .. (err and (': ' .. tostring(err)) or ''), vim.log.levels.ERROR)
  end
  return ok
end

function M.setup(opts)
  local before = config.get().command_prefix
  config.setup(opts)
  if config.get().command_prefix ~= before then
    M.register_commands()
  end
  return config.get()
end

-- ---------------------------------------------------------------------------
-- commands: registered under a user-pickable prefix ('Pintia' or 'PTA').
-- ---------------------------------------------------------------------------

local COMMAND_SPECS = {
  { suffix = '', desc = 'pintia: 打开操作面板' },
  { suffix = 'Setup', desc = 'pintia: 交互式设置（工作区目录等）' },
  { suffix = 'Login', desc = 'pintia: 登录（PTASession cookie）' },
  { suffix = 'Logout', desc = 'pintia: 退出登录' },
  { suffix = 'Status', desc = 'pintia: 账号与工作区状态' },
  { suffix = 'ProblemSets', desc = 'pintia: 公共题集与我的有效题集选择器' },
  { suffix = 'MyProblemSets', desc = 'pintia: 我加入的题集' },
  { suffix = 'Search', desc = 'pintia: 跨题集搜索题目' },
  { suffix = 'RefreshSearch', desc = 'pintia: 刷新跨题集搜索索引' },
  { suffix = 'Checkin', desc = 'pintia: 每日签到' },
  { suffix = 'Favorite', desc = 'pintia: 收藏/取消收藏当前题目' },
  { suffix = 'Favorites', desc = 'pintia: 打开收藏题目' },
  { suffix = 'Workspaces', desc = 'pintia: 浏览本地所有题目工作区' },
  { suffix = 'Files', desc = 'pintia: 浏览当前工作区的本地文件' },
  { suffix = 'NewSample', desc = 'pintia: 在当前题目添加本地样例' },
  { suffix = 'Problems', desc = 'pintia: 指定题集的题目列表', nargs = '*' },
  { suffix = 'Pull', desc = 'pintia: 拉取题目到工作区', nargs = '*' },
  { suffix = 'Test', desc = 'pintia: 本地运行样例' },
  { suffix = 'CancelTest', desc = 'pintia: 停止正在运行的本地测试' },
  { suffix = 'RemoteTest', desc = 'pintia: 使用拼题A评测机测试自定义输入' },
  { suffix = 'Submit', desc = 'pintia: 提交当前文件', nargs = '*' },
  { suffix = 'Watch', desc = 'pintia: 监视判题结果', nargs = '*' },
  { suffix = 'Submissions', desc = 'pintia: 查看本地提交记录' },
  { suffix = 'Preview', desc = 'pintia: 题面预览（markdown + LaTeX）' },
  { suffix = 'Health', desc = 'pintia: 环境自检' },
}

local function dispatch(suffix)
  return function(args)
    if suffix == '' then
      M.dashboard()
    elseif suffix == 'Setup' then
      M.settings()
    elseif suffix == 'Login' then
      M.login()
    elseif suffix == 'Logout' then
      M.logout()
    elseif suffix == 'Status' then
      M.status()
    elseif suffix == 'ProblemSets' then
      M.problem_sets()
    elseif suffix == 'MyProblemSets' then
      M.my_problem_sets()
    elseif suffix == 'Search' then
      M.search()
    elseif suffix == 'RefreshSearch' then
      M.refresh_search()
    elseif suffix == 'Checkin' then
      M.checkin()
    elseif suffix == 'Favorite' then
      M.favorite()
    elseif suffix == 'Favorites' then
      M.favorites()
    elseif suffix == 'Workspaces' then
      M.workspaces()
    elseif suffix == 'Files' then
      M.files()
    elseif suffix == 'NewSample' then
      M.new_sample()
    elseif suffix == 'Problems' then
      M.problems(args.fargs[1], args.fargs[2])
    elseif suffix == 'Pull' then
      M.pull_cmd(args.fargs[1], args.fargs[2])
    elseif suffix == 'Test' then
      M.test()
    elseif suffix == 'CancelTest' then
      M.cancel_test()
    elseif suffix == 'RemoteTest' then
      M.remote_test()
    elseif suffix == 'Submit' then
      M.submit_cmd(args.fargs[1])
    elseif suffix == 'Watch' then
      M.watch(args.fargs[1], args.fargs[2] == 'custom' or args.fargs[2] == 'test')
    elseif suffix == 'Submissions' then
      M.submissions()
    elseif suffix == 'Preview' then
      M.preview()
    elseif suffix == 'Health' then
      M.health()
    end
  end
end

--- (Re)create the :<Prefix>* commands, dropping any from the previous prefix.
function M.register_commands()
  if M._command_names then
    for _, name in ipairs(M._command_names) do
      pcall(vim.api.nvim_del_user_command, name)
    end
  end
  M._command_names = {}
  local prefix = config.get().command_prefix or 'Pintia'
  for _, spec in ipairs(COMMAND_SPECS) do
    local name = prefix .. spec.suffix
    vim.api.nvim_create_user_command(name, dispatch(spec.suffix), { desc = spec.desc, nargs = spec.nargs or 0 })
    M._command_names[#M._command_names + 1] = name
  end
end

-- ---------------------------------------------------------------------------
-- refs
-- ---------------------------------------------------------------------------

local function ref_of_workspace()
  local ws = workspace.find(vim.api.nvim_buf_get_name(0)) or workspace.find(vim.fn.getcwd())
  if not ws then
    return nil
  end
  return { psID = ws.meta.psID, pID = ws.meta.pID, label = ws.meta.label, title = ws.meta.title, psName = ws.meta.psName }
end

local function is_auth_error(err)
  return err ~= nil and (tonumber(err.code) == 401 or (err.message or ''):find('401') ~= nil)
end

-- ---------------------------------------------------------------------------
-- session
-- ---------------------------------------------------------------------------

function M.login()
  vim.ui.select({
    '微信扫码登录',
    '账号密码登录',
    'PTASession cookie 登录',
  }, { prompt = '选择登录方式:' }, function(choice)
    if choice == '微信扫码登录' then
      M.login_wechat()
    elseif choice == '账号密码登录' then
      M.login_password()
    elseif choice == 'PTASession cookie 登录' then
      M.login_cookie()
    end
  end)
end

function M.login_password()
  vim.ui.input({ prompt = '拼题A 账号（邮箱或手机号）: ' }, function(account)
    if account == nil or vim.trim(account) == '' then
      return
    end
    local password = vim.fn.inputsecret('密码: ')
    if password == '' then
      return
    end
    vim.notify('pintia: 请在浏览器中完成验证码…', vim.log.levels.INFO)
    api.captcha_ticket(function(cerr, ticket, randStr)
      if cerr then
        vim.notify('pintia 验证码失败: ' .. (cerr.message or cerr.error), vim.log.levels.ERROR)
        return
      end
      api.login_password(vim.trim(account), password, ticket, randStr, function(err, user, cookie)
        if err then
          vim.notify('pintia 登录失败: ' .. (err.message or err.error), vim.log.levels.ERROR)
          return
        end
        -- remember the credentials + method so a later session expiry can
        -- re-login automatically (asks for the captcha again in a browser).
        if not save_session({
          cookie = cookie,
          id = user and user.id,
          nickname = user and (user.nickname or user.email),
          loginMethod = 'password',
        }) then
          return
        end
        M._relogin_account = vim.trim(account)
        M._relogin_password = password
        M._auto_relogin_attempted = false
        vim.notify(string.format('pintia 已登录：%s', (user and (user.nickname or user.email)) or '账号'), vim.log.levels.INFO)
      end)
    end)
  end)
end

--- When the cookie expired but the user last signed in with account/password,
--- try to re-login automatically: open the captcha in a browser, then retry
--- the same credentials. Returns true when a re-login was triggered (callers
--- should retry their original request afterwards).
function M.try_auto_relogin(callback)
  if M._auto_relogin_attempted then
    return false
  end
  local s = api.load_session()
  if not s or s.loginMethod ~= 'password' or not M._relogin_account or not M._relogin_password then
    return false
  end
  M._auto_relogin_attempted = true
  local function done(ok)
    M._auto_relogin_attempted = false
    if callback then
      callback(ok)
    end
  end
  vim.notify('pintia: 登录态已失效，需要重新完成验证码（浏览器窗口已打开）…', vim.log.levels.WARN)
  api.captcha_ticket(function(cerr, ticket, randStr)
    if cerr then
      vim.notify('pintia 自动重登失败: ' .. (cerr.message or cerr.error), vim.log.levels.ERROR)
      done(false)
      return
    end
    api.login_password(M._relogin_account, M._relogin_password, ticket, randStr, function(err, user, cookie)
      if err then
        vim.notify('pintia 自动重登失败: ' .. (err.message or err.error), vim.log.levels.ERROR)
        done(false)
        return
      end
      if not save_session({
        cookie = cookie,
        id = user and user.id,
        nickname = user and (user.nickname or user.email),
        loginMethod = 'password',
      }) then
        done(false)
        return
      end
      vim.notify(string.format('pintia 已重新登录：%s', (user and (user.nickname or user.email)) or M._relogin_account), vim.log.levels.INFO)
      done(true)
    end)
  end)
  return true
end

function M.login_wechat()
  M._relogin_account = nil
  M._relogin_password = nil
  api.wechat_auth_url(function(err, auth)
    if err or not auth or not auth.url then
      vim.notify('pintia 获取微信登录链接失败: ' .. (err and (err.message or err.error) or ''), vim.log.levels.ERROR)
      return
    end
    -- 终端里直接显示二维码（装了 qrencode 时），否则提示用户在浏览器打开
    local qr_lines = nil
    if vim.fn.executable('qrencode') == 1 then
      local out = vim.fn.system({ 'qrencode', '-t', 'UTF8', '-m', '1', auth.url })
      if vim.v.shell_error == 0 then
        qr_lines = vim.split(out:gsub('\n$', ''), '\n', { plain = true })
      end
    end
    if qr_lines then
      float.open({ title = '微信扫码登录 · q 关闭', lines = qr_lines, width = 72, height = math.min(#qr_lines + 2, 30), wrap = false })
    else
      vim.notify('pintia: 请用微信扫码打开此链接登录:\n' .. auth.url, vim.log.levels.INFO)
    end

    local deadline = os.time() + 120
    local function tick()
      api.wechat_state(auth.state, function(serr, state)
        if serr then
          vim.notify('pintia 查询微信登录状态失败: ' .. (serr.message or serr.error), vim.log.levels.WARN)
          return
        end
        local status = state and state.status
        if status == 'SUCCESSFUL' then
          api.wechat_user(auth.state, function(uerr, user)
            if uerr or not user or not user.id then
              vim.notify('pintia 获取微信用户失败', vim.log.levels.ERROR)
              return
            end
            api.wechat_login_users(auth.state, user.id, function(lerr, info, cookie)
              if lerr then
                vim.notify('pintia 微信登录失败: ' .. (lerr.message or lerr.error), vim.log.levels.ERROR)
                return
              end
              if not save_session({ cookie = cookie, id = info and info.id, nickname = info and (info.nickname or info.email), loginMethod = 'WeChat' }) then
                return
              end
              vim.notify(string.format('pintia 已登录：%s（微信扫码）', (info and (info.nickname or info.email)) or user.nickname or user.id), vim.log.levels.INFO)
            end)
          end)
          return
        end
        if status == 'FAILURE' then
          vim.notify('pintia 微信登录失败或已过期，请重试', vim.log.levels.ERROR)
          return
        end
        if os.time() > deadline then
          vim.notify('pintia 微信登录超时', vim.log.levels.WARN)
          return
        end
        vim.defer_fn(tick, 2000)
      end)
    end
    vim.defer_fn(tick, 2000)
  end)
end

function M.login_cookie()
  M._relogin_account = nil
  M._relogin_password = nil
  vim.ui.input({ prompt = 'PTASession cookie（https://pintia.cn 登录后浏览器取到）: ' }, function(cookie)
    if cookie == nil or vim.trim(cookie) == '' then
      return
    end
    cookie = vim.trim(cookie)
    if not cookie:match('^PTASession=') then
      cookie = 'PTASession=' .. cookie
    end
    if not cookie:match(';%s*$') then
      cookie = cookie .. ';'
    end
    if not save_session({ cookie = cookie }) then
      return
    end
    api.current_user(function(err, user)
      if err or not user then
        api.clear_session()
        vim.notify('pintia 登录失败: cookie 无效或已过期', vim.log.levels.ERROR)
        return
      end
      if not save_session({ cookie = cookie, id = user.id, nickname = user.nickname, loginMethod = 'Cookie' }) then
        api.clear_session()
        return
      end
      vim.notify(string.format('pintia 已登录：%s', user.nickname or user.email or user.id), vim.log.levels.INFO)
    end)
  end)
end

function M.logout()
  M._relogin_account = nil
  M._relogin_password = nil
  api.sign_out(function(err)
    if err then
      vim.notify('pintia: 本地会话已清除，但服务器退出请求失败：' .. (err.message or err.error or '请求失败'), vim.log.levels.WARN)
      return
    end
    vim.notify('pintia 已退出登录', vim.log.levels.INFO)
  end)
end

function M.status()
  local session = api.load_session()
  local ws = workspace.find(vim.api.nvim_buf_get_name(0)) or workspace.find(vim.fn.getcwd())
  local status_window
  local retry_started = false
  local function show(user, err)
    local lines = {}
    if not session or err then
      lines[#lines + 1] = '账号: 未登录（:PintiaLogin）'
    else
      lines[#lines + 1] = string.format('账号: %s（%s）', session.nickname or (user and user.nickname) or '?', session.id or (user and user.id) or '')
    end
    lines[#lines + 1] = '工作区根目录: ' .. config.get().workdir
    if ws then
      lines[#lines + 1] = string.format('当前工作区: %s', ws.dir)
      lines[#lines + 1] = string.format('题目: %s %s', ws.meta.label or '', ws.meta.title or '')
      local samples = workspace.read_samples(ws.dir)
      lines[#lines + 1] = string.format('样例 %d 组', #samples)
      local source = workspace.find_source(ws.dir)
      lines[#lines + 1] = '源码: ' .. (source or '（无）')
    else
      lines[#lines + 1] = '当前目录不在任何题目工作区内'
    end
    if status_window then
      status_window.set(lines)
    else
      status_window = float.open({ title = 'pintia 状态', lines = lines, width = 72, height = #lines + 2 })
    end
    if session and err and not retry_started then
      retry_started = true
      local started = M.try_auto_relogin(function(ok)
        if ok then
          api.current_user(function(retry_err, retry_user)
            show(retry_user, retry_err)
          end)
        end
      end)
      if not started then
        retry_started = false
      end
    end
  end

  if not session then
    show(nil, nil)
    return
  end
  api.current_user(function(err, user)
    show(user, err)
  end)
end

-- ---------------------------------------------------------------------------
-- browse & open
-- ---------------------------------------------------------------------------

local function open_problem(psID, pID, psName)
  api.problem(psID, pID, function(err, problem)
    if err then
      vim.notify('pintia: ' .. (err.message or err.error), vim.log.levels.ERROR)
      return
    end
    local markdown = statement.render(problem, { psName = psName, url = workspace.url_for(problem) })
    statement.open(tostring(psID) .. '-' .. tostring(pID), problem.title, markdown)
    history.record({ psID = psID, pID = pID, label = problem.label }, vim.trim(problem.title or ''), workspace.dir_for(psName or psID, problem))
    vim.notify(string.format('pintia: %s %s（:PintiaPull 拉取工作区）', problem.label or '', vim.trim(problem.title or '')), vim.log.levels.INFO)
  end)
end

-- Pair each problem's statement buffer with its source buffer, so closing
-- one closes the other ("同进同退"). Keyed by workspace dir, so several
-- problems can be open at once without interfering with each other.
local open_pairs = {}

local function close_bufnr_quietly(bufnr, force)
  if not bufnr or not vim.api.nvim_buf_is_valid(bufnr) then
    return
  end
  pcall(vim.api.nvim_buf_delete, bufnr, { force = force or false })
end

local function link_statement_source(ws_dir, statement_buf, source_path)
  if not statement_buf or not vim.api.nvim_buf_is_valid(statement_buf) then
    return
  end
  local source_buf = nil
  if source_path and vim.fn.filereadable(source_path) == 1 then
    source_buf = vim.fn.bufadd(source_path)
    vim.fn.bufload(source_buf)
  end
  open_pairs[ws_dir] = { statement_buf = statement_buf, source_buf = source_buf }

  vim.api.nvim_create_autocmd('BufDelete', {
    buffer = statement_buf,
    once = true,
    callback = function()
      local pair = open_pairs[ws_dir]
      if pair and pair.source_buf and vim.api.nvim_buf_is_valid(pair.source_buf) then
        if vim.bo[pair.source_buf].modified then
          vim.notify('pintia: 源文件还有未保存的修改，已保留其缓冲区', vim.log.levels.WARN)
        else
          close_bufnr_quietly(pair.source_buf, true)
        end
      end
      open_pairs[ws_dir] = nil
    end,
  })
  if source_buf then
    vim.api.nvim_create_autocmd('BufDelete', {
      buffer = source_buf,
      once = true,
      callback = function()
        local pair = open_pairs[ws_dir]
        if pair and pair.statement_buf and vim.api.nvim_buf_is_valid(pair.statement_buf) then
          close_bufnr_quietly(pair.statement_buf, true)
        end
        open_pairs[ws_dir] = nil
      end,
    })
  end
end

--- Pull into the workspace and open the working files.
local function pull_and_open(psID, pID, psName)
  workspace.pull(psID, pID, psName, function(err, result)
    if err then
      vim.notify('pintia 拉取失败: ' .. (err.message or err.error), vim.log.levels.ERROR)
      return
    end
    vim.notify(string.format('pintia: 已拉取 %s → %s', result.meta.title, result.dir), vim.log.levels.INFO)
    history.record({ psID = psID, pID = pID, label = result.meta.label }, result.meta.title, result.dir)

    local statement_buf = statement.open(vim.fn.fnamemodify(result.dir, ':t'), result.meta.title, result.markdown)
    local source = workspace.find_source(result.dir)
    if not source then
      local ext_map = {
        GCC = 'c', CLANG = 'c', GXX = 'cpp', CLANGXX = 'cpp', JAVAC = 'java',
        PYTHON3 = 'py', PYTHON2 = 'py', GO = 'go', RUBY = 'rb', BASH = 'sh',
        CLISP = 'lisp', FPC = 'pas', GHC = 'hs', LUA = 'lua', MCS = 'cs', SQL = 'sql',
        NODE = 'js', OCAMLC = 'ml', PHP = 'php', PERL = 'pl', KOTLIN = 'kt', RUST = 'rs',
      }
      local ext = ext_map[result.meta.compiler] or ext_map[api.compiler_of(config.get().default_language)] or 'cpp'
      source = result.dir .. '/main.' .. ext
      local source_stat = vim.uv.fs_lstat(source)
      if not workspace.inside_workspace(result.dir, source) or (source_stat and source_stat.type == 'link') then
        vim.notify('pintia: 拒绝在工作区之外创建源码文件', vim.log.levels.ERROR)
        return
      end
      local fd = io.open(source, 'w')
      if fd then
        if result.meta.type == 'CODE_COMPLETION' then
          local comment = ({ py = '#', rb = '#', sh = '#', lisp = ';;', hs = '--', ml = '(*', sql = '--' })[ext] or '//'
          if comment == '(*' then
            fd:write('(* 函数题：只写要求的函数，不要写 main。 *)\n(* 本地测试时会自动嵌入裁判测试程序样例。 *)\n')
          else
            fd:write(comment .. ' 函数题：只写要求的函数，不要写 main。\n'
              .. comment .. ' 本地测试时会自动嵌入裁判测试程序样例。\n')
          end
        else
          local starters = {
            c = '#include <stdio.h>\n\nint main(void) {\n    return 0;\n}\n',
            cpp = '#include <iostream>\nusing namespace std;\n\nint main() {\n    return 0;\n}\n',
            java = 'public class main {\n    public static void main(String[] args) {\n    }\n}\n',
            py = result.meta.compiler == 'PYTHON2' and '#!/usr/bin/env python2\n' or '#!/usr/bin/env python3\n',
            rb = '#!/usr/bin/env ruby\n', sh = '#!/usr/bin/env bash\n',
            go = 'package main\n\nfunc main() {\n}\n',
            sql = '-- Write your SQL query here\n',
            rs = 'fn main() {\n}\n', js = "'use strict';\n\n", kt = 'fun main() {\n}\n',
            lua = '-- solution\n', php = '<?php\n', pl = '#!/usr/bin/env perl\nuse strict;\nuse warnings;\n',
            hs = 'main :: IO ()\nmain = pure ()\n', pas = 'program Main;\nbegin\nend.\n',
            cs = 'using System;\n\nclass Program {\n    static void Main() { }\n}\n',
            ml = 'let () = ()\n', lisp = '(defun main ()\n  nil)\n',
          }
          fd:write(starters[ext] or starters.cpp)
        end
        fd:close()
      end
    end
    vim.cmd('tcd ' .. vim.fn.fnameescape(result.dir))
    if vim.fn.filereadable(source) == 1 then
      vim.cmd('split ' .. vim.fn.fnameescape(source))
    end
    link_statement_source(result.dir, statement_buf, source)
  end)
end

--- Open (pulling if needed) the workspace for saved refs.
function M.open_workspace(ref)
  if ref == nil then
    return
  end
  local ws = workspace.find(vim.fn.getcwd())
  local function matches(candidate)
    return candidate and tostring(candidate.meta.pID) == tostring(ref.pID)
      and tostring(candidate.meta.psID) == tostring(ref.psID)
  end
  if not matches(ws) then
    for _, candidate in ipairs(workspace.list()) do
      if matches(candidate) then
        ws = candidate
        break
      end
    end
  end
  if matches(ws) then
    vim.cmd('tcd ' .. vim.fn.fnameescape(ws.dir))
    local statement_buf = statement.open(vim.fn.fnamemodify(ws.dir, ':t'), ws.meta.title, (function()
      local fd = io.open(ws.dir .. '/statement.md', 'r')
      local content = fd and fd:read('*a') or ''
      if fd then fd:close() end
      return content
    end)())
    link_statement_source(ws.dir, statement_buf, workspace.find_source(ws.dir))
    history.record(ref, ws.meta.title, ws.dir)
    return
  end
  pull_and_open(ref.psID, ref.pID, ref.psName)
end

function M.problems(psID, psName, initial_page)
  if not psID or psID == '' then
    -- no argument: pick a problem set first, like :PintiaProblemSets
    M.problem_sets()
    return
  end
  -- Load one page for each supported type first. Large sets should open
  -- quickly; the picker fetches later pages only when requested.
  local types = { 'PROGRAMMING', 'CODE_COMPLETION', 'MULTIPLE_FILE' }
  local tags = { PROGRAMMING = '编程题', CODE_COMPLETION = '函数题', MULTIPLE_FILE = '多文件题' }
  local page_size = 200
  local function make_items(rows_by_type)
    local items = {}
    local favorite_ids = {}
    for _, favorite in ipairs(favorites.list()) do
      favorite_ids[tostring(favorite.psID) .. '\0' .. tostring(favorite.pID)] = true
    end
    for _, problem_type in ipairs(types) do
      for _, row in ipairs(rows_by_type[problem_type] or {}) do
        local mark = row.problemStatus == 'ACCEPTED' and '✓' or ' '
        local tag = tags[problem_type] or problem_type
        items[#items + 1] = {
          label = string.format('%s%s [%s] %-6s %s  %d分', mark,
            favorite_ids[tostring(psID) .. '\0' .. tostring(row.id)] and '★' or '', tag, row.label or '?', vim.trim(row.title or ''), row.score or 0),
          data = { psID = psID, pID = row.id, label = row.label, title = row.title, psName = psName },
        }
      end
    end
    return items
  end
  api.problem_summaries(psID, function(summary_err, summaries)
    if summary_err then
      vim.notify('pintia: 无法读取题目数量：' .. (summary_err.message or summary_err.error or '请求失败'), vim.log.levels.ERROR)
      return
    end
    local max_page = 1
    for _, problem_type in ipairs(types) do
      local summary = (summaries or {})[problem_type] or {}
      max_page = math.max(max_page, math.ceil((tonumber(summary.total) or 0) / page_size))
    end
    local function fetch_page(page, cb)
      local rows_by_type, errors = {}, {}
      local pending = #types
      local completed = false
      local function finish_page()
        if pending ~= 0 or completed then
          return
        end
        completed = true
        for kind, request_err in pairs(errors) do
          if request_err then
            vim.notify(string.format('pintia: 第 %d 页 %s加载失败：%s', page, tags[kind], request_err.message or request_err.error or '请求失败'), vim.log.levels.WARN)
          end
        end
        cb(make_items(rows_by_type), max_page, errors)
      end
      for _, problem_type in ipairs(types) do
        local summary = (summaries or {})[problem_type] or {}
        if page > math.ceil((tonumber(summary.total) or 0) / page_size) then
          rows_by_type[problem_type] = {}
          pending = pending - 1
          finish_page()
        else
          api.problem_list(psID, page - 1, page_size, function(err, rows)
            rows_by_type[problem_type] = rows or {}
            errors[problem_type] = err
            pending = pending - 1
            finish_page()
          end, problem_type)
        end
      end
    end
    local page = math.min(math.max(tonumber(initial_page) or 1, 1), max_page)
    fetch_page(page, function(items, _, page_errors)
      if #items == 0 then
        local failed = next(page_errors or {}) ~= nil
        vim.notify(failed and 'pintia: 题目列表加载失败，请稍后重试' or 'pintia: 这个题集没有可显示的编程题、函数题或多文件题',
          failed and vim.log.levels.ERROR or vim.log.levels.INFO)
        return
      end
      picker.select({
        title = (psName or psID) .. ' · 题目',
        hint = '仅显示编程/函数/多文件题 · <CR> 拉取 · <C-o> 题面',
        items = items,
        page = page,
        max_page = max_page,
        fetch_page = max_page > 1 and fetch_page or nil,
        width = 96,
        height = 24,
        on_select = function(item)
          pull_and_open(item.data.psID, item.data.pID, item.data.psName)
        end,
        secondary_key = '<C-o>',
        on_secondary = function(item)
          open_problem(item.data.psID, item.data.pID, item.data.psName)
        end,
        secondary_label = '<C-o> 只看题面',
        actions = { {
          key = '<C-s>',
          label = '<C-s> 收藏/取消收藏',
          on_select = function(item, current_page)
            local ok, added, err = favorites.toggle({
              psID = item.data.psID,
              pID = item.data.pID,
              psName = item.data.psName,
              label = item.data.label,
              title = item.data.title,
            })
            if not ok then
              vim.notify('pintia 收藏更新失败: ' .. tostring(err), vim.log.levels.ERROR)
              return
            end
            vim.notify(added and 'pintia: 已收藏这道题' or 'pintia: 已取消收藏', vim.log.levels.INFO)
            M.problems(psID, psName, current_page or page)
          end,
        } },
      })
    end)
  end)
end

local SEARCH_TYPES = { 'PROGRAMMING', 'CODE_COMPLETION', 'MULTIPLE_FILE' }

local function show_search(index)
  local items = search_index.items(index)
  if #items == 0 then
    vim.notify('pintia: 搜索索引为空；请确认题集可访问后刷新', vim.log.levels.INFO)
    return
  end
  picker.select({
    title = '跨题集搜索 · ' .. #items .. ' 道题',
    hint = '输入关键词过滤 · 已同步的公开/本人题集 · <CR> 拉取 · <C-o> 题面 · <C-s> 收藏 · <C-r> 刷新',
    items = items,
    width = 110,
    height = 26,
    on_select = function(item) pull_and_open(item.data.psID, item.data.pID, item.data.psName) end,
    secondary_key = '<C-o>',
    on_secondary = function(item) open_problem(item.data.psID, item.data.pID, item.data.psName) end,
    secondary_label = '<C-o> 只看题面',
    actions = {
      { key = '<C-r>', label = '<C-r> 刷新索引', on_select = function() M.refresh_search(true) end },
      { key = '<C-s>', label = '<C-s> 收藏/取消收藏', on_select = function(item)
        local ok, added, err = favorites.toggle(item.data)
        if not ok then
          vim.notify('pintia 收藏更新失败: ' .. tostring(err), vim.log.levels.ERROR)
          return
        end
        vim.notify(added and 'pintia: 已收藏这道题' or 'pintia: 已取消收藏', vim.log.levels.INFO)
        show_search(search_index.load())
      end },
    },
  })
end

function M.search()
  local index = search_index.load()
  if index and #index.entries > 0 then
    show_search(index)
  else
    vim.notify('pintia: 建立或补齐跨题集搜索索引…', vim.log.levels.INFO)
    M.refresh_search(true)
  end
end

function M.refresh_search(reopen)
  if M._search_refreshing then
    M._search_reopen = M._search_reopen or reopen == true
    return
  end
  M._search_refreshing = true
  M._search_reopen = reopen == true
  vim.notify('pintia: 正在同步题目索引（已按服务端频率限速，首次可能需要约一分钟）…', vim.log.levels.INFO)
  local old = search_index.load()
  local previous = old and old.entries or {}
  local sets, by_id = {}, {}
  local errors = {}
  local source_failed = {}
  local has_session = api.load_session() ~= nil
  local pending = has_session and 2 or 1
  local function add_sets(err, rows, source, label)
    if err then
      source_failed[source] = true
      errors[#errors + 1] = label .. ': ' .. (err.message or err.error or '加载失败')
    end
    for _, set in ipairs(rows or {}) do
      if set.id ~= nil and tostring(set.id) ~= '' then
        local id = tostring(set.id)
        if by_id[id] then
          if (not by_id[id].name or by_id[id].name == '') and set.name then by_id[id].name = set.name end
        else
          local normalized = { id = id, name = tostring(set.name or '') }
          by_id[id] = normalized
          sets[#sets + 1] = normalized
        end
      end
    end
    pending = pending - 1
    if pending > 0 then return end
    if #sets == 0 then
      M._search_refreshing = false
      M._search_reopen = false
      vim.notify('pintia: 没有可索引的题集' .. (#errors > 0 and ('；' .. table.concat(errors, '；')) or ''), vim.log.levels.WARN)
      return
    end
    local cursor, next_request_at = 1, 0
    local completed = 0
    local rebuilt = {}
    local function paced(call, callback, retries, extra_delay)
      local now = vim.uv.now()
      local due = math.max(now, next_request_at) + (extra_delay or 0)
      next_request_at = due + 850
      vim.defer_fn(function()
        call(function(err, data)
          local message = err and (err.message or err.error or '') or ''
          local limited = err and (tonumber(err.code) == 429 or message:find('访问得太快', 1, true)
            or message:lower():find('too many requests', 1, true) or message:find('TooManyRequests', 1, true)
            or message:lower():find('rate limit', 1, true))
          if limited and retries < 3 then
            local retry_at = vim.uv.now() + (2000 * (2 ^ retries))
            next_request_at = math.max(next_request_at, retry_at)
            paced(call, callback, retries + 1)
            return
          end
          callback(err, data)
        end)
      end, math.max(0, math.floor(due - now)))
    end
    local function finish()
      local seen = {}
      for _, entry in ipairs(rebuilt) do
        seen[tostring(entry.psID) .. '\0' .. tostring(entry.pID)] = true
      end
      if source_failed.public or source_failed.personal then
        for _, entry in ipairs(previous) do
          if not by_id[tostring(entry.psID)] then
            local key = tostring(entry.psID) .. '\0' .. tostring(entry.pID)
            if not seen[key] then
              rebuilt[#rebuilt + 1] = entry
              seen[key] = true
            end
          end
        end
      end
      local ok, saved = search_index.save(rebuilt)
      if not ok then
        M._search_refreshing = false
        M._search_reopen = false
        vim.notify('pintia: 无法保存搜索索引', vim.log.levels.ERROR)
        return
      end
      local should_reopen = M._search_reopen
      M._search_refreshing = false
      M._search_reopen = false
      local suffix = #errors > 0 and ('；部分题集失败: ' .. table.concat(errors, '；')) or ''
      vim.notify(string.format('pintia: 搜索索引已更新（%d 道题，%d 个题集）%s', #saved, completed, suffix), #errors > 0 and vim.log.levels.WARN or vim.log.levels.INFO)
      if should_reopen then show_search(search_index.load()) end
    end
    local function worker()
      if cursor > #sets then
        finish()
        return
      end
      local set = sets[cursor]
      cursor = cursor + 1
      paced(function(done) api.problem_summaries(set.id, done) end, function(summary_err, summaries)
        local function preserve_set()
          for _, entry in ipairs(previous) do
            if tostring(entry.psID) == set.id then rebuilt[#rebuilt + 1] = entry end
          end
        end
        if summary_err then
          errors[#errors + 1] = set.name .. ': ' .. (summary_err.message or summary_err.error or '题目摘要失败')
          preserve_set()
          completed = completed + 1
          worker()
          return
        end
        local kinds, entries, failed = {}, {}, false
        local totals = {}
        for _, kind in ipairs(SEARCH_TYPES) do
          local summary = (summaries or {})[kind] or {}
          totals[kind] = tonumber(summary.total) or 0
          if totals[kind] > 0 then kinds[#kinds + 1] = kind end
        end
        if #kinds == 0 then
          completed = completed + 1
          worker()
          return
        end
        local kind_index = 1
        local function next_kind()
          local kind = kinds[kind_index]
          kind_index = kind_index + 1
          if not kind then
            if failed then preserve_set() else vim.list_extend(rebuilt, entries) end
            completed = completed + 1
            worker()
            return
          end
          local page, rows = 0, {}
          local function fetch_page()
            paced(function(done)
              api.problem_list(set.id, page, 200, done, kind)
            end, function(err, page_rows)
              if err then
                failed = true
                errors[#errors + 1] = string.format('%s [%s]: %s', set.name, kind, err.message or err.error or '加载失败')
                next_kind()
                return
              end
              page_rows = page_rows or {}
              vim.list_extend(rows, page_rows)
              if #rows >= totals[kind] or #page_rows < 200 then
                for _, row in ipairs(rows) do
                  local entry = search_index.problem_entry(row, set)
                  if entry then entries[#entries + 1] = entry end
                end
                next_kind()
                return
              end
              page = page + 1
              fetch_page()
            end, 0)
          end
          fetch_page()
        end
        next_kind()
      end, 0)
    end
    worker()
  end
  api.problem_sets(function(err, rows) add_sets(err, rows, 'public', '公共题集') end)
  if has_session then api.my_problem_sets(function(err, rows) add_sets(err, rows, 'personal', '我的题集') end, true) end
end

--- Explicit pull entry point. With no IDs, open the normal picker; with one,
--- open that set's list; with both, pull the exact problem directly.
function M.pull_cmd(psID, pID)
  if not psID or psID == '' then
    M.problem_sets()
  elseif not pID or pID == '' then
    M.problems(psID)
  else
    pull_and_open(psID, pID)
  end
end

function M.problem_sets(retried)
  local session = api.load_session()
  local pending = session and 2 or 1
  local public_sets, personal_sets = {}, {}
  local public_err, personal_err
  local function finish()
    pending = pending - 1
    if pending > 0 then
      return
    end
    if public_err then
      vim.notify('pintia: 公共题集加载失败：' .. (public_err.message or public_err.error or '请求失败'), vim.log.levels.ERROR)
    end
    if personal_err then
      vim.notify('pintia: 我的有效题集暂不可用：' .. (personal_err.message or personal_err.error or '请求失败'), vim.log.levels.WARN)
    end
    local items = {}
    local personal_ids = {}
    for _, ps in ipairs(personal_sets) do
      local id = ps.id and tostring(ps.id) or nil
      if id and not personal_ids[id] then
        personal_ids[id] = true
        items[#items + 1] = {
          label = string.format('★ %s  %s', ps.id, vim.trim(ps.name or '')),
          data = { psID = ps.id, psName = ps.name },
        }
      end
    end
    local seen_public = {}
    for _, ps in ipairs(public_sets) do
      local id = tostring(ps.id)
      if ps.id and not seen_public[id] and not personal_ids[id] then
        seen_public[id] = true
        items[#items + 1] = {
          label = string.format('  %s  %s', ps.id, vim.trim(ps.name or '')),
          data = { psID = ps.id, psName = ps.name },
        }
      end
    end
    if #items == 0 then
      local failed = public_err ~= nil or personal_err ~= nil
      vim.notify(failed and 'pintia: 题集加载失败，请检查网络或登录状态后重试' or 'pintia: 没有可显示的题集',
        failed and vim.log.levels.ERROR or vim.log.levels.INFO)
      return
    end
    picker.select({
      title = 'Pintia 题集',
      hint = '★ 我的有效题集 · 输入过滤 · 回车查看题目',
      items = items,
      width = 96,
      height = 24,
      on_select = function(item)
        M.problems(item.data.psID, item.data.psName)
      end,
    })
  end
  api.problem_sets(function(err, sets)
    public_err, public_sets = err, sets or {}
    finish()
  end)
  if session then
    api.my_problem_sets(function(err, sets)
      personal_err, personal_sets = err, sets or {}
      if is_auth_error(err) and not retried then
        local started = M.try_auto_relogin(function(ok)
          if ok then
            M.problem_sets(true)
          else
            finish()
          end
        end)
        if started then
          return
        end
      end
      finish()
    end)
  end
end

function M.my_problem_sets()
  if not api.load_session() then
    local login_command = ':' .. (config.get().command_prefix or 'Pintia') .. 'Login'
    vim.notify('pintia: 请先登录后查看我的题集（' .. login_command .. '）', vim.log.levels.INFO)
    return
  end
  picker.select({
    title = '选择题集范围',
    hint = '有效题集不含已结束的课程题集',
    items = {
      { label = '当前有效的题集', data = { include_ended = false } },
      { label = '全部题集（含已结束）', data = { include_ended = true } },
    },
    on_select = function(choice)
      local include_ended = choice.data.include_ended
      local function show_sets(err, sets)
        if err then
          vim.notify('pintia: ' .. tostring(err.message or err.error or '请求失败'), vim.log.levels.ERROR)
          return
        end
        local items = {}
        local seen = {}
        for _, ps in ipairs(sets or {}) do
          local id = ps.id and tostring(ps.id) or nil
          if id and not seen[id] then
            seen[id] = true
            items[#items + 1] = {
              label = string.format('%s  %s', ps.id, vim.trim(ps.name or '')),
              data = { psID = ps.id, psName = ps.name },
            }
          end
        end
        if #items == 0 then
          vim.notify(include_ended and 'pintia: 没有找到已加入的题集' or 'pintia: 当前没有有效题集；可用“全部题集”查看已结束的题集', vim.log.levels.INFO)
          return
        end
        picker.select({
          title = include_ended and '我加入的全部题集' or '我加入的有效题集',
          hint = '回车查看题目',
          items = items,
          width = 96,
          height = 24,
          on_select = function(item)
            M.problems(item.data.psID, item.data.psName)
          end,
        })
      end
      local function fetch_sets(retried)
        api.my_problem_sets(function(err, sets)
          if is_auth_error(err) and not retried then
            local started = M.try_auto_relogin(function(ok)
              if ok then
                fetch_sets(true)
              else
                show_sets(err)
              end
            end)
            if started then
              return
            end
          end
          show_sets(err, sets)
        end, include_ended)
      end
      fetch_sets(false)
    end,
  })
end

function M.checkin()
  if not api.load_session() then
    local login_command = ':' .. (config.get().command_prefix or 'Pintia') .. 'Login'
    vim.notify('pintia: 请先登录后签到（' .. login_command .. '）', vim.log.levels.INFO)
    return
  end
  local function show_reward(prefix, reward, level)
    local details = {}
    for _, item in ipairs(reward and reward.rewards or {}) do
      details[#details + 1] = string.format('%s × %s', item.purchaseObjectType or '奖励', item.amount or 0)
    end
    vim.notify(prefix .. (#details > 0 and ('：' .. table.concat(details, '，')) or ''), level)
  end
  local check_status
  local function checkin(retried)
    api.checkin(function(err, response)
      if err then
        if is_auth_error(err) and not retried then
          local started = M.try_auto_relogin(function(ok)
            if ok then
              check_status(true)
            else
              vim.notify('pintia 自动登录失败，请 :PintiaLogin 后重试', vim.log.levels.ERROR)
            end
          end)
          if started then
            return
          end
        end
        vim.notify('pintia 签到失败: ' .. (err.message or err.error), vim.log.levels.ERROR)
        return
      end
      local reward = response and response.rewards and response.rewards.DAILY_CHECK_IN
      if reward then
        show_reward('pintia 签到成功', reward, vim.log.levels.INFO)
      else
        local message = response and response.error and response.error.message or '今日已签到或暂不可签到'
        vim.notify('pintia: ' .. message, vim.log.levels.INFO)
      end
    end)
  end
  check_status = function(retried)
    api.checkin_status(function(err, status)
      if is_auth_error(err) and not retried then
        local started = M.try_auto_relogin(function(ok)
          if ok then
            check_status(true)
          else
            vim.notify('pintia 自动登录失败，请 :PintiaLogin 后重试', vim.log.levels.ERROR)
          end
        end)
        if started then
          return
        end
      end
      if not err and status and status.exists then
        show_reward('pintia: 今日已签到', status.rewardContent, vim.log.levels.INFO)
        return
      end
      checkin(retried)
    end)
  end
  check_status(false)
end

function M.favorite()
  local ws = workspace.find(vim.api.nvim_buf_get_name(0)) or workspace.find(vim.fn.getcwd())
  if not ws then
    vim.notify('pintia: 请先进入题目工作区再收藏', vim.log.levels.WARN)
    return
  end
  local ok, added, err = favorites.toggle({
    psID = ws.meta.psID,
    pID = ws.meta.pID,
    psName = ws.meta.psName,
    label = ws.meta.label,
    title = ws.meta.title,
  })
  if not ok then
    vim.notify('pintia 收藏保存失败: ' .. tostring(err), vim.log.levels.ERROR)
    return
  end
  vim.notify(added and 'pintia: 已收藏当前题目' or 'pintia: 已取消收藏', vim.log.levels.INFO)
end

function M.favorites()
  local items = {}
  for _, item in ipairs(favorites.list()) do
    items[#items + 1] = {
      label = string.format('★ %s %-6s %s', item.psName or '', item.label or '', item.title or item.pID),
      data = {
        psID = item.psID, pID = item.pID, psName = item.psName,
        label = item.label, title = item.title,
      },
    }
  end
  if #items == 0 then
    vim.notify('pintia: 收藏夹为空；在题目工作区执行 :PintiaFavorite 添加题目', vim.log.levels.INFO)
    return
  end
  picker.select({
    title = '收藏的题目',
    hint = '回车打开 · <C-d> 从收藏夹移除',
    items = items,
    width = 96,
    height = 24,
    on_select = function(item)
      M.open_workspace(item.data)
    end,
    secondary_key = '<C-d>',
    secondary_label = '<C-d> 移除收藏',
    on_secondary = function(item)
      local ok, removed, err = favorites.toggle(item.data)
      if not ok then
        vim.notify('pintia 收藏更新失败: ' .. tostring(err), vim.log.levels.ERROR)
        return
      end
      vim.notify(removed and 'pintia: 已重新添加收藏' or 'pintia: 已从收藏夹移除', vim.log.levels.INFO)
      M.favorites()
    end,
  })
end

function M.workspaces()
  local items = {}
  for _, ws in ipairs(workspace.list()) do
    items[#items + 1] = {
      label = string.format('%s  %-6s %s', ws.meta.psName or '', ws.meta.label or '', ws.meta.title or ''),
      data = ws,
    }
  end
  if #items == 0 then
    vim.notify('pintia: 本地还没有拉取的题目工作区；使用 :PintiaPull 浏览题集', vim.log.levels.INFO)
    return
  end
  picker.select({
    title = '本地题目工作区',
    hint = '回车打开本地题面和源码（不联网）',
    items = items,
    width = 100,
    height = 24,
    on_select = function(item)
      local ws = item.data
      local fd = io.open(ws.dir .. '/statement.md', 'r')
      local markdown = fd and fd:read('*a') or ''
      if fd then fd:close() end
      local statement_buf = statement.open(ws.meta.psID .. '-' .. ws.meta.pID, ws.meta.title, markdown)
      local source = workspace.find_source(ws.dir)
      vim.cmd('tcd ' .. vim.fn.fnameescape(ws.dir))
      if source then
        vim.cmd('split ' .. vim.fn.fnameescape(source))
      end
      link_statement_source(ws.dir, statement_buf, source)
      history.record({ psID = ws.meta.psID, pID = ws.meta.pID, label = ws.meta.label }, ws.meta.title, ws.dir)
    end,
  })
end

function M.files()
  local ws = workspace.find(vim.api.nvim_buf_get_name(0)) or workspace.find(vim.fn.getcwd())
  if not ws then
    vim.notify('pintia: 请先进入一个题目工作区', vim.log.levels.WARN)
    return
  end
  local paths = vim.fs.find(function(name)
    return name ~= 'meta.json' and name ~= 'statement.md'
  end, { path = ws.dir, type = 'file', limit = 10000 })
  local items = {}
  for _, path in ipairs(paths) do
    local relative = path:sub(#ws.dir + 2)
    if not relative:match('^%.pintia%-build/') and workspace.inside_workspace(ws.dir, path) then
      items[#items + 1] = { label = relative, data = path }
    end
  end
  table.sort(items, function(a, b) return a.label < b.label end)
  if #items == 0 then
    vim.notify('pintia: 当前工作区没有可浏览的文件', vim.log.levels.INFO)
    return
  end
  picker.select({
    title = '工作区文件 · ' .. (ws.meta.title or ''),
    hint = '回车打开本地文件',
    items = items,
    width = 96,
    height = 24,
    on_select = function(item)
      vim.cmd('edit ' .. vim.fn.fnameescape(item.data))
    end,
  })
end

function M.new_sample()
  local ws = workspace.find(vim.api.nvim_buf_get_name(0)) or workspace.find(vim.fn.getcwd())
  if not ws then
    vim.notify('pintia: 请先进入题目工作区', vim.log.levels.WARN)
    return
  end
  local samples_dir = ws.dir .. '/samples'
  if not workspace.inside_workspace(ws.dir, samples_dir) then
    vim.notify('pintia: 拒绝在工作区之外创建样例文件', vim.log.levels.ERROR)
    return
  end
  vim.fn.mkdir(samples_dir, 'p')
  local occupied = {}
  local scanner, scan_err = vim.uv.fs_scandir(samples_dir)
  if not scanner then
    vim.notify('pintia: 无法读取样例目录: ' .. tostring(scan_err), vim.log.levels.ERROR)
    return
  end
  while true do
    local name = vim.uv.fs_scandir_next(scanner)
    if not name then
      break
    end
    local token = name:match('^(%d+)%.in$') or name:match('^(%d+)%.out$')
    local number = token and tonumber(token)
    if number then
      occupied[number] = true
    end
  end
  local index = 1
  while occupied[index] do
    index = index + 1
  end
  local input_path = string.format('%s/samples/%d.in', ws.dir, index)
  local output_path = string.format('%s/samples/%d.out', ws.dir, index)
  local created = {}
  for _, path in ipairs({ input_path, output_path }) do
    local fd, err = vim.uv.fs_open(path, 'wx', 420)
    if not fd then
      for _, created_path in ipairs(created) do
        os.remove(created_path)
      end
      vim.notify('pintia: 无法创建样例文件: ' .. tostring(err), vim.log.levels.ERROR)
      return
    end
    vim.uv.fs_close(fd)
    created[#created + 1] = path
  end
  vim.cmd('split ' .. vim.fn.fnameescape(input_path))
  vim.cmd('vsplit ' .. vim.fn.fnameescape(output_path))
  vim.notify(string.format('pintia: 已创建样例 %d，编辑输入和期望输出后运行 :PintiaTest', index), vim.log.levels.INFO)
end

-- ---------------------------------------------------------------------------
-- test & submit
-- ---------------------------------------------------------------------------

--- Compose a complete program for a function (CODE_COMPLETION) problem:
--- the judge driver with the user's code embedded.
local function build_completion_source(driver, user_code)
  local markers = { '你的代码将被嵌在这里', '你的代码', 'YOUR CODE' }
  for _, m in ipairs(markers) do
    local s, e = driver:find(m, 1, true)
    if s then
      -- replace the whole comment block containing the marker
      local cs = 1
      local pos = 1
      while true do
        local p = driver:find('/*', pos, true)
        if not p or p >= s then
          break
        end
        cs = p
        pos = p + 2
      end
      local earlier_close = driver:find('*/', cs, true)
      local ce = driver:find('*/', e, true)
      if ce and (not earlier_close or earlier_close >= s) then
        return driver:sub(1, cs - 1) .. user_code .. driver:sub(ce + 2)
      end
      local line_start = (driver:sub(1, s - 1):match('.*()\n') or 0) + 1
      local line_end = driver:find('\n', e, true) or (#driver + 1)
      local line_prefix = driver:sub(line_start, s - 1)
      if line_prefix:match('^%s*//') or line_prefix:match('^%s*#') or line_prefix:match('^%s*%-%-') then
        return driver:sub(1, line_start - 1) .. user_code .. driver:sub(line_end)
      end
      return driver:sub(1, s - 1) .. user_code .. driver:sub(e + #m)
    end
  end
  -- no marker: insert the user's code just before main
  local main_pos = driver:find('int main', 1, true) or driver:find('public static void main', 1, true)
  if main_pos then
    return driver:sub(1, main_pos - 1) .. user_code .. '\n\n' .. driver:sub(main_pos)
  end
  return driver .. '\n' .. user_code
end
M._build_completion_source = build_completion_source

local function compiler_ext(compiler)
  local map = { GCC = 'c', CLANG = 'c', GXX = 'cpp', CLANGXX = 'cpp', JAVAC = 'java',
    PYTHON3 = 'py', PYTHON2 = 'py', GO = 'go', NODE = 'js', RUST = 'rs', KOTLIN = 'kt',
    RUBY = 'rb', BASH = 'sh', CLISP = 'lisp', FPC = 'pas', GHC = 'hs', LUA = 'lua',
    MCS = 'cs', OCAMLC = 'ml', PHP = 'php', PERL = 'pl' }
  return map[compiler] or 'cpp'
end

local function workspace_source(ws)
  local current = vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ':p')
  local root = vim.fn.fnamemodify(ws.dir, ':p'):gsub('/+$', '')
  if current:sub(1, #root + 1) == root .. '/' and vim.fn.filereadable(current) == 1
    and workspace.inside_workspace(ws.dir, current) and api.language_of(current, vim.bo.filetype) then
    return current
  end
  return workspace.find_source(ws.dir)
end

function M.remote_test()
  local ws = workspace.find(vim.api.nvim_buf_get_name(0)) or workspace.find(vim.fn.getcwd())
  if not ws then
    vim.notify('pintia: 请先在题目工作区中打开源码文件', vim.log.levels.WARN)
    return
  end
  if ws.meta.type == 'MULTIPLE_FILE' then
    vim.notify('pintia: 多文件题暂不支持远程自测', vim.log.levels.WARN)
    return
  end
  local file = workspace_source(ws)
  if not file or file == '' or vim.fn.filereadable(file) == 0 then
    vim.notify('pintia: 请先打开题目工作区中的源码文件', vim.log.levels.WARN)
    return
  end
  local win = float.open({
    title = '拼题A自定义测试 · <C-s> 运行 · Esc 取消',
    lines = { '' },
    width = 88,
    height = 16,
    follow = false,
    modifiable = true,
  })
  local function close()
    win.close()
  end
  local function run()
    local input = table.concat(vim.api.nvim_buf_get_lines(win.buf, 0, -1, false), '\n')
    close()
    submit.run(file, 'test', input)
  end
  vim.keymap.set({ 'n', 'i' }, '<C-s>', run, { buffer = win.buf, nowait = true, silent = true, desc = '运行远程自测' })
  vim.keymap.set({ 'n', 'i' }, '<Esc>', close, { buffer = win.buf, nowait = true, silent = true, desc = '取消自测' })
  vim.keymap.set('n', 'q', close, { buffer = win.buf, nowait = true, silent = true, desc = '取消自测' })
  vim.cmd('startinsert')
end

--- Local test: run the current file against the workspace samples with a
--- local compiler/interpreter (samples are pulled with :PintiaProblemSets /
--- workspace pull). Function problems are tested through their judge driver.
function M.test()
  local ws = workspace.find(vim.api.nvim_buf_get_name(0)) or workspace.find(vim.fn.getcwd())
  if not ws then
    vim.notify('pintia: 当前目录不在题目工作区（先 :PintiaProblemSets 拉题）', vim.log.levels.WARN)
    return
  end
  local file = workspace_source(ws)
  if not file then
    vim.notify('pintia: 工作区内没有源码文件', vim.log.levels.WARN)
    return
  end
  if ws.meta.type == 'MULTIPLE_FILE' and type(ws.meta.multipleFile) == 'table' then
    local multi = ws.meta.multipleFile
    local tools = {}
    for _, tool in ipairs(type(multi.tools) == 'table' and multi.tools or {}) do
      if type(tool) == 'string' and tool ~= '' then
        tools[#tools + 1] = tool
      end
    end
    if #tools > 0 then
      vim.notify('pintia: 这道多文件题依赖平台工具（' .. table.concat(tools, '、') .. '），当前本地 runner 不支持该构建流程', vim.log.levels.WARN)
      return
    end
    for _, entry in ipairs(type(multi.files) == 'table' and multi.files or {}) do
      local path = type(entry) == 'table' and entry.path or nil
      local name = type(path) == 'string' and path:match('[^/]+$'):lower() or ''
      if not (type(entry) == 'table' and entry.directory) and (name:match('^in[%w_-]*%.[%w]+$')
        or name:match('^out[%w_-]*%.[%w]+$')) then
        vim.notify('pintia: 这道多文件题通过文件读写判题，当前本地 runner 只支持标准输入/输出样例', vim.log.levels.WARN)
        return
      end
    end
  end
  if api.language_of(file, vim.bo.filetype) == 'SQL (SQL)' then
    vim.notify('pintia: SQL 题可远程提交；本地 SQL 样例运行暂未支持', vim.log.levels.WARN)
    return
  end

  -- Save source and edited custom sample buffers before loading their contents.
  local saved, save_failures = workspace.save_modified(ws.dir, file)
  if #save_failures > 0 then
    vim.notify('pintia: 有工作区文件无法保存，请修复后再运行本地测试：'
      .. vim.fn.fnamemodify(save_failures[1].path, ':t') .. ' (' .. save_failures[1].error .. ')', vim.log.levels.ERROR)
    return
  end
  local samples = workspace.read_samples(ws.dir)
  if #samples == 0 then
    vim.notify('pintia: 工作区没有 samples/（重新拉题会带上样例）', vim.log.levels.WARN)
    return
  end
  for _, sample in ipairs(samples) do
    if sample.missing_input or sample.missing_output then
      local missing = sample.missing_input and '.in' or '.out'
      vim.notify(string.format('pintia: %s 缺少样例文件 %s；补齐后再运行 :PintiaTest', sample.name, missing), vim.log.levels.WARN)
      return
    end
  end

  local build_dir, build_err = workspace.prepare_build_dir(ws.dir)
  if not build_dir then
    vim.notify('pintia: 无法安全使用本地构建目录: ' .. tostring(build_err), vim.log.levels.ERROR)
    return
  end

  local target = file
  local note = ''
  if ws.meta.type == 'CODE_COMPLETION' then
    if not ws.meta.driver then
      vim.notify('pintia: 题目缺少裁判测试程序样例，无法本地测试（可对照网页做）', vim.log.levels.ERROR)
      return
    end
    local fd = io.open(file, 'r')
    local source = fd and fd:read('*a') or ''
    if fd then fd:close() end
    target = string.format('%s/completion.%s', build_dir, compiler_ext(ws.meta.compiler))
    local target_stat = vim.uv.fs_lstat(target)
    if not workspace.inside_workspace(ws.dir, target) or (target_stat and target_stat.type == 'link') then
      vim.notify('pintia: 拒绝写入工作区之外的函数题构建文件', vim.log.levels.ERROR)
      return
    end
    local out = io.open(target, 'w')
    if not out then
      vim.notify('pintia: 无法写入函数题构建文件', vim.log.levels.ERROR)
      return
    end
    out:write(build_completion_source(ws.meta.driver, source))
    out:close()
    note = '（函数题：已把你的代码嵌入裁判测试程序）'
  end

  local runner = require('pintia.runner')
  local runner_language = {
    GCC = 'C', CLANG = 'C (clang)', GXX = 'C++', CLANGXX = 'C++ (clang++)', JAVAC = 'Java',
    PYTHON2 = 'Python 2', PYTHON3 = 'Python', RUBY = 'Ruby', BASH = 'Bash',
    CLISP = 'CommonLisp', FPC = 'Pascal', GHC = 'Haskell', LUA = 'Lua',
    MCS = 'C#', NODE = 'JavaScript', OCAMLC = 'OCaml', PHP = 'PHP',
    PERL = 'Perl', KOTLIN = 'Kotlin', RUST = 'Rust', GO = 'Go',
  }
  local preferred_language = api.language_for(file, vim.bo.filetype, ws.meta.compiler, config.get().default_language)
  local language = runner_language[api.compiler_of(preferred_language)] or runner.language_of(target, vim.bo.filetype)
  local source_files
  if ws.meta.type == 'MULTIPLE_FILE' and (language == 'C' or language == 'C (clang)' or language == 'C++'
    or language == 'C++ (clang++)' or language == 'Java') then
    local family = (language:find('^C%+%+') and 'C++') or (language:find('^C') and 'C') or language
    source_files = workspace.source_files(ws.dir, family)
    if #source_files == 0 or not vim.tbl_contains(source_files, target) then
      vim.notify('pintia: 多文件题需要工作区内可识别的入口源码（C、C++ 或 Java）', vim.log.levels.WARN)
      return
    end
  elseif ws.meta.type == 'MULTIPLE_FILE' then
    vim.notify('pintia: 多文件题的本地编译目前支持 C、C++ 和 Java', vim.log.levels.WARN)
    return
  end

  local log = { string.format('本地测试 %s · %s %s', vim.fn.fnamemodify(file, ':t'), ws.meta.label or '', ws.meta.title or '') }
  if note ~= '' then
    log[#log + 1] = note
  end
  log[#log + 1] = string.format('样例 %d 组', #samples)
  if #saved > 0 then
    log[#log + 1] = '已保存 ' .. table.concat(vim.tbl_map(function(p) return vim.fn.fnamemodify(p, ':t') end, saved), ' ')
  end
  log[#log + 1] = ''
  local win = float.open({ title = 'pintia 本地测试', lines = log, width = 88, height = 18 })

  runner.run({
    ws_dir = ws.dir,
    file_path = target,
    language = language,
    source_files = source_files,
    tests = samples,
    time_limit = math.max((tonumber(ws.meta.timeLimit) or 1000) / 1000, 1),
  }, {
    on_compile = function()
      log[#log + 1] = '  编译中…'
      win.set(log)
    end,
    on_result = function(_, entry)
      log[#log] = string.format('  %s %s  (%d ms)', entry.pass and '✓' or '✗', entry.name, entry.elapsed_ms)
      if entry.error then
        log[#log + 1] = '    ' .. entry.error
      elseif not entry.pass then
        log[#log + 1] = string.format('    首个差异在第 %s 行', tostring(entry.diff_line or '?'))
        log[#log + 1] = '    期望: ' .. tostring(entry.expected_line):sub(1, 160)
        log[#log + 1] = '    实际: ' .. tostring(entry.actual_line):sub(1, 160)
      end
      if entry.output_truncated then
        log[#log + 1] = '    程序输出已截断（每条流最多 1 MiB）'
      end
      log[#log + 1] = ''
      win.set(log)
    end,
    on_done = function(results, compile_output, cancelled)
      if cancelled then
        log[#log + 1] = '  已取消'
        win.set(log)
        vim.notify('pintia: 本地测试已取消', vim.log.levels.INFO)
        return
      end
      if compile_output then
        log[#log + 1] = '  编译失败：'
        local shown, shown_bytes, clipped = 0, 0, false
        for line in (compile_output .. '\n'):gmatch('(.-)\n') do
          if shown >= 500 or shown_bytes + #line > 50000 then
            clipped = true
            break
          end
          log[#log + 1] = '    ' .. line
          shown = shown + 1
          shown_bytes = shown_bytes + #line
        end
        if clipped then
          log[#log + 1] = '    编译输出已截断（最多 500 行或 50000 字节）'
        end
        win.set(log)
        return
      end
      local passed = 0
      for _, entry in ipairs(results) do
        if entry.pass then
          passed = passed + 1
        end
      end
      log[#log + 1] = string.format('  %d/%d 通过', passed, #results)
      win.set(log)
      vim.notify(string.format('pintia: 本地测试 %d/%d 通过', passed, #results),
        passed == #results and vim.log.levels.INFO or vim.log.levels.WARN)
    end,
  })
end

function M.cancel_test()
  local runner = require('pintia.runner')
  if not runner.cancel() then
    vim.notify('pintia: 当前没有正在运行的本地测试', vim.log.levels.INFO)
  end
end

function M.submit_cmd(file)
  submit.run(file, 'submit')
end

--- Follow an existing submission (default: the latest of the current problem).
function M.watch(submission_id, custom, retried)
  local function poll(sid, custom, was_retried)
    local log = { '监视提交 ' .. tostring(sid), '' }
    local win = float.open({ title = 'pintia 判题', lines = log, width = 88, height = 16 })
    submit.poll(sid, custom, function(data)
      local status = api.status_of(data)
      log[#log] = string.format('  %s %s', api.verdict_short(status), api.verdict_name(status))
      win.set(log)
    end, function(err, result)
      if is_auth_error(err) and not was_retried then
        local started = M.try_auto_relogin(function(ok)
          if ok then
            win.close()
            poll(sid, custom, true)
          else
            log[#log + 1] = '  自动登录失败，请 :PintiaLogin 后重试'
            win.set(log)
          end
        end)
        if started then
          log[#log + 1] = '  登录态失效，正在重新登录（需要完成验证码）…'
          win.set(log)
          return
        end
      end
      if err then
        log[#log + 1] = '  ⚠ ' .. (err.message or err.error or '查询判题结果失败')
      end
      if not result then
        win.set(log)
        return
      end
      local status = api.status_of(result)
      history.set_last_verdict(sid, api.verdict_short(status), api.verdict_name(status))
      history.set_submission_verdict(sid, api.verdict_short(status), api.verdict_name(status))
      for _, line in ipairs(submit.format_result(result)) do
        log[#log + 1] = line
      end
      win.set(log)
    end)
  end

  if submission_id and submission_id ~= '' then
    poll(submission_id, custom == true, retried == true)
    return
  end
  local ref = ref_of_workspace()
  if not ref then
    vim.notify('pintia: 用法 :PintiaWatch <submissionId>，或先进入题目工作区', vim.log.levels.WARN)
    return
  end
  api.last_submission(ref.psID, ref.pID, function(err, sub)
    if err and is_auth_error(err) and not retried then
      local started = M.try_auto_relogin(function(ok)
        if ok then
          M.watch(nil, false, true)
        else
          vim.notify('pintia 自动登录失败，请 :PintiaLogin 后重试', vim.log.levels.ERROR)
        end
      end)
      if started then
        return
      end
    end
    if err or not sub or not sub.id then
      vim.notify('pintia: 没有找到最近提交', vim.log.levels.WARN)
      return
    end
    poll(sub.id, false, retried == true)
  end)
end

function M.submissions()
  local items = {}
  for _, entry in ipairs(history.submissions()) do
    local ref = entry.ref or {}
    local when = os.date('%Y-%m-%d %H:%M', entry.at or os.time())
    local problem = string.format('%s %s', ref.label or '', entry.title or '')
    items[#items + 1] = {
      label = string.format('%s  %s  #%s  %s  %s %s', when, entry.custom and '[自测]' or '[提交]', tostring(entry.sid), entry.short or '…', entry.name or '判题中/未知', vim.trim(problem)),
      data = entry,
    }
  end
  if #items == 0 then
    vim.notify('pintia: 还没有本地提交记录', vim.log.levels.INFO)
    return
  end
  picker.select({
    title = '本地提交记录',
    hint = '回车重新监视该提交（远程自测会使用自测结果接口）',
    items = items,
    width = 104,
    height = 24,
    on_select = function(item)
      M.watch(item.data.sid, item.data.custom == true)
    end,
  })
end

-- ---------------------------------------------------------------------------
-- misc
-- ---------------------------------------------------------------------------

--- Render the current problem statement (markdown + LaTeX). Uses whatever
--- markdown-preview / peek.nvim plugin is installed, otherwise tells the
--- user what to install. For in-buffer rendering prefer markview.nvim or
--- render-markdown.nvim (they auto-attach to the statement buffer's
--- markdown filetype).
function M.preview()
  -- iamcco/markdown-preview.nvim
  if vim.fn.exists(':MarkdownPreview') == 2 then
    vim.cmd('MarkdownPreview')
    return
  end
  -- OXY2DEV/markview.nvim: render in the statement buffer itself
  local nok, mactions = pcall(require, 'markview.actions')
  if nok and mactions and mactions.attach then
    mactions.attach(vim.api.nvim_get_current_buf())
    return
  end
  -- toppair/peek.nvim
  local ok, peek = pcall(require, 'peek')
  if ok and peek.open then
    peek.open()
    return
  end
  vim.notify('pintia: 建议安装 markdown 预览插件获得题面渲染：\n'
    .. '  - iamcco/markdown-preview.nvim（浏览器渲染，支持 KaTeX 公式）\n'
    .. '  - toppair/peek.nvim（即时浏览器预览）\n'
    .. '  - OXY2DEV/markview.nvim（buffer 内渲染，含 LaTeX）\n'
    .. '  - MeanderingProgrammer/render-markdown.nvim（buffer 内渲染）', vim.log.levels.INFO)
end

function M.settings()
  require('pintia.ui.settings').open()
end

function M.dashboard()
  require('pintia.ui.dashboard').open({
    login = M.login,
    logout = M.logout,
    problem_sets = M.problem_sets,
    search = M.search,
    test = M.test,
    cancel_test = M.cancel_test,
    remote_test = M.remote_test,
    checkin = M.checkin,
    my_problem_sets = M.my_problem_sets,
    favorite = M.favorite,
    favorites = M.favorites,
    workspaces = M.workspaces,
    files = M.files,
    new_sample = M.new_sample,
    submissions = M.submissions,
    submit = M.submit_cmd,
    watch = M.watch,
    status = M.status,
    health = M.health,
    settings = M.settings,
    open_workspace = M.open_workspace,
  })
end

function M.health()
  local lines = { 'pintia.nvim health', '' }
  lines[#lines + 1] = 'curl: ' .. (vim.fn.executable('curl') == 1 and 'ok' or '缺少（必需）')
  lines[#lines + 1] = 'session: ' .. (api.load_session() and '存在本地会话' or '未登录/会话无效')
  local tools = {
    'g++', 'gcc', 'clang++', 'clang', 'javac', 'python3', 'python2', 'ruby', 'bash',
    'sbcl', 'fpc', 'ghc', 'lua', 'mcs', 'mono', 'node', 'ocamlc', 'php', 'perl',
    'kotlinc', 'rustc', 'go',
  }
  for _, tool in ipairs(tools) do
    lines[#lines + 1] = tool .. ': ' .. (vim.fn.executable(tool) == 1 and 'ok' or '未安装')
  end
  float.open({ title = 'pintia health', lines = lines, width = 64, height = #lines + 2 })
end

return M
