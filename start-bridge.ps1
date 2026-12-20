<#
  Orbit 电脑端一键安装 + 启动（Windows）

    powershell -ExecutionPolicy Bypass -File start-bridge.ps1
    powershell -ExecutionPolicy Bypass -File start-bridge.ps1 -Workspace D:\code\a,D:\code\b
    powershell -ExecutionPolicy Bypass -File start-bridge.ps1 -Reset      # 重新选项目目录
    powershell -ExecutionPolicy Bypass -File start-bridge.ps1 -Check      # 只安装和检查，不启动

  跟着 Antigravity 自动启动（登录 Windows 后在后台看着，Antigravity 开着才运行，关掉就停）：
    powershell -ExecutionPolicy Bypass -File start-bridge.ps1 -InstallAutostart
    powershell -ExecutionPolicy Bypass -File start-bridge.ps1 -InstallAutostart -Always   # 登录后一直运行
    powershell -ExecutionPolicy Bypass -File start-bridge.ps1 -Status | -Pair | -Stop | -UninstallAutostart
  -WatchProcess 可以改成看别的程序，比如 -WatchProcess Antigravity,agy

  其他参数（--port、--rotate-key、--public-url 等）原样交给 orbit-bridge。
  也可以直接双击 start-bridge.cmd。

  会自动安装的东西，都只来自官方渠道：
    - Node.js：系统里没有 18 以上的版本时，从 nodejs.org 下载官方 zip 包，校验 SHA-256 后
               放到 %USERPROFILE%\.orbit-bridge\node，不需要管理员权限，不改系统设置
    - orbit-bridge 的 npm 依赖：只装在 bridge 文件夹里
  Antigravity CLI 没装时，会告诉你去官方文档复制 Windows 安装命令。
#>
param(
  [switch]$Check,
  [switch]$Reset,
  [string[]]$Workspace,
  [switch]$InstallAutostart,
  [switch]$Always,
  [string[]]$WatchProcess,
  [switch]$UninstallAutostart,
  [switch]$Status,
  [switch]$Stop,
  [switch]$Pair
)
$Rest = @($args)   # 其余参数原样交给 orbit-bridge

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$ProgressPreference = 'SilentlyContinue'

$ScriptDir  = Split-Path -Parent $MyInvocation.MyCommand.Path
$BridgeDir  = Join-Path $ScriptDir 'bridge'
$ConfDir    = if ($env:ORBIT_CONFIG_DIR) { $env:ORBIT_CONFIG_DIR } else { Join-Path $HOME '.orbit-bridge' }
$WsFile     = Join-Path $ConfDir 'workspaces.txt'
$NodeHome   = Join-Path $ConfDir 'node'
$NodeLine   = if ($env:ORBIT_NODE_LINE) { $env:ORBIT_NODE_LINE } else { 'latest-v22.x' }
$AgyDocs    = 'https://antigravity.google/docs/getting-started'
$InvokedFrom = (Get-Location).Path

function Ok($m)   { Write-Host "  [OK] $m" -ForegroundColor Green }
function Info($m) { Write-Host "  ...  $m" -ForegroundColor Cyan }
function Warn($m) { Write-Host "  [!]  $m" -ForegroundColor Yellow }
function Die($m)  { Write-Host "  [X]  $m" -ForegroundColor Red; exit 1 }
function Interactive { return [Environment]::UserInteractive -and -not [Console]::IsInputRedirected }

Write-Host ''
Write-Host 'Orbit 电脑端一键安装 + 启动（Windows）'
Write-Host '--------------------------------------'

New-Item -ItemType Directory -Force -Path $ConfDir | Out-Null

# ------------------------------------------------------------ 后台跟随启动（管理命令）
$AutoJson    = Join-Path $ConfDir 'autostart.json'
$WatchScript = Join-Path $ConfDir 'orbit-watch.ps1'
$WatchVbs    = Join-Path $ConfDir 'orbit-watch.vbs'
$StopFlag    = Join-Path $ConfDir 'watcher.stop'
$StartupVbs  = Join-Path ([Environment]::GetFolderPath('Startup')) 'Orbit Bridge.vbs'
$TaskName    = 'OrbitBridge'

function Get-PidProc($file, [string[]]$names) {
  if (-not (Test-Path $file)) { return $null }
  $id = 0
  $txt = [string](Get-Content $file -ErrorAction SilentlyContinue | Select-Object -First 1)
  if (-not [int]::TryParse($txt.Trim(), [ref]$id)) { return $null }
  $p = Get-Process -Id $id -ErrorAction SilentlyContinue
  if ($p -and ($names -contains $p.ProcessName.ToLower())) { return $p }
  return $null
}
function Get-Watcher { Get-PidProc (Join-Path $ConfDir 'watcher.pid') @('powershell', 'pwsh') }
function Get-BgBridge { Get-PidProc (Join-Path $ConfDir 'bridge.pid') @('node') }
function Get-AutostartKind {
  $t = $null
  try { $t = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue } catch {}
  if ($t) { return '计划任务（登录时启动）' }
  if (Test-Path $StartupVbs) { return '启动文件夹（登录时启动）' }
  return $null
}

function Stop-Watcher {
  $w = Get-Watcher
  if (-not $w) {
    $b = Get-BgBridge
    if ($b) { & taskkill.exe /PID $b.Id /T /F *> $null }
    return $false
  }
  Set-Content -Path $StopFlag -Value 'stop' -Encoding ASCII
  for ($i = 0; $i -lt 30 -and -not $w.HasExited; $i++) { Start-Sleep -Milliseconds 500; $w.Refresh() }
  if (-not $w.HasExited) {
    $b = Get-BgBridge
    if ($b) { & taskkill.exe /PID $b.Id /T /F *> $null }
    & taskkill.exe /PID $w.Id /T /F *> $null
  }
  Remove-Item -Force $StopFlag, (Join-Path $ConfDir 'watcher.pid'), (Join-Path $ConfDir 'bridge.pid') -ErrorAction SilentlyContinue
  return $true
}

function Start-Watcher {
  Start-Process -FilePath 'wscript.exe' -ArgumentList "`"$WatchVbs`"" | Out-Null
  for ($i = 0; $i -lt 20 -and -not (Get-Watcher); $i++) { Start-Sleep -Milliseconds 500 }
  return [bool](Get-Watcher)
}

if ($Status) {
  $kind = Get-AutostartKind
  $cfg = if (Test-Path $AutoJson) { Get-Content -Raw -Encoding UTF8 $AutoJson | ConvertFrom-Json } else { $null }
  if ($kind -and $cfg) {
    $m = if ($cfg.mode -eq 'always') { '常驻（登录后一直运行）' } else { "跟随 $(@($cfg.watch) -join ' / ')" }
    Ok "开机自启：$kind，模式：$m"
  } else {
    Warn '没有设置开机自启。用 -InstallAutostart 设置。'
  }
  $w = Get-Watcher
  if ($w) { Ok "看守程序在运行（进程 $($w.Id)）" } else { Warn '看守程序没在运行' }
  $b = Get-BgBridge
  if ($b) { Ok "orbit-bridge 在运行（进程 $($b.Id)）" } else { Info 'orbit-bridge 现在没在运行' }
  $log = Join-Path $ConfDir 'watcher.log'
  if (Test-Path $log) {
    Write-Host ''
    Write-Host '  最近的记录：'
    Get-Content -Tail 8 -Encoding UTF8 $log | ForEach-Object { Write-Host "    $_" }
  }
  exit 0
}

if ($Stop) {
  if (Stop-Watcher) { Ok '后台的 orbit-bridge 和看守程序都停了。下次登录还会自动启动，不想要的话用 -UninstallAutostart。' }
  else { Info '后台没有在运行的看守程序。' }
  exit 0
}

if ($UninstallAutostart) {
  [void](Stop-Watcher)
  try { Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue } catch {}
  Remove-Item -Force $StartupVbs, $AutoJson, $WatchVbs, $WatchScript -ErrorAction SilentlyContinue
  Ok "开机自启已取消。配对密钥和记住的工作区还在 $ConfDir 里。"
  exit 0
}

if (-not $InstallAutostart -and -not $Pair -and -not $Check -and ((Get-Watcher) -or (Get-BgBridge))) {
  Warn '后台已经有 Orbit 看守程序在运行，再开一个会抢同一个端口。'
  Write-Host '     看配对二维码：start-bridge.ps1 -Pair'
  Write-Host '     看运行状态：  start-bridge.ps1 -Status'
  Write-Host '     停掉后台：    start-bridge.ps1 -Stop'
  exit 1
}


# ------------------------------------------------------------ Node.js
function Test-NodeOk {
  $n = Get-Command node -ErrorAction SilentlyContinue
  if (-not $n) { return $false }
  try { $major = [int](& node -p "process.versions.node.split('.')[0]") } catch { return $false }
  return $major -ge 18
}

function Install-Node {
  $arch = switch ($env:PROCESSOR_ARCHITECTURE) {
    'AMD64' { 'x64' } 'ARM64' { 'arm64' } 'x86' { 'x86' }
    default { Die "不支持的 CPU 架构：$($env:PROCESSOR_ARCHITECTURE)，请手动安装 Node.js 18 以上。" }
  }
  $base = "https://nodejs.org/dist/$NodeLine"
  $tmp = Join-Path ([IO.Path]::GetTempPath()) ("orbit-node-" + [Guid]::NewGuid().ToString('N'))
  New-Item -ItemType Directory -Path $tmp | Out-Null
  try {
    Info "从 nodejs.org 下载 Node.js（$NodeLine，win-$arch）"
    $sums = (Invoke-WebRequest -UseBasicParsing "$base/SHASUMS256.txt").Content
    $line = ($sums -split "`n") | Where-Object { $_ -match "node-v[0-9.]+-win-$arch\.zip$" } | Select-Object -First 1
    if (-not $line) { Die "nodejs.org 上没有 win-$arch 的 zip 包。" }
    $parts = $line.Trim() -split '\s+'
    $expected = $parts[0].ToLower(); $file = $parts[1]
    $zip = Join-Path $tmp $file
    Invoke-WebRequest -UseBasicParsing "$base/$file" -OutFile $zip
    $actual = (Get-FileHash -Algorithm SHA256 $zip).Hash.ToLower()
    if ($actual -ne $expected) { Die 'Node.js 安装包校验不通过，已停止。' }
    Expand-Archive -Path $zip -DestinationPath $tmp -Force
    $inner = Join-Path $tmp ($file -replace '\.zip$', '')
    if (Test-Path $NodeHome) { Remove-Item -Recurse -Force $NodeHome }
    Move-Item $inner $NodeHome
    Ok "Node.js 已装到 $NodeHome"
  } finally {
    Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
  }
}

if (Test-Path (Join-Path $NodeHome 'node.exe')) { $env:PATH = "$NodeHome;$env:PATH" }
if (-not (Test-NodeOk)) {
  if (Get-Command node -ErrorAction SilentlyContinue) {
    Warn "系统里的 Node.js 是 $(& node -v)，太旧了，另装一份新的（不影响系统那份）。"
  }
  Install-Node
  $env:PATH = "$NodeHome;$env:PATH"
  if (-not (Test-NodeOk)) { Die 'Node.js 安装后还是不可用。' }
}
Ok "Node.js $(& node -v)（$((Get-Command node).Source)）"

# ------------------------------------------------------------ Antigravity CLI
$AgentCmd = $env:ORBIT_AGENT_CMD
$AgyPath = $null
if ($AgentCmd) {
  Ok "代理命令：$AgentCmd（来自 ORBIT_AGENT_CMD）"
} else {
  $agy = Get-Command agy -ErrorAction SilentlyContinue
  if (-not $agy) {
    foreach ($p in @("$env:LOCALAPPDATA\Programs\agy\agy.exe", "$HOME\.local\bin\agy.exe", "$HOME\.local\bin\agy.cmd")) {
      if (Test-Path $p) { $agy = Get-Item $p; break }
    }
  }
  if (-not $agy) {
    Warn '没找到 Antigravity CLI（agy）。'
    Write-Host "     请打开官方文档 $AgyDocs ，在 Antigravity CLI 的 Windows（PowerShell）标签里"
    Write-Host '     复制官方安装命令运行，装好后重新打开 PowerShell 再运行这个脚本。'
    Write-Host '     装在别的位置的话，可以这样指定：$env:ORBIT_AGENT_CMD = ''"C:\完整路径\agy.exe" acp'''
    exit 1
  }
  $AgyPath = if ($agy.Source) { $agy.Source } else { $agy.FullName }
  & $AgyPath acp --help *> $null
  if ($LASTEXITCODE -ne 0) { Die '这个版本的 agy 不支持 acp，请按官方文档升级 Antigravity CLI。' }
  $ver = (& $AgyPath --version 2>$null | Select-Object -First 1)
  Ok "Antigravity CLI：$ver（$AgyPath）"
  $AgentCmd = "`"$AgyPath`" acp"
}

# ------------------------------------------------------------ npm 依赖
if (-not (Test-Path (Join-Path $BridgeDir 'node_modules\ws')) -or -not (Test-Path (Join-Path $BridgeDir 'node_modules\qrcode-terminal'))) {
  Info '安装 orbit-bridge 的依赖（只装在 bridge 文件夹里）'
  Push-Location $BridgeDir
  try {
    & npm install --omit=dev --no-audit --no-fund --loglevel=error
    if ($LASTEXITCODE -ne 0) { Die '依赖安装失败。网络不好的话可以先换镜像：npm config set registry https://registry.npmmirror.com' }
  } finally { Pop-Location }
}
Ok 'orbit-bridge 依赖已就绪'

# ------------------------------------------------------------ 登录
if ($AgyPath) {
  & $AgyPath login --status *> $null
  if ($LASTEXITCODE -eq 0) {
    Ok 'Antigravity 已登录'
  } elseif (Interactive) {
    Write-Host ''
    Write-Host '  还没登录 Antigravity。浏览器会打开登录页，用你的 Google 账号登录后回到这里。'
    & $AgyPath login
    & $AgyPath login --status *> $null
    if ($LASTEXITCODE -eq 0) { Ok '登录成功' } else { Warn '还没登录成功，之后也可以在手机 App 里点「登录」，或者运行 agy login' }
  } else {
    Warn 'Antigravity 还没登录。请运行 agy login'
  }
}

if ($Check) {
  Write-Host ''
  Write-Host '安装和检查都完成了。去掉 -Check 就会启动。'
  exit 0
}

# ------------------------------------------------------------ 工作区
if ($Reset -and (Test-Path $WsFile)) { Remove-Item $WsFile }
$ws = @()
if ($Workspace) {
  foreach ($d in $Workspace) {
    if (-not (Test-Path $d -PathType Container)) { Die "目录不存在：$d" }
    $ws += (Resolve-Path $d).Path
  }
} elseif ((Test-Path $WsFile) -and (Get-Content $WsFile | Where-Object { $_ })) {
  foreach ($d in (Get-Content $WsFile | Where-Object { $_ })) {
    if (Test-Path $d -PathType Container) { $ws += $d } else { Warn "记住的目录不见了，已跳过：$d" }
  }
  if (-not $ws) { Die '记住的目录都不存在了，用 -Reset 重新选。' }
} else {
  $default = if ($InvokedFrom -eq $ScriptDir) { $HOME } else { $InvokedFrom }
  if (Interactive) {
    Write-Host ''
    Write-Host '  手机只能在你允许的项目目录里开会话。'
    Write-Host "  输入一个或多个目录，用英文分号 ; 分开（直接回车就用 $default）："
    $line = Read-Host '  >'
    if (-not $line) { $line = $default }
    foreach ($d in ($line -split ';')) {
      $d = $d.Trim().Trim('"')
      if (-not $d) { continue }
      if (Test-Path $d -PathType Container) { $ws += (Resolve-Path $d).Path } else { Warn "跳过不存在的目录：$d" }
    }
    if (-not $ws) { Die '没有可用的目录。' }
  } else {
    $ws = @($default)
  }
}
Set-Content -Path $WsFile -Value $ws -Encoding UTF8
Ok "工作区：$($ws -join '; ')"

$wsArgs = @()
foreach ($d in $ws) { $wsArgs += @('-w', $d) }

# ------------------------------------------------------------ Tailscale
$advArgs = @()
if (-not ($Rest -contains '--advertise') -and (Get-Command tailscale -ErrorAction SilentlyContinue)) {
  $tsIp = (& tailscale ip -4 2>$null | Select-Object -First 1)
  if ($tsIp) {
    $advArgs = @('--advertise', $tsIp.Trim())
    Ok "检测到 Tailscale，二维码里用 $($tsIp.Trim())，出门在外也能连"
  }
}

# ------------------------------------------------------------ 启动
$bridgeJs = Join-Path $BridgeDir 'src\bridge.js'
$passArgs = @($Rest | Where-Object { $_ -ne '--rotate-key' })
$rotate = $Rest -contains '--rotate-key'

if ($Pair) {
  Set-Location $BridgeDir
  $pairArgs = @($bridgeJs, '--agent-cmd', $AgentCmd, '--config-dir', $ConfDir) + $advArgs + $wsArgs + $passArgs + @('--print-pair')
  if ($rotate) { $pairArgs += '--rotate-key' }
  & node @pairArgs
  $code = $LASTEXITCODE
  if ($rotate) {
    $b = Get-BgBridge
    if ($b) { & taskkill.exe /PID $b.Id /T /F *> $null; Info '后台的 orbit-bridge 会用新密钥自动重启，手机要重新扫码。' }
  }
  exit $code
}

if ($InstallAutostart) {
  $src = Join-Path $ScriptDir 'scripts\orbit-watch.ps1'
  if (-not (Test-Path $src)) { Die "找不到 $src，请把整个文件夹一起下载。" }
  [void](Stop-Watcher)
  if ($rotate) {
    Set-Location $BridgeDir
    & node $bridgeJs --config-dir $ConfDir --rotate-key --print-pair --no-qr *> $null
  }

  $watchNames = if ($WatchProcess) { @($WatchProcess | ForEach-Object { if ($_ -match '\.exe$') { $_ } else { "$_.exe" } }) } else { @('Antigravity.exe', 'agy.exe') }
  $envMap = [ordered]@{
    ORBIT_AGENT_CMD  = $AgentCmd
    ORBIT_CONFIG_DIR = $ConfDir
    ORBIT_WORKSPACES = ($ws -join ';')
  }
  if ($advArgs) { $envMap['ORBIT_ADVERTISE_HOST'] = $advArgs[1] }
  $grace = 15
  if ($env:ORBIT_WATCH_GRACE) { $grace = [int]$env:ORBIT_WATCH_GRACE }
  $conf = [ordered]@{
    node         = (Get-Command node).Source
    bridgeDir    = $BridgeDir
    bridgeJs     = $bridgeJs
    args         = @($passArgs) + @('--no-qr')
    env          = $envMap
    mode         = $(if ($Always) { 'always' } else { 'follow' })
    watch        = $watchNames
    graceSeconds = $grace
  }
  $conf | ConvertTo-Json -Depth 5 | Set-Content -Path $AutoJson -Encoding UTF8
  Copy-Item -Force $src $WatchScript

  $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $cmdLine = "`"$psExe`" -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$WatchScript`""
  $vbs = "Set sh = CreateObject(`"WScript.Shell`")`r`nsh.Run `"" + ($cmdLine -replace '"', '""') + "`", 0, False`r`n"
  Set-Content -Path $WatchVbs -Value $vbs -Encoding Unicode

  $kind = $null
  try {
    $user = if ($env:USERDOMAIN) { "$env:USERDOMAIN\$env:USERNAME" } else { $env:USERNAME }
    $action    = New-ScheduledTaskAction -Execute 'wscript.exe' -Argument "`"$WatchVbs`""
    $trigger   = New-ScheduledTaskTrigger -AtLogOn -User $user
    $settings  = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Settings $settings -Principal $principal `
      -Description 'Orbit：登录后在后台看着 Antigravity，开着时运行 orbit-bridge' -Force -ErrorAction Stop | Out-Null
    Remove-Item -Force $StartupVbs -ErrorAction SilentlyContinue
    $kind = '计划任务'
  } catch {
    Copy-Item -Force $WatchVbs $StartupVbs
    $kind = '启动文件夹'
  }
  Ok "已设置开机自启（$kind）"

  if (-not (Start-Watcher)) { Die '看守程序没能启动，运行 start-bridge.ps1 -Status 看看记录。' }
  if ($Always) {
    Ok '常驻模式：登录后 orbit-bridge 一直在后台运行。'
  } else {
    Ok "跟随模式：$($watchNames -join ' / ') 开着时 orbit-bridge 才运行，全部关掉 $grace 秒后自动停。"
  }
  Write-Host ''
  Write-Host '手机还没配对的话，用 Orbit App 扫下面的二维码：'
  Set-Location $BridgeDir
  & node $bridgeJs --agent-cmd $AgentCmd --config-dir $ConfDir @advArgs @wsArgs @passArgs --print-pair
  Write-Host ''
  Write-Host '之后常用的命令：'
  Write-Host '  start-bridge.ps1 -Status               看后台状态和最近记录'
  Write-Host '  start-bridge.ps1 -Pair                 再显示一次配对二维码'
  Write-Host '  start-bridge.ps1 -Stop                 停掉后台（下次登录还会自动启动）'
  Write-Host '  start-bridge.ps1 -UninstallAutostart   取消开机自启'
  Write-Host '  更新并重启：再运行一次 irm https://raw.githubusercontent.com/949852071/orbit-ios/main/install.ps1 | iex'
  exit 0
}

Write-Host ''
Write-Host '正在启动 orbit-bridge，用 Orbit App 扫下面的二维码配对。按 Ctrl+C 停止。'
Write-Host '第一次运行时 Windows 防火墙可能会弹窗，允许“专用网络”即可让手机连进来。'
Write-Host '想让它跟着 Antigravity 自动启动：start-bridge.ps1 -InstallAutostart'
Set-Location $BridgeDir
$allArgs = @($bridgeJs, '--agent-cmd', $AgentCmd, '--config-dir', $ConfDir) + $advArgs + $wsArgs
if ($Rest) { $allArgs += $Rest }
& node @allArgs
exit $LASTEXITCODE
