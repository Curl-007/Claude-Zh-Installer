# Claude Desktop 中文界面安装器 · 回滚脚本
# 用法：powershell -ExecutionPolicy Bypass -File rollback.ps1 -BackupDir "C:\ProgramData\ClaudeZhInstaller\backup-xxxx"
param([Parameter(Mandatory = $true)][string]$BackupDir)

$ErrorActionPreference = 'Stop'
$ScriptDir = Split-Path -Parent $PSCommandPath
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
  Start-Process powershell -Verb RunAs -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", '-BackupDir', "`"$BackupDir`"")
  exit 0
}
function Step($m) { Write-Host "`n[Claude 中文·回滚] $m" -ForegroundColor Cyan }
function Ok($m) { Write-Host "  [OK] $m" -ForegroundColor Green }
function Fail($m) { Write-Host "  [X] $m" -ForegroundColor Red }

Step '定位 Claude 包...'
$pkg = $null
try {
  $appx = Get-AppxPackage -Name Claude -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($appx -and $appx.InstallLocation) { $pkg = $appx.InstallLocation }
} catch {}
if (-not $pkg) {
  $cand = Get-ChildItem 'C:\Program Files\WindowsApps' -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
  if ($cand) { $pkg = $cand.FullName }
}
if (-not $pkg) { Fail '未找到 Claude 包'; exit 10 }
Ok $pkg

if (-not (Test-Path -LiteralPath $BackupDir)) { Fail "备份目录不存在: $BackupDir"; exit 11 }

Step '以 SYSTEM 身份恢复原始文件...'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$task = "ClaudeZhR_$stamp"
$log = Join-Path $env:ProgramData "ClaudeZhInstaller\restore-$stamp.log"
# 用 ScheduledTasks 模块建任务：schtasks /TR 有 261 字符上限，长路径拼接后必然超限
$restoreArgs = "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $ScriptDir 'system-restore.ps1')`" -Pkg `"$pkg`" -BackupDir `"$BackupDir`" -LogPath `"$log`""
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument $restoreArgs
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskName $task -Action $action -Principal $principal -Force | Out-Null
Start-ScheduledTask -TaskName $task
$done = $false
for ($i = 0; $i -lt 120; $i++) {
  if (Test-Path -LiteralPath $log) {
    $c = Get-Content -LiteralPath $log -Raw -ErrorAction SilentlyContinue
    if ($c -match 'system restore done') { $done = $true; break }
  }
  Start-Sleep -Seconds 1
}
Unregister-ScheduledTask -TaskName $task -Confirm:$false | Out-Null
if (Test-Path -LiteralPath $log) { Write-Host (Get-Content -LiteralPath $log -Raw) }
if (-not $done -or (Get-Content -LiteralPath $log -Raw) -match 'FAILED') { Fail '恢复失败'; exit 50 }
Ok '原文件已恢复'

Step '清除快捷方式启动参数...'
$ws = New-Object -ComObject WScript.Shell
foreach ($lp in @(
  (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Claude.lnk'),
  (Join-Path $env:USERPROFILE 'Desktop\Claude.lnk'),
  (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Claude (中文).lnk')
)) {
  if (Test-Path -LiteralPath $lp) {
    $lnk = $ws.CreateShortcut($lp)
    if ($lnk.Arguments -match '--lang=') { $lnk.Arguments = ''; $lnk.Save(); Ok "已清除: $lp" }
  }
}

Step '启动 Claude...'
$exe = Join-Path $pkg 'app\claude.exe'
Get-Process -Name claude -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2
Start-Process -FilePath $exe
Ok '已启动（英文原版）'
Write-Host "`n回滚完成。" -ForegroundColor Green
exit 0