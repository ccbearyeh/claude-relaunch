# claude-relaunch

**Restart Claude Code on its newest version and pick up the same conversation —
same pane, same flags, same environment. One command, about two seconds.**

*[中文說明 / Traditional Chinese README](README.zh-TW.md)*

```
/relaunch
```

---

## Why

Claude Code updates itself in the background, but a running session keeps the old
binary until you restart it. Doing that by hand means `/exit`, digging up the session
id, `claude --resume <id>`, and remembering every flag you started with
(`--model`, `--plugin-dir …`, `--dangerously-skip-permissions`, `--add-dir …`). If your
terminal or IDE injected environment variables for its own integrations when it first
launched `claude`, a hand-typed restart loses those too.

Recent Claude Code versions ship a built-in `/restart`, but it refuses to run while
Remote Control is connected — and with `remoteControlAtStartup: true` in your
settings, that is every session.

`/relaunch` does the whole round trip for you:

- **Same conversation** — resumes the exact session id, not "the most recent one"
  (which is a guess when several panes share a directory).
- **Same flags** — replays the original command line, minus anything that picks a
  session or carries a prompt.
- **Same environment** — the original process's full environment, byte for byte, so
  pane / IDE integrations and Remote Control come back.
- **Newest binary** — `claude update` runs just before the relaunch. Claude Code only
  looks for a new version at startup, so without that step a relaunch lands on whatever
  was installed at that instant and the fresh session shows
  "Update installed · Restart to update" all over again.

## How it works

```
/relaunch  (or  ! claude-reload)
  │
  ├─ claude-reload            runs inside the session, returns immediately
  │    1. walks up from its own shell to the claude process
  │    2. reads claude's exact argv + environment (macOS KERN_PROCARGS2) and its cwd
  │    3. finds the session id (~/.claude/sessions/<pid>.json, else $CLAUDE_CODE_SESSION_ID)
  │    4. saves all of it to ~/.claude/reload/<session-id>.json   (mode 600)
  │    5. detaches a helper
  │
  ├─ helper                   detached, survives claude's exit
  │    SIGTERM claude (graceful shutdown) → wait for the pane's shell prompt
  │    → type `cd <cwd> ; claude-relaunch <session-id>` into the pane (herdr or Orca)
  │
  └─ claude-relaunch
       reads and deletes the state file, waits for the original cwd to exist and enters
       it, runs `claude update`, then execs
       claude <original flags> --resume <session-id>  with the original environment
```

## Requirements

- **macOS** for `bin/` — on Windows, see [Windows](#windows). Process arguments and
  environment are read with `sysctl(KERN_PROCARGS2)`; `ps` and `lsof` do the rest.
  Linux is not supported.
- **`python3` on your PATH** (Homebrew, python.org, or the Xcode Command Line Tools).
  Standard library only — no packages.
- **Claude Code started from an interactive shell** (zsh, bash, fish, …). If `claude`
  is the pane's own process, exiting it would close the pane, so the tool refuses.
- **For the fully automatic restart, a [herdr](https://herdr.dev) or
  [Orca](https://github.com/stablyai/orca) terminal pane.** The helper types into the
  pane with `herdr pane run` / `orca terminal send`. Anywhere else, claude still exits
  cleanly and you type `claude-relaunch` yourself — no argument needed within 30 minutes.

Tested live with Claude Code 2.1.316 in an Orca pane on macOS 27. The herdr path is
implemented the same way but has not been tested live yet.

## Install

```sh
git clone https://github.com/ccbearyeh/claude-relaunch.git
cd claude-relaunch

# 1. The two scripts, into any directory on your shell's PATH
#    (~/.local/bin is where the native Claude Code installer puts `claude`):
install -m 755 bin/claude-reload bin/claude-relaunch ~/.local/bin/

# 2. The slash command:
mkdir -p ~/.claude/commands
cp commands/relaunch.md ~/.claude/commands/
```

`/relaunch` shows up in new Claude Code sessions. Check the setup without restarting
anything:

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

## Usage

| Command | What it does |
|---|---|
| `/relaunch` | Slash command. Costs one tiny model turn (the reply "Relaunching…"). The model cannot trigger it on its own (`disable-model-invocation: true`). |
| `! claude-reload` | Same thing from Claude Code's bash mode — no model turn at all. |
| `claude-reload --dry-run` | Show what would be relaunched; change nothing. |
| `claude-relaunch [session-id]` | macOS only. The second half. Type it yourself if the pane could not be typed into. With no argument it takes the newest pending relaunch from the last 30 minutes. |

## What carries over

| Kept | Dropped |
|---|---|
| Every flag you started with — `--model`, `--plugin-dir`, `--add-dir`, `--dangerously-skip-permissions`, … | Flags that pick or create a session: `-c/--continue`, `-r/--resume`, `--session-id`, `--fork-session`, `-w/--worktree`, `--from-pr`, `--teleport`, `--cloud` — the relaunch adds its own `--resume <id>` |
| The full original environment | The positional prompt you started with (never replayed) |
| The original working directory | |

Which flags take a value is read from the new binary's `claude --help`, so new flags
are handled without updating this tool. If the help text cannot be parsed, it refuses
rather than guessing. `--print` / `-p` sessions are refused — there is nothing to resume.

## Security notes

- The launch environment can contain secrets — API keys you exported, hook tokens an
  IDE injected. The state file is written mode `600` inside a `700` directory, its
  values are never printed, and `claude-relaunch` deletes it before it execs claude.
- If a relaunch does not complete, the state file stays in `~/.claude/reload/`.
  `claude-relaunch` consumes it; otherwise delete it yourself.
- Both scripts run under `python3 -I` (isolated mode: ignores `PYTHON*` variables, the
  current directory and user site-packages).

## Troubleshooting

Everything the helper does is logged to `~/.claude/reload/reload.log`.

| Symptom | Fix |
|---|---|
| Claude exited but did not come back | Type `claude-relaunch` in the pane. Check the log for why the pane could not be typed into. |
| Log says `claude still running after 20s` | Nothing was relaunched. `/exit`, then `claude-relaunch`. |
| `claude was not started from a shell` | The pane runs `claude` directly. Use `/exit`, then `claude --resume <session-id>`. |
| `The current directory no longer exists` when claude starts | The working tree sits on a network share that was unmounted and remounted, so the pane's shell holds a dead directory handle. `cd ..` then `cd -` repairs it by hand; `/relaunch` now does it for you. |
| The update banner is back seconds after a relaunch | Only with scripts older than this: `claude-relaunch` now runs `claude update` before the exec. |
| Orca logs a `provider: unsupported` warning from `orca terminal send` | Harmless — the text is still delivered. |

## Windows

A PowerShell port lives in [`windows/`](windows). It does the same round trip in an
[Orca](https://github.com/stablyai/orca) terminal on Windows and uses the same
`/relaunch` command file.

**Requirements**

- **Git for Windows.** Claude Code's `!` and Bash tool run through Git Bash, which runs
  the `claude-reload` shim; the shim hands off to `claude-reload.ps1`.
- **Windows PowerShell 5.1** (built into Windows 10/11 and Server 2016+). Nothing to install.
- **Claude Code started from an Orca terminal running PowerShell or cmd.** Outside Orca,
  and for background sessions (a `claude.exe` started by another `claude.exe`), the tool
  refuses and prints the command to run by hand.

**Install** (in Git Bash):

```sh
git clone https://github.com/ccbearyeh/claude-relaunch.git
cd claude-relaunch

# 1. Both files, side by side, into a directory on Git Bash's PATH
#    (~/bin usually is - check with: echo $PATH):
mkdir -p ~/bin
cp windows/claude-reload windows/claude-reload.ps1 ~/bin/

# 2. The slash command (the same file as on macOS):
mkdir -p ~/.claude/commands
cp commands/relaunch.md ~/.claude/commands/
```

Check it from a Claude Code session in an Orca terminal:

```
! claude-reload --dry-run
```

```
claude pid 4120 (shell powershell.exe pid 3968), session 9b1e4d2c-5a7f-4c3e-8d6b-2f0a1c3e5b7d
run   claude update ; claude --model sonnet --name 'my task' --resume 9b1e4d2c-5a7f-4c3e-8d6b-2f0a1c3e5b7d
pane  orca terminal term_3c8f1a2b-…
```

**How it differs from macOS**

Windows has no SIGTERM, and one process cannot read another's environment. So:

- claude is stopped the way you would stop it: the helper presses Ctrl+C twice in the
  pane with `orca terminal send`, and Claude Code shuts down by itself.
- There is no `claude-relaunch` step. The helper types
  `claude update ; claude <original flags> --resume <id>` straight into the same shell,
  which still has the environment it launched claude with, and `claude` resolves there
  exactly as if you typed it. The separator is `;` in PowerShell and `&` in cmd - never
  `&&`, so the session still comes back when the update fails.
- No `cd` before the relaunch, unlike macOS: Windows shells keep the working directory as
  a string rather than a directory handle, and cmd.exe cannot hold a UNC path as its
  current directory at all.
- The flags come from the process command line (`Win32_Process`); which ones are kept or
  dropped follows the same rules and the same `claude --help` parsing as on macOS.
- The state file `~/.claude/reload/<session-id>.json` holds process ids, the Orca terminal
  handle and the command line - no environment values. The helper deletes it when it
  starts. Everything is logged to `~/.claude/reload/reload.log`.

Three Windows-specific details, in case you change the script: it finds claude through
`$env:CLAUDE_PID`, because Git Bash breaks the parent-process chain; it sends both Ctrl+C
bytes in one write, because one `orca.exe` call takes about a second, longer than Claude
Code's double-press window; and it types the command without `--enter` and then sends a
bare carriage return, because with `--enter` Orca bracketed-pastes into a pane it still
thinks runs an agent, and cmd would run `[200~claude`.

| Symptom | Fix |
|---|---|
| `not in an Orca terminal` | Use `/exit`, then run the `claude … --resume …` command the message prints. |
| `this is a background claude session` | It has no pane of its own - nothing to relaunch into. |
| Log says `claude still running after Ctrl+C` | Nothing was relaunched. `/exit`, then `claude --resume <session-id>`. |

Tested live with Claude Code 2.1.323 in Orca 1.4.250 PowerShell and cmd terminals on
Windows Server 2019 (Windows PowerShell 5.1, Git for Windows 2.54), and again with 2.1.337
after the `claude update` change. `pwsh` terminals are accepted but untested.

## Files

```
bin/claude-reload      first half: capture the session, stop claude, schedule the relaunch
bin/claude-relaunch    second half: exec claude with the saved flags + env + --resume
commands/relaunch.md   the /relaunch slash command (macOS and Windows)

windows/claude-reload      Git Bash shim that runs claude-reload.ps1
windows/claude-reload.ps1  Windows: the whole round trip (PowerShell 5.1)
```

## License

[MIT](LICENSE). Not affiliated with Anthropic.
