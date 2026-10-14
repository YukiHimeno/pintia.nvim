# pintia.nvim

拼题A（[pintia.cn](https://pintia.cn)）在 Neovim 里。

```
┌───────────────────────────── Pintia 题集 ──────────────────────────────┐
│> 编程题集                                                              │
│ 输入模糊过滤 · <C-n>/<C-p> 选择 · <CR> 打开 · <C-o> 只看题面 · Esc 关闭 │
│─────────────────────────────────────────────────────────────────────────│
│    1001   A1001  Hello World                             10分          │
└─────────────────────────────────────────────────────────────────────────┘
```

## 使用

一个命令进去，之后只用方向键：

```
:Pintia
```
> 亦可在设置中换成 :PTA

面板分四段：操作（题集、提交等入口）、当前工作区信息、最近题目、账号状态。`j/k` 移动，回车执行，`q` 关闭。

- 题集/题目列表里回车 = 拉取到工作区：题面 buffer + 源码/题目文件 + `tcd` 到题目目录；`<C-o>` 只看题面
- 题目列表里 `<C-s>` 可直接收藏/取消收藏，翻页后操作会留在当前页
- 题目列表目前只包含编程题、函数题和多文件题；其他题型暂不支持
- 本地测试用本地编译器跑样例，提交走拼题A云端判题；未登录时先 `:PintiaLogin`
- 远程自测可将自定义输入交给拼题A评测机，不作为正式提交
- 最近题目和收藏会优先打开已存在的本地工作区，可离线返回；本地没有时再拉取
- 提交/测试前会自动保存工作区里未保存的修改：就地写入，不动窗口布局、标签页和焦点

插件不注册任何默认键位：

```lua
vim.keymap.set('n', '<leader>p', '<cmd>Pintia<cr>', { desc = 'pintia' })
```

所有功能也是普通函数：`require('pintia').problem_sets()`、`.problems()`、`.test()`、`.submit_cmd()`、`.watch()`。

### 列表界面

`picker = 'auto'`（默认）在检测到 snacks.nvim、telescope.nvim 或 fzf-lua 时把普通列表交给 `vim.ui.select`；一个都没有时用内置浮动选择器（中文子序列过滤）。需要分页或快捷操作的列表使用内置选择器，以保留这些交互。想固定普通列表的界面：`picker = 'builtin'` 或 `picker = 'ui'`。

内置选择器里：直接输入即过滤，`↑`/`↓`（或 `<C-n>`/`<C-p>`）移动高亮、回车打开；题目列表用 `<C-o>` 只看题面、`<C-s>` 收藏/取消收藏；大型题集按 `<C-f>`/`<C-b>` 按需翻页。按一次 `Esc` 进入普通模式，那里 `j`/`k`/方向键也能走、`i` 回到过滤输入、`q` 关闭。

## 安装

依赖 Neovim 0.10+（用到 `vim.system`），外部只有命令行工具 `curl`。

手动安装（零配置）：

```bash
git clone https://github.com/YukiHimeno/pintia.nvim \
  ~/.config/nvim/pack/pintia/start/pintia.nvim
```

或者直接把它放进 runtimepath：

```lua
vim.opt.rtp:prepend('~/src/pintia.nvim')
```

调整默认值可以调用 `setup()`，也可以直接用 `:PintiaSetup` 在面板里改（保存到 `config.json`，重启仍生效，且优先于 `setup()`；留空恢复默认）。

```lua
require('pintia').setup({
  -- workdir = vim.fn.stdpath('data') .. '/pintia/workspace',
  -- session_file = vim.fn.stdpath('data') .. '/pintia/session.json',
  -- poll_interval = 2000,
  -- judge_timeout = 180,
  -- picker = 'auto',          -- 'auto' | 'builtin' | 'ui'
  -- default_language = 'C++ (g++)',
  -- command_prefix = 'Pintia', -- 注册命令的前缀：'Pintia' 或 'PTA'
})
```

## 登录

`:PintiaLogin` 弹出菜单，支持三种方式：

1. **微信扫码登录**：终端直接显示二维码（需要 `qrencode`，否则打印网页链接），微信扫码确认后自动保存会话
2. **账号密码登录**：邮箱/手机号 + 密码。登录时会打开一个只含腾讯验证码（Tencent TCaptcha）的小页面，完成验证后继续；密码只保存在当前 Neovim 进程内，登录态失效时会自动再次登录（再让你完成一次验证码）
3. **PTASession cookie 登录**：粘贴浏览器里的 cookie

会话 cookie 保存到 `session.json`；POSIX 系统会将文件权限设为仅当前用户可读写，Windows 沿用数据目录 ACL。下次启动可继续使用。账号密码不写入磁盘；重启后若登录态失效，需要重新登录。`:PintiaLogout` 退出。

## 命令

下面以 `:Pintia*` 为例；把 `command_prefix` 设成 `'PTA'` 后，同样的命令注册为 `:PTA*`（例如 `:PTASubmit`），并立即注销旧前缀。在 `:PintiaSetup` 里也能切换。

| 命令 | 说明 |
| --- | --- |
| `:Pintia` | 浮动操作面板（推荐入口） |
| `:PintiaSetup` | 交互式设置：工作区目录、列表界面、超时等 |
| `:PintiaLogin` / `:PintiaLogout` | 登录 / 退出 |
| `:PintiaStatus` | 账号、工作区、样例、源码一览 |
| `:PintiaProblemSets` | 题集选择器（登录后也显示我的有效题集） |
| `:PintiaMyProblemSets` | 浏览当前账号已加入的题集，可选有效题集或全部历史题集 |
| `:PintiaSearch` / `:PintiaRefreshSearch` | 跨已加入和公开题集搜索题目；索引按账号隔离保存，可离线过滤，`<C-s>` 收藏、`<C-r>` 刷新 |

首次搜索会分批同步可访问题集的编程题、函数题和多文件题索引（公共目录实测约一分钟）；后续搜索使用本地缓存，筛选无需联网。刷新失败的题集会沿用上次缓存。索引保存在 Neovim 数据目录，并按 Pintia 账号隔离。
| `:PintiaCheckin` | 领取每日签到奖励 |
| `:PintiaFavorite` / `:PintiaFavorites` | 收藏当前工作区题目 / 打开收藏夹（列表中按 `<C-d>` 移除） |
| `:PintiaWorkspaces` | 浏览并离线打开工作区目录下的全部已拉取题目 |
| `:PintiaFiles` | 在当前工作区选择并打开本地文件（含多文件题子目录） |
| `:PintiaNewSample` | 为当前题目新建一组本地输入/期望输出样例 |
| `:PintiaSubmissions` | 浏览本地保存的提交记录并重新监视旧提交 |
| `:PintiaProblems <psID> [名称]` | 指定题集的题目列表 |
| `:PintiaPull [psID] [pID]` | 浏览题集/题目或按 ID 直接拉取题目工作区 |
| `:PintiaTest` | 本地编译器跑样例（函数题自动嵌入裁判程序） |
| `:PintiaCancelTest` | 停止正在运行的本地测试 |
| `:PintiaRemoteTest` | 在多行输入窗填写自定义数据，按 `<C-s>` 在拼题A评测机测试（不计为正式提交） |
| `:PintiaSubmit [文件]` | 提交当前文件并跟踪判题 |
| `:PintiaWatch [submissionId] [custom]` | 监视判题（缺省盯当前题最近一次提交；自测 ID 加 `custom`） |
| `:PintiaPreview` | 题面预览（markdown + LaTeX） |
| `:PintiaHealth` | 环境自检（curl / 编译器 / 会话） |

## 题面渲染

题面 buffer 的 `filetype` 是 `markdown`，直接配第三方插件即可：

- **buffer 内渲染**：`OXY2DEV/markview.nvim`（含 LaTeX 公式）、`MeanderingProgrammer/render-markdown.nvim`
- **浏览器渲染**：`iamcco/markdown-preview.nvim` 或 `toppair/peek.nvim`，然后 `:PintiaPreview`（前者还需在 `MarkdownPreview` 的前端已通过 KaTeX 渲染公式）

## 工作区

题面 buffer 和作答文件会一起打开、一起关闭；同时开多题时每对互不影响（以工作区目录为单位配对）。

```
<workdir>/
└── <题集名>/
    └── A1001-Hello_World/
        ├── statement.md    # 题面（markdown）
        ├── meta.json       # 题集ID/题目ID/语言所需信息
        ├── main.cpp        # 你的代码
        └── samples/1.in 1.out   # 样例
```

在题目目录（或其子目录）里打开任意文件，`:PintiaTest` / `:PintiaSubmit` / `:PintiaWatch` 都会自动找到工作区。

多文件题（`MULTIPLE_FILE`）会拉取题面和平台提供的初始文件到工作区，支持在本地浏览和编辑。重复拉取会保留现有样例和初始文件，避免覆盖个人修改。`:PintiaTest` 可在标准输入/输出模式的 C、C++、Java 多源码题中编译同语言源码并运行样例；依赖平台专用工具或通过文件读写判题的题目会提示当前 runner 不支持，避免给出误导结果。远程提交与远程自测暂未支持。

## 说明

- 会话走站点自身的 REST API（与网页前端同一套），登录后所有请求带 `PTASession` cookie
- 登录密码只用于当前 Neovim 进程内的自动重登，不会持久化；重启 Neovim 后若登录过期，请重新登录
- 收藏与提交历史按账号隔离，保存在本地数据目录，不会上传
- `:PintiaTest` 在本地编译并跑 samples/；支持 C/C++、Java、Python 2/3、Ruby、Bash、Common Lisp、Pascal、Haskell、Lua、C#（`mcs` + `mono`）、JavaScript、OCaml、PHP、Perl、Kotlin、Rust 与 Go（需自行安装对应编译器/运行时）。函数题（CODE_COMPLETION）会把你的代码嵌入裁判测试程序样例后编译运行。
- 样例输出不一致时，本地测试会指出第一处不同的行号，并显示该行的期望值与实际值。
- 判题响应提供时，WA/RE 等结果会显示服务端错误提示、检查器反馈、用例 stdout/stderr、退出码与触发限制；平台隐藏输出时会遵守 `showOutput`。
- SQL 源文件可提交到 Pintia；SQL 样例的本地运行当前尚未支持。
- 重新拉取工作区时不会覆盖已有样例文件或多文件题初始文件；要重置某个文件请手动删除，再拉取。
- 判题码 `WAITING`/`JUDGING`（或 `queued >= 0`）表示仍在评测；网络临时错误和服务端 5xx 会退避重试，轮询间隔与超时可在 `opts` 里调整

## 开发测试

运行不需要账号或网络的回归用例：

```sh
nvim --headless -u NONE -l tests/qa.lua
```

## 致谢

[vscode-pintia](https://github.com/jinzcdev/vscode-pintia)

## License

MIT
