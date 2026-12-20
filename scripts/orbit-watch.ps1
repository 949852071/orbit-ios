<#
  Orbit 后台看守程序（Windows）

  由 start-bridge.ps1 -InstallAutostart 复制到 %USERPROFILE%\.orbit-bridge 并在登录时启动，
  不需要手动运行。它每 5 秒看一次：
    - 跟随模式：Antigravity（桌面版或命令行 agy）开着就启动 orbit-bridge，
                全部关掉超过一段时间后停掉 orbit-bridge
    - 常驻模式：一直保持 orbit-bridge 运行
  orbit-bridge 意外退出时会自动重启。日志在同目录的 watcher.log。
#>
param([string]$Config)

$ErrorActionPreference = 'Continue'
if (-not $Config) { $Config = Join-Path $PSScriptRoot 'autostart.json' }
$Dir      = Split-Path -Parent $Config
$LogFile  = Join-Path $Dir 'watcher.log'
$StopFlag = Join-Path $Dir 'watcher.stop'
$BridgePidFile  = Join-Path $Dir 'bridge.pid'
$WatcherPidFile = Join-Path $Dir 'watcher.pid'

function Log($m) {
  try {
    if ((Test-Path $LogFile) -and ((Get-Item $LogFile).Length -gt 1MB)) {
      Move-Item -Force $LogFile "$LogFile.1"
    }
    Add-Content -Path $LogFile -Value ('{0}  {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $m) -Encoding UTF8
  } catch {}
}

$created = $false
$mutex = New-Object System.Threading.Mutex($true, 'Local\OrbitBridgeWatcher', [ref]$created)
if (-not $created) { exit 0 }   # 已经有一个看守程序在跑

if (-not (Test-Path $Config)) { Log "找不到配置文件 $Config，退出"; exit 1 }
$cfg = Get-Content -Raw -Encoding UTF8 $Config | ConvertFrom-Json
foreach ($p in $cfg.env.PSObject.Properties) { Set-Item -Path "env:$($p.Name)" -Value ([string]$p.Value) }
$mode  = if ($cfg.mode) { [string]$cfg.mode } else { 'follow' }
$grace = if ($cfg.graceSeconds) { [int]$cfg.graceSeconds } else { 15 }
$watch = @($cfg.watch | ForEach-Object { ([string]$_).ToLower() })

Remove-Item -Force $StopFlag -ErrorAction SilentlyContinue
Set-Content -Path $WatcherPidFile -Value $PID -Encoding ASCII
Log "看守程序启动（模式：$mode，关注：$($watch -join ', ')）"

function Quote-Arg([string]$a) {
  if ($a -ne '' -and $a -notmatch '[\s"]') { return $a }
  $s = $a -replace '(\\*)"', '$1$1\"'
  $s = $s -replace '(\\+)$', '$1$1'
  return '"' + $s + '"'
}

function Get-BridgeTree([int]$root) {
  $all = @(Get-CimInstance Win32_Process -Property ProcessId, ParentProcessId -ErrorAction SilentlyContinue)
  $ids = New-Object System.Collections.Generic.HashSet[int]
  [void]$ids.Add($root)
  $grew = $true
  while ($grew) {
    $grew = $false
    foreach ($p in $all) {
      if ($ids.Contains([int]$p.ParentProcessId) -and $ids.Add([int]$p.ProcessId)) { $grew = $true }
    }
  }
  return $ids
}

function Test-Watched {
  if ($watch.Count -eq 0) { return $false }
  $mine = if ($script:bridge -and -not $script:bridge.HasExited) { Get-BridgeTree $script:bridge.Id } else { $null }
  $procs = @(Get-CimInstance Win32_Process -Property Name, ProcessId, CommandLine -ErrorAction SilentlyContinue)
  foreach ($p in $procs) {
    if (-not $p.Name -or -not ($watch -contains $p.Name.ToLower())) { continue }
    if ($mine -and $mine.Contains([int]$p.ProcessId)) { continue }       # orbit-bridge 自己拉起的 agy
    if ($p.CommandLine -and $p.CommandLine -match '\sacp(\s|$)') { continue }
    return $true
  }
  return $false
}

$script:bridge = $null
$startedAt = [datetime]::MinValue
$lastWanted = [datetime]::MinValue
$backoff = 0

function Start-Bridge {
  $argLine = (@($cfg.bridgeJs) + @($cfg.args) | ForEach-Object { Quote-Arg ([string]$_) }) -join ' '
  try {
    $script:bridge = Start-Process -FilePath $cfg.node -ArgumentList $argLine -WorkingDirectory $cfg.bridgeDir `
      -WindowStyle Hidden -PassThru `
      -RedirectStandardOutput (Join-Path $Dir 'bridge.out.log') -RedirectStandardError (Join-Path $Dir 'bridge.err.log')
    $script:startedAt = Get-Date
    Set-Content -Path $BridgePidFile -Value $script:bridge.Id -Encoding ASCII
    Log "已启动 orbit-bridge（进程 $($script:bridge.Id)）"
  } catch {
    $script:bridge = $null
    Log "启动 orbit-bridge 失败：$($_.Exception.Message)"
  }
}

function Stop-Bridge([string]$why) {
  if ($script:bridge -and -not $script:bridge.HasExited) {
    & taskkill.exe /PID $script:bridge.Id /T /F *> $null
    Log "已停止 orbit-bridge（$why）"
  }
  $script:bridge = $null
  Remove-Item -Force $BridgePidFile -ErrorAction SilentlyContinue
}

try {
  while ($true) {
    if (Test-Path $StopFlag) { Stop-Bridge '收到停止命令'; Remove-Item -Force $StopFlag -ErrorAction SilentlyContinue; break }

    $want = ($mode -eq 'always') -or (Test-Watched)
    $now = Get-Date
    if ($want) { $lastWanted = $now }
    $running = $script:bridge -and -not $script:bridge.HasExited

    if (-not $running -and $script:bridge) {
      $life = ($now - $startedAt).TotalSeconds
      Log "orbit-bridge 退出了（运行了 $([int]$life) 秒），详情看 bridge.err.log"
      $script:bridge = $null
      Remove-Item -Force $BridgePidFile -ErrorAction SilentlyContinue
      $backoff = if ($life -lt 30) { [Math]::Min(60, [Math]::Max(5, $backoff * 2)) } else { 0 }
    }

    if ($want -and -not $running) {
      if ($backoff -gt 0 -and ($now - $startedAt).TotalSeconds -lt $backoff) { Start-Sleep -Seconds 5; continue }
      Start-Bridge
    } elseif ($running -and -not $want -and ($now - $lastWanted).TotalSeconds -ge $grace) {
      Stop-Bridge 'Antigravity 已关闭'
      $backoff = 0
    }
    Start-Sleep -Seconds 5
  }
} finally {
  Stop-Bridge '看守程序退出'
  Remove-Item -Force $WatcherPidFile -ErrorAction SilentlyContinue
  Log '看守程序退出'
  $mutex.ReleaseMutex()
}
