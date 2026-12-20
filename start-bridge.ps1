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
    - Antigravity CLI：没装时用官方安装命令 irm https://antigravity.google/cli/install.ps1 | iex
               （装到 %LOCALAPPDATA%\agy\bin\agy.exe）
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
$AgyInstall = 'irm https://antigravity.google/cli/install.ps1 | iex'
$InvokedFrom = (Get-Location).Path

function Ok($m)   { Write-Host "  [OK] $m" -ForegroundColor Green }
function Info($m) { Write-Host "  ...  $m" -ForegroundColor Cyan }
function Warn($m) { Write-Host "  [!]  $m" -ForegroundColor Yellow }
function Die($m)  { Write-Host "  [X]  $m" -ForegroundColor Red; exit 1 }
function Interactive { return [Environment]::UserInteractive -and -not [Console]::IsInputRedirected }

# Windows PowerShell 5.1 在 $ErrorActionPreference = 'Stop' 时，原生程序往被重定向的 stderr 写任何东西
# （比如 agy acp --help 的用法说明、taskkill 找不到进程）都会变成终止错误，脚本直接退出。
# 调用原生程序都走这里：局部改成 Continue，只看 $LASTEXITCODE。-Capture 时返回 stdout。
function Invoke-Native {
  param([Parameter(Mandatory = $true)][string]$Exe, [string[]]$ArgList = @(), [switch]$Capture)
  $old = $ErrorActionPreference
  $ErrorActionPreference = 'Continue'
  $global:LASTEXITCODE = 0
  try {
    if ($Capture) { return @(& $Exe @ArgList 2>$null) }
    & $Exe @ArgList *> $null
  } catch {
    $global:LASTEXITCODE = 1
    if ($Capture) { return @() }
  } finally {
    $ErrorActionPreference = $old
  }
}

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
    if ($b) { Invoke-Native taskkill.exe @('/PID', $b.Id, '/T', '/F') }
    return $false
  }
  Set-Content -Path $StopFlag -Value 'stop' -Encoding ASCII
  for ($i = 0; $i -lt 30 -and -not $w.HasExited; $i++) { Start-Sleep -Milliseconds 500; $w.Refresh() }
  if (-not $w.HasExited) {
    $b = Get-BgBridge
    if ($b) { Invoke-Native taskkill.exe @('/PID', $b.Id, '/T', '/F') }
    Invoke-Native taskkill.exe @('/PID', $w.Id, '/T', '/F')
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
function Find-Agy {
  $c = Get-Command agy -ErrorAction SilentlyContinue
  if ($c) { return $c.Source }
  # 官方安装脚本装到 %LOCALAPPDATA%\agy\bin；后面几个是旧版本或手动安装的位置
  foreach ($p in @("$env:LOCALAPPDATA\agy\bin\agy.exe", "$env:LOCALAPPDATA\Programs\agy\agy.exe",
                   "$HOME\.local\bin\agy.exe", "$HOME\.local\bin\agy.cmd")) {
    if (Test-Path $p) { return $p }
  }
  return $null
}
$AgentCmd = $env:ORBIT_AGENT_CMD
$AgyPath = $null
if ($AgentCmd) {
  Ok "代理命令：$AgentCmd（来自 ORBIT_AGENT_CMD）"
} else {
  $AgyPath = Find-Agy
  if (-not $AgyPath) {
    Info "没找到 Antigravity CLI（agy），用官方命令安装：$AgyInstall"
    $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    try { & $psExe -NoProfile -ExecutionPolicy Bypass -Command $AgyInstall } catch { Warn $_.Exception.Message }
    finally { $ErrorActionPreference = $old }
    # 刚装完 PATH 还没刷新，Find-Agy 会去官方安装位置找
    $AgyPath = Find-Agy
  }
  if (-not $AgyPath) {
    Warn '没找到 Antigravity CLI（agy），自动安装也没成功。'
    Write-Host '     请在 PowerShell 里运行官方安装命令，装好后再运行这个脚本：'
    Write-Host "       $AgyInstall"
    Write-Host "     说明见官方文档：$AgyDocs"
    Write-Host '     装在别的位置的话，可以这样指定：$env:ORBIT_AGENT_CMD = ''"C:\完整路径\agy.exe" acp'''
    exit 1
  }
  Invoke-Native $AgyPath @('acp', '--help')
  if ($LASTEXITCODE -ne 0) { Die '这个版本的 agy 不支持 acp，请按官方文档升级 Antigravity CLI。' }
  $ver = (Invoke-Native $AgyPath @('--version') -Capture | Select-Object -First 1)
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
  Invoke-Native $AgyPath @('login', '--status')
  if ($LASTEXITCODE -eq 0) {
    Ok 'Antigravity 已登录'
  } elseif (Interactive) {
    Write-Host ''
    Write-Host '  还没登录 Antigravity。浏览器会打开登录页，用你的 Google 账号登录后回到这里。'
    & $AgyPath login
    Invoke-Native $AgyPath @('login', '--status')
    if ($LASTEXITCODE -eq 0) { Ok '登录成功' } else { Warn '还没登录成功，之后也可以在手机 App 里点「登录」，或者运行 agy login' }
  } else {
    Warn 'Antigravity 还没登录。请运行 agy login'
  }
}

# ------------------------------------------------------------ 防火墙
# 以前在防火墙弹窗里点过「取消」，就会留下拦截 node.exe 入站连接的规则；Block 优先于 Allow，
# 手机怎么都连不进来。网络被标成「公用」时，弹窗默认也不放行。这里只检查和提示，不改设置。
$Port = 8765
if ($env:ORBIT_PORT) { $Port = [int]$env:ORBIT_PORT }
for ($i = 0; $i -lt $Rest.Count - 1; $i++) { if ($Rest[$i] -eq '--port' -or $Rest[$i] -eq '-p') { $Port = [int]$Rest[$i + 1] } }

function Test-Firewall {
  try {
    $targets = @((Get-Command node).Source)
    $real = Invoke-Native node @('-p', "require('fs').realpathSync(process.execPath)") -Capture | Select-Object -First 1
    if ($real) { $targets += ([string]$real).Trim() }
    $blocks = @(Get-NetFirewallRule -Direction Inbound -Action Block -Enabled True -ErrorAction Stop | Where-Object {
      $f = $_ | Get-NetFirewallApplicationFilter -ErrorAction SilentlyContinue
      $prog = [Environment]::ExpandEnvironmentVariables([string]$f.Program)
      [bool]($targets | Where-Object { $_ -ieq $prog })
    })
    $public = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { [string]$_.NetworkCategory -eq 'Public' })
  } catch { return }   # 没权限读防火墙规则之类，就不提示了
  if (-not $blocks -and -not $public) { return }
  Write-Host ''
  if ($blocks) {
    Warn "Windows 防火墙里有 $($blocks.Count) 条规则在拦截 $($targets[-1]) 的入站连接，手机会连不上。"
    Write-Host '     （以前在防火墙弹窗里点过「取消」就会留下这种规则，而且它比放行规则优先。）'
  }
  foreach ($p in $public) {
    Warn "网络「$($p.InterfaceAlias)」被标成了「公用网络」，Windows 默认不让别的设备连进来。"
  }
  Write-Host '     修复方法：用「以管理员身份运行」打开 PowerShell，执行下面的命令：'
  if ($blocks) {
    $names = ($blocks | ForEach-Object { "'" + $_.Name + "'" }) -join ','
    Write-Host "       Get-NetFirewallRule -Name $names | Disable-NetFirewallRule"
  }
  Write-Host "       New-NetFirewallRule -DisplayName 'Orbit Bridge' -Direction Inbound -Action Allow -Protocol TCP -LocalPort $Port -RemoteAddress LocalSubnet -Profile Any"
  Write-Host '     最后一条只放行同一局域网的设备连这个端口。'
  if ($public) {
    Write-Host '     如果这是你家里或公司的网络，也可以把它改成专用网络：'
    Write-Host "       Set-NetConnectionProfile -InterfaceAlias '$($public[0].InterfaceAlias)' -NetworkCategory Private"
  }
  Write-Host ''
}
Test-Firewall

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
  $tsIp = (Invoke-Native tailscale @('ip', '-4') -Capture | Select-Object -First 1)
  if ($tsIp) {
    $advArgs = @('--advertise', $tsIp.Trim())
    Ok "检测到 Tailscale，二维码里用 $($tsIp.Trim())，出门在外也能连"
  }
}

# 局域网地址：选有默认网关的物理网卡，跳过 VPN / 代理的 tun 网卡、WSL、Hyper-V、Docker 等虚拟网卡。
# 只用来显示配对二维码，不写进开机自启的配置（DHCP 换了地址，桥接自己会重新猜）。
function Get-LanAddress {
  $virt = 'tun|tap|vEthernet|WSL|Docker|VMware|VirtualBox|Hyper-V|Loopback|xray|clash|sing-?box|v2ray|Wintun|Tailscale|ZeroTier|OpenVPN|WireGuard|TAP-|Npcap'
  try {
    $cfgs = @(Get-NetIPConfiguration -ErrorAction Stop | Where-Object {
      $_.IPv4DefaultGateway -and $_.NetAdapter -and [string]$_.NetAdapter.Status -eq 'Up' -and
      $_.InterfaceAlias -notmatch $virt -and [string]$_.NetAdapter.InterfaceDescription -notmatch $virt
    })
    foreach ($c in $cfgs) {
      foreach ($a in @($c.IPv4Address)) {
        if ($a.IPAddress -and $a.IPAddress -notmatch '^169\.254\.') { return $a.IPAddress }
      }
    }
  } catch {}
  return $null
}
$pairAdv = $advArgs
if (-not $pairAdv -and -not ($Rest -contains '--advertise')) {
  $lanIp = Get-LanAddress
  if ($lanIp) { $pairAdv = @('--advertise', $lanIp); Ok "局域网地址：$lanIp（手机要连同一个 Wi-Fi）" }
}

# ------------------------------------------------------------ 启动
$bridgeJs = Join-Path $BridgeDir 'src\bridge.js'
$passArgs = @($Rest | Where-Object { $_ -ne '--rotate-key' })
$rotate = $Rest -contains '--rotate-key'

if ($Pair) {
  Set-Location $BridgeDir
  $pairArgs = @($bridgeJs, '--agent-cmd', $AgentCmd, '--config-dir', $ConfDir) + $pairAdv + $wsArgs + $passArgs + @('--print-pair')
  if ($rotate) { $pairArgs += '--rotate-key' }
  & node @pairArgs
  $code = $LASTEXITCODE
  if ($rotate) {
    $b = Get-BgBridge
    if ($b) { Invoke-Native taskkill.exe @('/PID', $b.Id, '/T', '/F'); Info '后台的 orbit-bridge 会用新密钥自动重启，手机要重新扫码。' }
  }
  exit $code
}

if ($InstallAutostart) {
  $src = Join-Path $ScriptDir 'scripts\orbit-watch.ps1'
  if (-not (Test-Path $src)) { Die "找不到 $src，请把整个文件夹一起下载。" }
  [void](Stop-Watcher)
  if ($rotate) {
    Set-Location $BridgeDir
    Invoke-Native node @($bridgeJs, '--config-dir', $ConfDir, '--rotate-key', '--print-pair', '--no-qr')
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
    Warn "注册计划任务没成功（$($_.Exception.Message.Trim())），改用「启动」文件夹。"
    Copy-Item -Force $WatchVbs $StartupVbs
    $kind = '启动文件夹'
  }
  Ok "已设置开机自启（$kind）"

  if (-not (Start-Watcher)) { Die '看守程序没能启动，运行 start-bridge.ps1 -Status 看看记录。' }
  if ($Always) {
    Ok '常驻模式：登录后 orbit-bridge 一直在后台运行。'
  } else {
    Ok "跟随模式：$($watchNames -join ' / ') 开着时 orbit-bridge 才运行，完全退出 $grace 秒后自动停。"
    Info '只关掉 Antigravity 的窗口不算退出，它还在后台运行；要在任务栏右下角的托盘图标里选「退出」。'
  }
  Write-Host ''
  Write-Host '手机还没配对的话，用 Orbit App 扫下面的二维码：'
  Set-Location $BridgeDir
  & node $bridgeJs --agent-cmd $AgentCmd --config-dir $ConfDir @pairAdv @wsArgs @passArgs --print-pair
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
Write-Host '第一次运行时 Windows 防火墙可能会弹窗，允许“专用网络”即可让手机连进来。手机连不上的话看上面有没有防火墙提示。'
Write-Host '想让它跟着 Antigravity 自动启动：start-bridge.ps1 -InstallAutostart'
Set-Location $BridgeDir
$allArgs = @($bridgeJs, '--agent-cmd', $AgentCmd, '--config-dir', $ConfDir) + $pairAdv + $wsArgs
if ($Rest) { $allArgs += $Rest }
& node @allArgs
exit $LASTEXITCODE
