# Orbit one-line install / update for Windows. Run in PowerShell:
#
#   irm https://raw.githubusercontent.com/949852071/orbit-ios/main/install.ps1 | iex
#
# First run: downloads Orbit to %USERPROFILE%\orbit-ios, installs Node.js and the bridge's
# dependencies, checks the Antigravity CLI and sign-in, asks which project folders the phone
# may open, sets the bridge to start with Antigravity, then shows the pairing QR code.
# Run it again: updates to the latest version and restarts the background bridge.
#
# Optional environment variables (set them before the command):
#   $env:ORBIT_DIR  = 'D:\orbit-ios'   where to install
#   $env:ORBIT_MODE = 'always'         follow (default) / always / run / check
# This file is ASCII only on purpose (Chinese text is written as \u escapes), so that both
# "irm | iex" and Windows PowerShell 5.1 read it the same way.
& {
  $ErrorActionPreference = 'Stop'
  [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
  $ProgressPreference = 'SilentlyContinue'
  function T([string]$s) { [regex]::Unescape($s) }
  function Ok($m)   { Write-Host "  [OK] $m" -ForegroundColor Green }
  function Info($m) { Write-Host "  ...  $m" -ForegroundColor Cyan }
  function Fail($m) { Write-Host "  [X]  $m" -ForegroundColor Red; throw $m }

  $repoUrl = if ($env:ORBIT_REPO_URL) { $env:ORBIT_REPO_URL } else { 'https://github.com/949852071/orbit-ios.git' }
  $branch  = if ($env:ORBIT_BRANCH) { $env:ORBIT_BRANCH } else { 'main' }
  $zipUrl  = if ($env:ORBIT_ZIP_URL) { $env:ORBIT_ZIP_URL } else { "https://codeload.github.com/949852071/orbit-ios/zip/refs/heads/$branch" }
  $dir     = if ($env:ORBIT_DIR) { $env:ORBIT_DIR } else { Join-Path $HOME 'orbit-ios' }
  $mode    = if ($env:ORBIT_MODE) { $env:ORBIT_MODE.ToLower() } else { 'follow' }

  Write-Host ''
  Write-Host (T 'Orbit \u4e00\u884c\u5b89\u88c5 / \u66f4\u65b0\uff08Windows\uff09')
  Write-Host '----------------------------------'

  $git = Get-Command git -ErrorAction SilentlyContinue
  if ($git -and (Test-Path (Join-Path $dir '.git'))) {
    Info ((T '\u66f4\u65b0 ') + $dir)
    & git -C $dir pull --ff-only -q origin $branch
    if ($LASTEXITCODE -ne 0) { Fail ((T '\u66f4\u65b0\u5931\u8d25\u3002\u5982\u679c\u6539\u8fc7 {0} \u91cc\u7684\u6587\u4ef6\uff0c\u5148\u5904\u7406\u6389\u518d\u8fd0\u884c\u3002') -f $dir) }
  } elseif ((Test-Path $dir) -and -not (Test-Path (Join-Path $dir 'start-bridge.ps1')) -and (Get-ChildItem -Force $dir | Select-Object -First 1)) {
    Fail ((T '{0} \u5df2\u7ecf\u5b58\u5728\uff0c\u4f46\u4e0d\u662f Orbit\u3002\u5148\u8bbe\u7f6e $env:ORBIT_DIR \u6362\u4e2a\u4f4d\u7f6e\u518d\u8fd0\u884c\u3002') -f $dir)
  } elseif ($git -and -not (Test-Path $dir)) {
    Info ((T '\u4e0b\u8f7d Orbit \u5230 {0}') -f $dir)
    & git clone -q --branch $branch $repoUrl $dir
    if ($LASTEXITCODE -ne 0) { Fail (T '\u4e0b\u8f7d\u5931\u8d25\uff0c\u68c0\u67e5\u4e00\u4e0b\u7f51\u7edc\u3002') }
  } else {
    Info ((T '\u4e0b\u8f7d Orbit \u5230 {0}\uff08\u6ca1\u6709 git\uff0c\u7528\u538b\u7f29\u5305\uff09') -f $dir)
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('orbit-src-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
      $zip = Join-Path $tmp 'src.zip'
      Invoke-WebRequest -UseBasicParsing $zipUrl -OutFile $zip
      Expand-Archive -Path $zip -DestinationPath $tmp -Force
      $inner = Get-ChildItem -Directory $tmp | Select-Object -First 1
      New-Item -ItemType Directory -Force -Path $dir | Out-Null
      Copy-Item -Recurse -Force (Join-Path $inner.FullName '*') $dir
    } finally {
      Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
    }
  }
  Ok ((T '\u4ee3\u7801\u5df2\u662f\u6700\u65b0\uff1a{0}') -f $dir)

  $ps = (Get-Process -Id $PID).Path
  $script = Join-Path $dir 'start-bridge.ps1'
  $a = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script)
  switch ($mode) {
    'follow' { $a += '-InstallAutostart' }
    'always' { $a += @('-InstallAutostart', '-Always') }
    'run'    { }
    'check'  { $a += '-Check' }
    default  { Fail (T 'ORBIT_MODE \u53ea\u80fd\u662f follow\u3001always\u3001run \u6216 check\u3002') }
  }
  & $ps @a
  if ($LASTEXITCODE -ne 0) { Fail ((T '\u4e00\u952e\u811a\u672c\u6ca1\u6709\u5b8c\u6210\uff08\u9000\u51fa\u7801 {0}\uff09\uff0c\u770b\u4e0a\u9762\u7684\u63d0\u793a\u3002') -f $LASTEXITCODE) }
}
