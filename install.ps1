# Claude Desktop 中文界面安装器（MSIX v19 体系，现场适配）
# 用法：
#   双击运行（自动请求管理员权限）
#   powershell -ExecutionPolicy Bypass -File install.ps1 -DryRun     # 只检测预览
#   powershell -ExecutionPolicy Bypass -File install.ps1 -NoLaunch   # 安装后不启动
param(
  [switch]$DryRun,
  [switch]$NoLaunch,
  [string]$Lang = 'zh-CN'
)

$ErrorActionPreference = 'Stop'
$ScriptDir = Split-Path -Parent $PSCommandPath
$Root = Join-Path $env:ProgramData 'ClaudeZhInstaller'
$Stamp = Get-Date -Format 'yyyyMMdd-HHmmss'

function Step($m) { Write-Host "`n[Claude 中文] $m" -ForegroundColor Cyan }
function Ok($m) { Write-Host "  [OK] $m" -ForegroundColor Green }
function Warn($m) { Write-Host "  [!] $m" -ForegroundColor Yellow }
function Fail($m) { Write-Host "  [X] $m" -ForegroundColor Red }

# ---------- 0) 自动提权（DryRun 只读，不需要管理员）----------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $DryRun) {
  Step '需要管理员权限，正在请求提权...'
  $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
  if ($DryRun) { $argList += '-DryRun' }
  if ($NoLaunch) { $argList += '-NoLaunch' }
  Start-Process powershell -Verb RunAs -ArgumentList $argList
  exit 0
}

Step 'Claude Desktop 中文界面安装器（MSIX v19 体系）'
if (-not $DryRun) {
  New-Item -ItemType Directory -Path $Root -Force | Out-Null
  Start-Transcript -Path (Join-Path $Root "install-$Stamp.log") -Force | Out-Null
}

# ---------- 1) 定位 Claude 包 ----------
Step '定位 Claude Desktop...'
$pkg = $null
try {
  $appx = Get-AppxPackage -Name Claude -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($appx -and $appx.InstallLocation -and (Test-Path -LiteralPath $appx.InstallLocation)) { $pkg = $appx.InstallLocation }
} catch {}
if (-not $pkg) {
  $cand = Get-ChildItem 'C:\Program Files\WindowsApps' -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue |
    Sort-Object Name -Descending | Select-Object -First 1
  if ($cand) { $pkg = $cand.FullName }
}
if (-not $pkg) { Fail '未找到 MSIX 版 Claude Desktop（WindowsApps\Claude_*）。若你装的是传统安装版，请使用 claude-cowork-cn 原版 install.py。'; exit 10 }
$asar = Join-Path $pkg 'app\resources\ion-dist.asar'
$appAsar = Join-Path $pkg 'app\resources\app.asar'
$exe = Join-Path $pkg 'app\claude.exe'
$version = (Split-Path $pkg -Leaf) -replace '^Claude_([0-9.]+)_x64__.*$', '$1'
if (-not (Test-Path -LiteralPath $asar)) { Fail "未找到 ion-dist.asar：$asar"; exit 11 }
if (-not (Test-Path -LiteralPath $appAsar)) { Fail "未找到 app.asar（主进程语言目录所在）：$appAsar"; exit 13 }
if (-not (Test-Path -LiteralPath $exe)) { Fail "未找到 claude.exe：$exe"; exit 12 }
Ok "Claude 版本: $version"
Ok "安装路径: $pkg"

# ---------- 2) 检查 Node ----------
Step '检查 Node.js（需要 >= 22.7）...'
$node = $null
$nodeVer = $null
foreach ($p in @((Get-Command node -ErrorAction SilentlyContinue).Source, 'C:\Program Files\nodejs\node.exe', "$env:LOCALAPPDATA\Programs\nodejs\node.exe")) {
  if ($p -and (Test-Path -LiteralPath $p)) {
    try { $v = & $p --version 2>$null; if ($v -match '^v(\d+)\.(\d+)\.(\d+)') { $node = $p; $nodeVer = [int]$matches[1] * 10000 + [int]$matches[2] * 100 + [int]$matches[3]; break } } catch {}
  }
}
if (-not $node) { Fail '未找到 Node.js。请先安装 Node.js 22.7 及以上版本（https://nodejs.org），然后重新运行。'; exit 20 }
if ($nodeVer -lt 220700) { Fail "Node.js 版本过低（$(& $node --version)），需要 >= 22.7。"; exit 21 }
$tsFlag = @()
if ($nodeVer -lt 230600) { $tsFlag = @('--experimental-strip-types') }  # Node 23.6 起默认支持
Ok "Node.js: $(& $node --version) ($node)"

# ---------- 3) 备份 ----------
$backupDir = Join-Path $Root "backup-$Stamp"
$workDir = Join-Path $Root "work-$Stamp"
$logPath = Join-Path $Root "system-writer-$Stamp.log"
$needMB = 650
Step "备份原文件（约 570 MB）到 $backupDir ..."
$driveLetter = (Split-Path -Qualifier $Root).TrimEnd(':')
$free = (Get-PSDrive $driveLetter).Free / 1MB
if ($free -lt $needMB) { Fail "磁盘空间不足（剩余 $([math]::Round($free)) MB，需要约 $needMB MB）"; exit 30 }

if ($DryRun) {
  Step '[预演] 将执行：'
  Write-Host "  1. 备份 $asar、$appAsar 和 $exe -> $backupDir"
  Write-Host "  2. 生成中文 asar -> $workDir（ion-dist-zh-CN.asar + app-zh-CN.asar）"
  Write-Host "  3. 以 SYSTEM 身份替换包内两个 asar 并更新 exe 哈希（不改 ACL）"
  Write-Host "  4. 开始菜单快捷方式追加 --lang=zh-CN"
  Write-Host "  5. 启动 Claude"
  Ok '预演结束，未做任何修改。'
  exit 0
}

New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
Copy-Item -LiteralPath $asar -Destination (Join-Path $backupDir 'ion-dist-orig.asar') -Force
Copy-Item -LiteralPath $appAsar -Destination (Join-Path $backupDir 'app-orig.asar') -Force
Copy-Item -LiteralPath $exe -Destination (Join-Path $backupDir 'claude-orig.exe') -Force
Ok '备份完成'

# ---------- 4) 现场生成中文 asar ----------
Step '生成中文 asar（检测版本结构 + 注入词典与语言白名单）...'
New-Item -ItemType Directory -Path $workDir -Force | Out-Null
$newAsar = Join-Path $workDir 'ion-dist-zh-CN.asar'
# 注意：PowerShell 5.1 下 EAP=Stop 时，原生命令 stderr 重定向会抛 NativeCommandError
# （node 的 MODULE_TYPELESS_PACKAGE_JSON 等警告即触发），此处临时放宽
$ErrorActionPreference = 'Continue'
$adapterOut = & $node @($tsFlag + @((Join-Path $ScriptDir 'adapter.ts'), '--asar', $asar, '--out', $newAsar, '--dict', (Join-Path $ScriptDir 'dict'))) 2>&1
$adapterExit = $LASTEXITCODE
$ErrorActionPreference = 'Stop'
$adapterOut | Set-Content -LiteralPath (Join-Path $workDir 'adapter.log') -Encoding utf8
Write-Host ($adapterOut | Out-String)
if ($adapterExit -ne 0) { Fail "生成失败（退出码 $adapterExit）。见上方错误信息，未修改系统文件。"; exit 40 }
if (-not (Test-Path -LiteralPath $newAsar)) { Fail '生成的中文 asar 不存在'; exit 41 }
Ok "中文 asar 已生成: $([math]::Round((Get-Item $newAsar).Length / 1MB)) MB"

Step '生成主进程中文语言目录（app.asar）...'
$newAppAsar = Join-Path $workDir 'app-zh-CN.asar'
$ErrorActionPreference = 'Continue'
$appOut = & $node @($tsFlag + @((Join-Path $ScriptDir 'adapter.ts'), '--app-asar', $appAsar, '--app-out', $newAppAsar, '--dict', (Join-Path $ScriptDir 'dict'))) 2>&1
$appExit = $LASTEXITCODE
$ErrorActionPreference = 'Stop'
$appOut | Set-Content -LiteralPath (Join-Path $workDir 'adapter-app.log') -Encoding utf8
Write-Host ($appOut | Out-String)
if ($appExit -ne 0) { Fail "主进程语言目录生成失败（退出码 $appExit）。见上方错误信息，未修改系统文件。"; exit 42 }
if (-not (Test-Path -LiteralPath $newAppAsar)) { Fail '生成的主进程 app.asar 不存在'; exit 43 }
Ok "主进程 app.asar 已生成: $([math]::Round((Get-Item $newAppAsar).Length / 1MB)) MB"

# ---------- 5) SYSTEM 计划任务写入 ----------
Step '以 SYSTEM 身份写入包内文件（关键步骤，不改文件 ACL）...'
$taskName = "ClaudeZhW_$Stamp"
# 用 ScheduledTasks 模块建任务：schtasks /TR 有 261 字符上限，长路径拼接后必然超限
$writerArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $ScriptDir 'system-writer.ps1')`" -Pkg `"$pkg`" -NewAsar `"$newAsar`" -NewAppAsar `"$newAppAsar`" -Node `"$node`" -ScriptDir `"$ScriptDir`" -LogPath `"$logPath`""
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $writerArgs
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskName $taskName -Action $action -Principal $principal -Force | Out-Null
Start-ScheduledTask -TaskName $taskName
$done = $false
for ($i = 0; $i -lt 120; $i++) {
  if (Test-Path -LiteralPath $logPath) {
    $c = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
    if ($c -match 'system writer done') { $done = $true; break }
  }
  Start-Sleep -Seconds 1
}
Unregister-ScheduledTask -TaskName $taskName -Confirm:$false | Out-Null
if (Test-Path -LiteralPath $logPath) { Write-Host (Get-Content -LiteralPath $logPath -Raw) }
if (-not $done) { Fail 'SYSTEM 写入超时或失败。原文件备份在: ' + $backupDir; exit 50 }
if ((Get-Content -LiteralPath $logPath -Raw) -match 'done FAILED') { Fail 'SYSTEM 写入失败。可用 rollback.ps1 恢复。备份: ' + $backupDir; exit 51 }
Ok '包内文件已替换，exe 哈希已更新并验证一致'

# ---------- 6) 快捷方式注入启动参数 ----------
Step '设置启动参数 --lang=zh-CN（快捷方式）...'
$lnkPaths = @(
  (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Claude.lnk'),
  (Join-Path $env:USERPROFILE 'Desktop\Claude.lnk')
)
$ws = New-Object -ComObject WScript.Shell
$lnkDone = $false
foreach ($lp in $lnkPaths) {
  if (Test-Path -LiteralPath $lp) {
    $lnk = $ws.CreateShortcut($lp)
    if ($lnk.TargetPath -match 'Claude\\app\\claude\.exe') {
      $lnk.Arguments = "--lang=$Lang"
      $lnk.Save()
      Ok "已设置: $lp"
      $lnkDone = $true
    }
  }
}
if (-not $lnkDone) {
  $deskLnk = Join-Path ([Environment]::GetFolderPath('Desktop')) 'Claude (中文).lnk'
  $lnk = $ws.CreateShortcut($deskLnk)
  $lnk.TargetPath = $exe
  $lnk.Arguments = "--lang=$Lang"
  $lnk.WorkingDirectory = Split-Path $exe -Parent
  $lnk.Save()
  Warn "未找到可修改的官方快捷方式，已创建桌面快捷方式: $deskLnk"
}

# ---------- 7) 启动 ----------
if (-not $NoLaunch) {
  Step '启动 Claude...'
  Get-Process -Name claude -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 2
  Start-Process -FilePath $exe -ArgumentList "--lang=$Lang"
  Ok '已启动'
}

Write-Host "`n安装完成！若界面仍为英文，请完全退出 Claude 后从开始菜单重新打开。" -ForegroundColor Green
Write-Host "备份位置: $backupDir" -ForegroundColor DarkGray
Write-Host "回滚命令: powershell -File `"$(Join-Path $ScriptDir 'rollback.ps1')`" -BackupDir `"$backupDir`"" -ForegroundColor DarkGray
exit 0