<#
claude-reload (Windows) - exit this Claude Code session, relaunch it on the newest installed
version, and resume the same conversation, in the same Orca pane.

Use it from inside Claude Code running in an Orca terminal (PowerShell or cmd):
    /relaunch            (slash command, ~/.claude/commands/relaunch.md)
    ! claude-reload      (bash mode - no model turn at all)

How it works
  1. Finds the claude.exe that owns it ($env:CLAUDE_PID, else the parent chain), reads its command line
     (Win32_Process) and the session id (<config dir>/sessions/<pid>.json, falling back to
     $env:CLAUDE_CODE_SESSION_ID). claude.exe's parent must be the pane's shell
     (PowerShell or cmd).
  2. Writes ~/.claude/reload/<session-id>.json and starts a hidden helper.
  3. The helper presses Ctrl+C in the pane (orca terminal send) until claude exits by
     itself - Windows has no SIGTERM, and a hard kill would skip claude's shutdown - then
     types `claude update ; claude <original flags> --resume <session-id>` into the same
     shell. That shell still has the original environment, so Orca integrations and
     Remote Control come back. The `claude update` is not optional: Claude Code only
     looks for a new version at startup, so without it the relaunch lands on whatever
     was installed at that instant and the fresh session shows
     "Update installed - Restart to update" all over again.

Needs an Orca terminal ($env:ORCA_TERMINAL_HANDLE). Elsewhere: /exit, then
`claude --resume <session-id>`.
Flags: --dry-run  show what would happen, change nothing.   -h, --help  this text.
Log: ~/.claude/reload/reload.log
#>
$ErrorActionPreference = 'Continue'
$HomeDir   = [Environment]::GetFolderPath('UserProfile')
$ConfigDir = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HomeDir '.claude' }
$StateDir  = Join-Path $HomeDir '.claude\reload'
$LogFile   = Join-Path $StateDir 'reload.log'
$Native    = Join-Path $HomeDir '.local\bin\claude.exe'
$Shells    = @('powershell.exe', 'pwsh.exe', 'cmd.exe')
# Flags that pick or create a session - the relaunch supplies its own --resume.
$DropFlags = @('-c', '--continue', '-r', '--resume', '--session-id', '--fork-session',
               '--from-pr', '--teleport', '--cloud', '-w', '--worktree')

function Fail([string]$msg) {
    [Console]::Error.WriteLine("claude-reload: $msg")
    exit 1
}

function Write-Log([string]$msg) {
    try {
        if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Path $StateDir -Force | Out-Null }
        Add-Content -LiteralPath $LogFile -Value ((Get-Date -Format 'yyyy-MM-dd HH:mm:ss ') + $msg) -Encoding UTF8
    } catch { }
}

function Show-Help {
    $t = Get-Content -LiteralPath $PSCommandPath -Raw
    $s = $t.IndexOf('<#') + 2
    Write-Output $t.Substring($s, $t.IndexOf('#>') - $s).Trim()
}

function Get-ProcTable {
    $t = @{}
    foreach ($p in Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId, Name, CommandLine, CreationDate) {
        $t[[int]$p.ProcessId] = $p
    }
    $t
}

function Find-Claude($procs) {
    $hint = 0
    [void][int]::TryParse("$env:CLAUDE_PID", [ref]$hint)               # Claude Code exports its own pid
    if ($hint -gt 0 -and $procs[$hint] -and $procs[$hint].Name -ieq 'claude.exe') { return $procs[$hint] }
    # Fallback: walk up. Git Bash breaks this chain (an MSYS bash in between exits), hence CLAUDE_PID.
    $id = [int]$procs[$PID].ParentProcessId
    $chain = @()
    for ($i = 0; $i -lt 16 -and $id -gt 4; $i++) {
        $p = $procs[$id]
        if (-not $p) { $chain += "$id(gone)"; break }
        if ($id -eq $hint -or $p.Name -ieq 'claude.exe') { return $p }
        $chain += "$id $($p.Name)"
        $id = [int]$p.ParentProcessId
    }
    Fail "not running inside Claude Code (no claude.exe ancestor; walked: $($chain -join ' <- '))"
}

function Get-SessionId([int]$claudePid) {
    $f = Join-Path $ConfigDir "sessions\$claudePid.json"
    try {
        $sid = (Get-Content -LiteralPath $f -Raw -ErrorAction Stop | ConvertFrom-Json).sessionId
        if ($sid) { return [string]$sid }
    } catch { }
    if ($env:CLAUDE_CODE_SESSION_ID) { return $env:CLAUDE_CODE_SESSION_ID }
    Fail "cannot tell which session pid $claudePid is running"
}

function Split-CommandLine([string]$cl) {
    if (-not ('ClaudeReload.Native' -as [type])) {
        Add-Type -Namespace ClaudeReload -Name Native -MemberDefinition @'
[DllImport("shell32.dll", SetLastError = true)]
public static extern IntPtr CommandLineToArgvW([MarshalAs(UnmanagedType.LPWStr)] string cmdLine, out int numArgs);
[DllImport("kernel32.dll")]
public static extern IntPtr LocalFree(IntPtr hMem);
'@
    }
    $n = 0
    $ptr = [ClaudeReload.Native]::CommandLineToArgvW($cl, [ref]$n)
    if ($ptr -eq [IntPtr]::Zero) { Fail 'cannot parse the claude command line' }
    try {
        $out = New-Object System.Collections.Generic.List[string]
        for ($i = 0; $i -lt $n; $i++) {
            $out.Add([Runtime.InteropServices.Marshal]::PtrToStringUni(
                [Runtime.InteropServices.Marshal]::ReadIntPtr($ptr, $i * [IntPtr]::Size)))
        }
        , $out.ToArray()
    } finally { [void][ClaudeReload.Native]::LocalFree($ptr) }
}

function Get-OptionSpecs([string]$exe) {
    # {flag: bool | one | opt | many} parsed from `claude --help` (case-sensitive keys).
    $specs = New-Object System.Collections.Hashtable ([StringComparer]::Ordinal)
    foreach ($line in (& $exe --help 2>$null)) {
        $m = [regex]::Match([string]$line, '^  (-[\w-]+(?:, -[\w-]+)*)(?: (<[^>]*>|\[[^\]]*\]))?(?:\s|$)')
        if (-not $m.Success) { continue }
        $val = $m.Groups[2].Value
        if (-not $val) { $kind = 'bool' }
        elseif ($val.Contains('...')) { $kind = 'many' }
        elseif ($val[0] -eq '<') { $kind = 'one' }
        else { $kind = 'opt' }
        foreach ($name in ($m.Groups[1].Value -split ', ')) { $specs[$name] = $kind }
    }
    if ($specs.Count -lt 20) { Fail 'could not parse `claude --help`; refusing to guess which arguments are flags' }
    $specs
}

function Get-CleanArgs([string[]]$argv, $specs) {
    # Keep the original flags, drop session-picking flags and any positional prompt.
    $keep = New-Object System.Collections.Generic.List[string]
    $i = 0
    while ($i -lt $argv.Count) {
        $a = $argv[$i]; $i++
        if ($a -eq '--') { break }                                  # everything after is a prompt
        if (-not $a.StartsWith('-') -or $a -eq '-') { continue }    # positional prompt - never replay it
        $hasEq = $a.Contains('=')
        $name = $a.Split([char]'=')[0]
        if ($name -ceq '-p' -or $name -ceq '--print') { Fail 'this session runs in --print mode; nothing to relaunch' }
        $kind = $specs[$name]
        if (-not $kind) { $kind = 'opt' }                           # unknown flag: keep a following value
        $vals = New-Object System.Collections.Generic.List[string]
        if (-not $hasEq) {
            if ($kind -eq 'one' -and $i -lt $argv.Count) { $vals.Add($argv[$i]); $i++ }
            elseif ($kind -eq 'opt' -and $i -lt $argv.Count -and -not $argv[$i].StartsWith('-')) { $vals.Add($argv[$i]); $i++ }
            elseif ($kind -eq 'many') { while ($i -lt $argv.Count -and -not $argv[$i].StartsWith('-')) { $vals.Add($argv[$i]); $i++ } }
        }
        if ($DropFlags -cnotcontains $name) { $keep.Add($a); $keep.AddRange($vals) }
    }
    , $keep.ToArray()
}

function ConvertTo-ShellArg([string]$a, [bool]$cmd) {
    if ($a -cmatch '^[A-Za-z0-9_\-\.\\/:=+]+$') { return $a }
    if (-not $cmd) { return "'" + $a.Replace("'", "''") + "'" }
    if ($a -match '["%]') { Fail "argument [$a] cannot be retyped safely into cmd.exe. Use /exit, then claude --resume <session>." }
    '"' + $a + '"'
}

function Find-Orca {
    $c = Get-Command orca.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($c) { return $c.Source }
    $p = Join-Path $env:LOCALAPPDATA 'Programs\orca\resources\bin\orca.exe'
    if (Test-Path -LiteralPath $p) { return $p }
    $null
}

function Test-Alive([int]$id, [string]$name) {
    $p = Get-Process -Id $id -ErrorAction SilentlyContinue
    [bool]($p -and $p.ProcessName -ieq $name)
}

function Invoke-Helper([string]$sid) {
    # Runs hidden and detached: Ctrl+C until claude exits, then type the relaunch.
    $path = Join-Path $StateDir "$sid.json"
    try {
        $s = Get-Content -LiteralPath $path -Raw -ErrorAction Stop | ConvertFrom-Json
        Remove-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    } catch { Write-Log "${sid}: helper cannot read its state file: $_"; return }
    # Two Ctrl+C bytes in ONE write: Claude Code exits on a double press, and one orca.exe
    # call takes ~1s on Windows - two separate sends never land inside the double-press window.
    $ctrlC = [string][char]3 + [string][char]3
    Start-Sleep -Milliseconds 2500                                  # let claude print this command's output
    Write-Log "${sid}: Ctrl+C -> claude pid $($s.claude_pid) via orca terminal $($s.handle)"
    for ($n = 0; $n -lt 3 -and (Test-Alive $s.claude_pid 'claude'); $n++) {
        $r = & $s.orca terminal send --terminal $s.handle --text $ctrlC 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0) { Write-Log "${sid}: orca send failed (exit $LASTEXITCODE) $($r.Trim())"; return }
        Start-Sleep -Milliseconds 1500
    }
    $deadline = (Get-Date).AddSeconds(15)
    while ((Test-Alive $s.claude_pid 'claude') -and (Get-Date) -lt $deadline) { Start-Sleep -Milliseconds 200 }
    if (Test-Alive $s.claude_pid 'claude') {
        Write-Log "${sid}: claude still running after Ctrl+C x2 (x3) + 15s - giving up, nothing relaunched"
        return
    }
    Start-Sleep -Milliseconds 800                                   # PowerShell redraws its prompt
    if (-not (Test-Alive $s.shell_pid $s.shell_name)) {
        Write-Log "${sid}: pane shell $($s.shell_pid) is gone - run ``$($s.command)`` in a new PowerShell"
        return
    }
    # No --enter: Orca still sees an agent in this pane and would bracketed-paste the text, which
    # cmd/PowerShell then run literally ("[200~claude"). Send it verbatim, then a bare CR.
    $r = & $s.orca terminal send --terminal $s.handle --text $s.command 2>&1 | Out-String
    if ($LASTEXITCODE -eq 0) { $r = & $s.orca terminal send --terminal $s.handle --text "`r" 2>&1 | Out-String }
    Write-Log "${sid}: typed relaunch, exit $LASTEXITCODE $($r.Trim() -replace '\s+', ' ')"
}

# ---- main ----
$opts = @($args)
if ($opts.Count -ge 2 -and $opts[0] -ceq '__helper') {
    try { Invoke-Helper $opts[1] } catch { Write-Log "$($opts[1]): helper error $_" }
    exit 0
}
if ($opts -contains '-h' -or $opts -contains '--help') { Show-Help; exit 0 }
$unknown = @($opts | Where-Object { $_ -ne '--dry-run' })
if ($unknown.Count) { Fail "unknown argument '$($unknown[0])' (usage: claude-reload [--dry-run])" }   # never relaunch on a typo
$dry = $opts -contains '--dry-run'

$procs  = Get-ProcTable
$claude = Find-Claude $procs
$cpid   = [int]$claude.ProcessId
$shell  = $procs[[int]$claude.ParentProcessId]
$sid    = Get-SessionId $cpid
if (-not $shell) { Fail "claude's parent process is gone. Use /exit, then ``claude --resume $sid``." }
if ($shell.Name -ieq 'claude.exe') { Fail 'this is a background claude session (no terminal pane of its own); nothing to relaunch into' }
if ($Shells -notcontains $shell.Name.ToLower()) {
    Fail "claude was not started from PowerShell or cmd (parent is `"$($shell.Name)`"). Use /exit, then ``claude --resume $sid``."
}
$argv   = Split-CommandLine $claude.CommandLine
$specs  = Get-OptionSpecs $(if (Test-Path -LiteralPath $Native) { $Native } else { $argv[0] })
$rest   = if ($argv.Count -gt 1) { $argv[1..($argv.Count - 1)] } else { @() }
$keep   = Get-CleanArgs $rest $specs
$isCmd  = $shell.Name -ieq 'cmd.exe'
$relaunch = ((@('claude') + @($keep | ForEach-Object { ConvertTo-ShellArg $_ $isCmd }) + @('--resume', $sid)) -join ' ')
# Update before relaunching: Claude Code only looks for a new version at startup, so a
# bare relaunch lands on the binary installed at that instant and the fresh session then
# finds a newer one and shows "Update installed - Restart to update" again. Running it in
# the pane keeps the download visible. Separator ';' in PowerShell, '&' in cmd - never
# '&&': the session must come back even when the update fails.
# No `cd` here, unlike the POSIX version - Windows shells hold the cwd as a string rather
# than a directory handle, and cmd.exe cannot have a UNC path as its current directory.
$cmd    = $(if (Test-Path -LiteralPath $Native) {
    'claude update' + $(if ($isCmd) { ' & ' } else { ' ; ' }) + $relaunch
} else { $relaunch })
$handle = $env:ORCA_TERMINAL_HANDLE
$orca   = Find-Orca

if ($dry) {
    Write-Output "claude pid $cpid (shell $($shell.Name) pid $($shell.ProcessId)), session $sid"
    Write-Output "run   $cmd"
    Write-Output ("pane  " + $(if ($handle -and $orca) { "orca terminal $handle" } else { 'none - not an Orca terminal, relaunch would refuse' }))
    exit 0
}
if (-not $handle -or -not $orca) {
    Fail "not in an Orca terminal (or orca.exe not found) - Windows cannot stop claude gracefully from outside. Use /exit, then ``$cmd``."
}

if (-not (Test-Path -LiteralPath $StateDir)) { New-Item -ItemType Directory -Path $StateDir -Force | Out-Null }
$state = [ordered]@{
    session_id = $sid; claude_pid = $cpid; shell_pid = [int]$shell.ProcessId
    shell_name = [IO.Path]::GetFileNameWithoutExtension($shell.Name)
    handle = $handle; orca = $orca; command = $cmd; created = (Get-Date).ToString('o')
}
$state | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $StateDir "$sid.json") -Encoding UTF8
Start-Process -FilePath 'powershell.exe' -WindowStyle Hidden -ArgumentList @(
    '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
    '-File', ('"' + $PSCommandPath + '"'), '__helper', $sid)
Write-Log "${sid}: relaunch requested (claude pid $cpid, shell $($shell.Name) $($shell.ProcessId)): $cmd"
Write-Output "Relaunching session $($sid.Substring(0, 8))... on the newest version in ~3s (Ctrl+C via orca, then: $cmd)"
