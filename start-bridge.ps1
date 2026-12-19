<#
  Orbit 电脑端一键安装 + 启动（Windows）

    powershell -ExecutionPolicy Bypass -File start-bridge.ps1
    powershell -ExecutionPolicy Bypass -File start-bridge.ps1 -Workspace D:\code\a,D:\code\b
    powershell -ExecutionPolicy Bypass -File start-bridge.ps1 -Reset      # 重新选项目目录
    powershell -ExecutionPolicy Bypass -File start-bridge.ps1 -Check      # 只安装和检查，不启动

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
  [string[]]$Workspace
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
Write-Host ''
Write-Host '正在启动 orbit-bridge，用 Orbit App 扫下面的二维码配对。按 Ctrl+C 停止。'
Write-Host '第一次运行时 Windows 防火墙可能会弹窗，允许“专用网络”即可让手机连进来。'
Set-Location $BridgeDir
$allArgs = @('src\bridge.js', '--agent-cmd', $AgentCmd) + $advArgs + $wsArgs
if ($Rest) { $allArgs += $Rest }
& node @allArgs
exit $LASTEXITCODE
