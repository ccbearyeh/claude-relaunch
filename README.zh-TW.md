# claude-relaunch

**讓 Claude Code 換上最新版重開，並接回同一段對話 —— 同一個 pane、同樣的啟動參數、
同樣的環境變數。一個指令，大約兩秒。**

*[English README](README.md)*

```
/relaunch
```

---

## 為什麼需要它

Claude Code 會在背景自動更新，但正在跑的 session 會一直用舊版，直到你重開為止。
手動重開要 `/exit`、找出 session id、打 `claude --resume <id>`，還得記得當初帶了哪些參數
（`--model`、`--plugin-dir …`、`--dangerously-skip-permissions`、`--add-dir …`）。
如果終端機或 IDE 當初啟動 `claude` 時為了自己的整合功能注入了環境變數，手動重開也會一併遺失。

新版 Claude Code 內建了 `/restart`，但只要 Remote Control 連線中它就會拒絕執行 ——
而設定裡開了 `remoteControlAtStartup: true` 的話，每個 session 都是連線中。

`/relaunch` 把整個來回一次做完：

- **同一段對話** —— 用確切的 session id 接回，不是「最近一個」（好幾個 pane 共用同一個目錄時那只是用猜的）。
- **同樣的參數** —— 原封不動重放當初的命令列，只拿掉「選 session」和「帶 prompt」的部分。
- **同樣的環境** —— 原行程的完整環境變數，一個 byte 都不差，所以 pane／IDE 整合和 Remote Control 都會回來。
- **最新版** —— 重開之前會先跑 `claude update`。Claude Code 只在啟動時檢查新版，
  少了這一步，重開就只是接上「那一瞬間剛好裝好的版本」，新 session 又會冒出
  「Update installed · Restart to update」。

## 運作方式

```
/relaunch  （或  ! claude-reload）
  │
  ├─ claude-reload            在 session 裡執行，立刻返回
  │    1. 從自己的 shell 往上找到 claude 行程
  │    2. 讀出 claude 確切的 argv + 環境變數（macOS KERN_PROCARGS2）和工作目錄
  │    3. 找出 session id（~/.claude/sessions/<pid>.json，否則 $CLAUDE_CODE_SESSION_ID）
  │    4. 全部存到 ~/.claude/reload/<session-id>.json   （權限 600）
  │    5. 分離出一個背景 helper
  │
  ├─ helper                   脫離 claude 獨立執行，claude 結束後仍在
  │    對 claude 送 SIGTERM（正常關閉）→ 等 pane 的 shell 提示字元回來
  │    → 在 pane 裡打入 `cd <cwd> ; claude-relaunch <session-id>`（herdr 或 Orca）
  │
  └─ claude-relaunch
       讀取並刪除狀態檔，等原工作目錄出現並進入，跑 `claude update`，
       再用原本的環境變數 exec
       claude <原參數> --resume <session-id>
```

## 需求

- **macOS**（`bin/`；Windows 請看 [Windows](#windows)）。用 `sysctl(KERN_PROCARGS2)` 讀行程參數與環境變數，其餘靠 `ps` 和 `lsof`。不支援 Linux。
- **PATH 上有 `python3`**（Homebrew、python.org 或 Xcode Command Line Tools 皆可）。只用標準函式庫，不必裝套件。
- **Claude Code 是從互動式 shell 啟動的**（zsh、bash、fish…）。如果 `claude` 本身就是 pane 的主行程，
  結束它會把 pane 一起關掉，所以工具會拒絕執行。
- **要全自動重開，得在 [herdr](https://herdr.dev) 或 [Orca](https://github.com/stablyai/orca) 的 pane 裡。**
  helper 用 `herdr pane run`／`orca terminal send` 把指令打進 pane。其他環境下 claude 一樣會正常結束，
  你自己打 `claude-relaunch` 即可 —— 30 分鐘內不用帶參數。

已在 macOS 27 的 Orca pane 中以 Claude Code 2.1.316 實測。herdr 路徑用相同方式實作，但還沒實測過。

## 安裝

```sh
git clone https://github.com/ccbearyeh/claude-relaunch.git
cd claude-relaunch

# 1. 兩支腳本放進 shell PATH 上的任一目錄
#    （~/.local/bin 就是原生 Claude Code 安裝程式放 `claude` 的地方）：
install -m 755 bin/claude-reload bin/claude-relaunch ~/.local/bin/

# 2. 斜線指令：
mkdir -p ~/.claude/commands
cp commands/relaunch.md ~/.claude/commands/
```

新開的 Claude Code session 就會有 `/relaunch`。想在不重開任何東西的情況下確認設定：

```sh
! claude-reload --dry-run
```

```
claude pid 97325 (shell zsh pid 97309), session 3f2a9c1e-7b4d-4e8a-9c2f-1d5e6a7b8c9d
cwd   /Users/you/project
run   /Users/you/.local/bin/claude --dangerously-skip-permissions --resume 3f2a9c1e-…
env   71 vars from the original launch (values not shown)
pane  orca
```

想讓 `/relaunch` 回覆別的文字（例如「重啟中…」），改 `~/.claude/commands/relaunch.md` 最後一行即可。

## 用法

| 指令 | 作用 |
|---|---|
| `/relaunch` | 斜線指令。會花一個極短的模型回合（回覆「Relaunching…」）。模型不能自行觸發（`disable-model-invocation: true`）。 |
| `! claude-reload` | 從 Claude Code 的 bash 模式做同一件事 —— 完全不經過模型。 |
| `claude-reload --dry-run` | 只顯示會怎麼重開，什麼都不動。 |
| `claude-relaunch [session-id]` | 只有 macOS。後半段。pane 沒辦法被自動打字時自己輸入。不帶參數就取最近 30 分鐘內最新的一筆待重開紀錄。 |

## 會保留什麼

| 保留 | 拿掉 |
|---|---|
| 當初帶的每個參數 —— `--model`、`--plugin-dir`、`--add-dir`、`--dangerously-skip-permissions`… | 選擇或建立 session 的參數：`-c/--continue`、`-r/--resume`、`--session-id`、`--fork-session`、`-w/--worktree`、`--from-pr`、`--teleport`、`--cloud` —— 重開時會自己加 `--resume <id>` |
| 完整的原始環境變數 | 當初帶的位置參數 prompt（絕不重放） |
| 原本的工作目錄 | |

哪些參數要帶值，是從新版 binary 的 `claude --help` 解析出來的，所以 Claude Code 新增參數時
不必更新這個工具。解析不出來就拒絕執行，不用猜的。`--print`／`-p` 模式的 session 會被拒絕 —— 沒有東西可以接回。

## 安全性

- 啟動環境可能含有機密 —— 你 export 的 API key、IDE 注入的 hook token。狀態檔以 `600`
  權限寫在 `700` 目錄裡，內容絕不印出，`claude-relaunch` 在 exec claude 之前就會刪掉它。
- 如果重開沒有完成，狀態檔會留在 `~/.claude/reload/`。執行 `claude-relaunch` 會把它用掉；不然請自行刪除。
- 兩支腳本都以 `python3 -I` 執行（隔離模式：忽略 `PYTHON*` 環境變數、目前目錄和使用者 site-packages）。

## 疑難排解

helper 的每一步都記在 `~/.claude/reload/reload.log`。

| 症狀 | 處理 |
|---|---|
| claude 結束了但沒有重開 | 在 pane 裡打 `claude-relaunch`。看 log 了解為什麼沒辦法打字進 pane。 |
| log 寫 `claude still running after 20s` | 沒有重開任何東西。`/exit` 之後打 `claude-relaunch`。 |
| `claude was not started from a shell` | 這個 pane 直接執行 `claude`。用 `/exit`，再 `claude --resume <session-id>`。 |
| claude 啟動時說 `The current directory no longer exists` | 工作目錄在網路分享上，而它被卸載又重新掛載，pane 的 shell 還握著已經失效的目錄 handle。手動修法是 `cd ..` 再 `cd -`；`/relaunch` 現在會自己做掉。 |
| 重開幾秒後更新提示又出現 | 只會發生在比這版更舊的腳本上：`claude-relaunch` 現在會在 exec 前跑 `claude update`。 |
| Orca 的 `orca terminal send` 記下 `provider: unsupported` 警告 | 無害 —— 文字一樣送得到。 |

## Windows

[`windows/`](windows) 裡有 PowerShell 移植版。它在 Windows 上的
[Orca](https://github.com/stablyai/orca) 終端機裡做同樣的事，斜線指令也用同一個 `/relaunch` 檔案。

**需求**

- **Git for Windows。** Claude Code 的 `!` 和 Bash 工具都經過 Git Bash 執行，由它跑 `claude-reload` 這個 shim，
  shim 再交給 `claude-reload.ps1`。
- **Windows PowerShell 5.1**（Windows 10/11 與 Server 2016 以上內建），不必另外安裝。
- **Claude Code 是從跑 PowerShell 或 cmd 的 Orca 終端機啟動的。** 不在 Orca 裡、或是背景 session
  （由另一個 `claude.exe` 啟動的 `claude.exe`），工具會拒絕執行，並印出要手動執行的指令。

**安裝**（在 Git Bash 裡）：

```sh
git clone https://github.com/ccbearyeh/claude-relaunch.git
cd claude-relaunch

# 1. 兩個檔案放在同一個目錄，而且要在 Git Bash 的 PATH 上
#    （~/bin 通常就是 —— 用 echo $PATH 確認）：
mkdir -p ~/bin
cp windows/claude-reload windows/claude-reload.ps1 ~/bin/

# 2. 斜線指令（和 macOS 同一個檔案）：
mkdir -p ~/.claude/commands
cp commands/relaunch.md ~/.claude/commands/
```

在 Orca 終端機裡的 Claude Code session 中確認：

```
! claude-reload --dry-run
```

```
claude pid 4120 (shell powershell.exe pid 3968), session 9b1e4d2c-5a7f-4c3e-8d6b-2f0a1c3e5b7d
run   claude update ; claude --model sonnet --name 'my task' --resume 9b1e4d2c-5a7f-4c3e-8d6b-2f0a1c3e5b7d
pane  orca terminal term_3c8f1a2b-…
```

**和 macOS 版的差別**

Windows 沒有 SIGTERM，一個行程也讀不到另一個行程的環境變數。所以：

- 結束 claude 的方式就跟你自己按一樣：helper 用 `orca terminal send` 在 pane 裡按兩次 Ctrl+C，
  讓 Claude Code 自己正常關閉。
- 沒有 `claude-relaunch` 這一步。helper 直接把 `claude update ; claude <原參數> --resume <id>`
  打進同一個 shell —— 那個 shell 還保有當初啟動 claude 時的環境變數，`claude` 也會像你親手輸入時
  一樣被解析。分隔符在 PowerShell 是 `;`、在 cmd 是 `&`，刻意不用 `&&`：就算更新失敗，session 也要回來。
- 不像 macOS 版，Windows 這邊重開前「不」加 `cd`：Windows 的 shell 把工作目錄存成字串而不是目錄
  handle，而 cmd.exe 根本不能用 UNC 路徑當目前目錄。
- 參數從行程的命令列（`Win32_Process`）讀出；保留／拿掉的規則和 `claude --help` 解析方式都和 macOS 版相同。
- 狀態檔 `~/.claude/reload/<session-id>.json` 只有行程 id、Orca 終端機 handle 和命令列，沒有環境變數的值；
  helper 一啟動就會刪掉它。每一步都記在 `~/.claude/reload/reload.log`。

要改腳本的話，有三個 Windows 特有的細節：用 `$env:CLAUDE_PID` 找 claude，因為 Git Bash 會讓父行程鏈斷掉；
兩個 Ctrl+C 位元組一次送出，因為每次呼叫 `orca.exe` 大約要一秒，比 Claude Code「連按兩次」的時間窗還長；
指令不加 `--enter` 送出、再另外送一個 carriage return，因為加了 `--enter` 時，Orca 若還以為 pane 裡在跑 agent
就會用 bracketed paste，cmd 會把 `[200~claude` 當成指令。

| 症狀 | 處理 |
|---|---|
| `not in an Orca terminal` | 用 `/exit`，再執行訊息裡印出的 `claude … --resume …` 指令。 |
| `this is a background claude session` | 它沒有自己的 pane，沒有地方可以重開。 |
| log 寫 `claude still running after Ctrl+C` | 沒有重開任何東西。`/exit` 之後打 `claude --resume <session-id>`。 |

已在 Windows Server 2019 上的 Orca 1.4.250 PowerShell 與 cmd 終端機中，以 Claude Code 2.1.323 實測
（Windows PowerShell 5.1、Git for Windows 2.54）；加上 `claude update` 之後又以 2.1.337 重測一次。
`pwsh` 終端機會被接受，但還沒實測過。

## 檔案

```
bin/claude-reload      前半段：記下 session、結束 claude、安排重開
bin/claude-relaunch    後半段：用存下的參數 + 環境 + --resume 執行 claude
commands/relaunch.md   /relaunch 斜線指令（macOS 與 Windows 共用）

windows/claude-reload      Git Bash shim，負責呼叫 claude-reload.ps1
windows/claude-reload.ps1  Windows 版：整個重開流程（PowerShell 5.1）
```

## 授權

[MIT](LICENSE)。與 Anthropic 無關。
