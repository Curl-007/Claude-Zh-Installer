# Claude Desktop 中文界面安装器 · 回滚脚本（MSIX v20 体系）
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
$pfpn = $null
try {
  $appx = Get-AppxPackage -Name Claude -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($appx -and $appx.InstallLocation) { $pkg = $appx.InstallLocation; $pfpn = $appx.PackageFamilyName }
} catch {}
if (-not $pkg) {
  $cand = Get-ChildItem 'C:\Program Files\WindowsApps' -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue | Sort-Object Name -Descending | Select-Object -First 1
  if ($cand) { $pkg = $cand.FullName }
}
if (-not $pkg) { Fail '未找到 Claude 包'; exit 10 }
if (-not $pfpn) {
  $dirName = Split-Path $pkg -Leaf; $parts = $dirName -split '_'
  if ($parts.Length -ge 3) { $pfpn = "$($parts[0])_$($parts[1])_$($parts[2])" }
}
Ok $pkg

if (-not (Test-Path -LiteralPath $BackupDir)) { Fail "备份目录不存在: $BackupDir"; exit 11 }

Step '以 SYSTEM 身份恢复原始文件...'
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$task = "ClaudeZhR_$stamp"
$root = Join-Path $env:ProgramData 'ClaudeZhInstaller'
$log = Join-Path $root "restore-$stamp.log"
# schtasks 的 /TR 最长 261 字符：参数写进短路径 runner，/TR 只指向它
$runner = Join-Path $root "run-restore-$stamp.ps1"
$runnerBody = @"
`$p = @{
  Pkg = '$($pkg.Replace("'", "''"))'
  BackupDir = '$($BackupDir.Replace("'", "''"))'
  LogPath = '$($log.Replace("'", "''"))'
}
& '$((Join-Path $ScriptDir 'system-restore.ps1').Replace("'", "''"))' @p
exit `$LASTEXITCODE
"@
Set-Content -LiteralPath $runner -Value $runnerBody -Encoding UTF8
$tr = "powershell -NoProfile -ExecutionPolicy Bypass -File `"$runner`""
if ($tr.Length -gt 261) { Fail "计划任务命令过长（$($tr.Length) 字符，上限 261）"; exit 52 }
schtasks /Create /TN $task /TR $tr /SC ONCE /ST 00:00 /RU SYSTEM /RL HIGHEST /F | Out-Null
if ($LASTEXITCODE -ne 0) { Fail '创建 SYSTEM 恢复任务失败'; exit 52 }
schtasks /Run /TN $task | Out-Null
$done = $false
for ($i = 0; $i -lt 180; $i++) {
  if (Test-Path -LiteralPath $log) {
    $c = Get-Content -LiteralPath $log -Raw -ErrorAction SilentlyContinue
    if ($c -match 'system restore done') { $done = $true; break }
  }
  Start-Sleep -Seconds 1
}
schtasks /Delete /TN $task /F | Out-Null
if (Test-Path -LiteralPath $log) { Write-Host (Get-Content -LiteralPath $log -Raw) }
if (-not $done -or (Get-Content -LiteralPath $log -Raw) -match 'FAILED') { Fail '恢复失败'; exit 50 }
Ok '原文件已恢复'

Step '恢复 config.json（以用户身份）...'
$cfgPath = Join-Path $env:LOCALAPPDATA 'Claude-3p\config.json'
$cfgBak = Join-Path $BackupDir 'config-orig.json'
if ((Test-Path -LiteralPath $cfgBak) -and (Test-Path -LiteralPath (Split-Path $cfgPath -Parent))) {
  Copy-Item -LiteralPath $cfgBak -Destination $cfgPath -Force
  Ok "config.json 已恢复"
}
$cfgLibraryBackup = Join-Path $BackupDir 'configLibrary'
$cfgLibraryPath = Join-Path $env:LOCALAPPDATA 'Claude-3p\configLibrary'
if (Test-Path -LiteralPath $cfgLibraryBackup) {
  Copy-Item -Path (Join-Path $cfgLibraryBackup '*') -Destination $cfgLibraryPath -Recurse -Force
  Ok "configLibrary 已恢复"
} else {
  $policy = 'HKCU:\SOFTWARE\Policies\Claude'
  if (Test-Path $policy) {
    Remove-ItemProperty -Path $policy -Name 'disableAutoUpdates' -ErrorAction SilentlyContinue
    Ok '已移除本安装器写入的 disableAutoUpdates 策略'
  }
}

Step '清除快捷方式启动参数...'
$ws = New-Object -ComObject WScript.Shell
foreach ($lp in @(
  (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Claude.lnk'),
  (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Claude.lnk'),
  (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Claude.lnk'),
  (Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'Claude.lnk'),
  (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Claude (中文).lnk')
) | Select-Object -Unique) {
  if (Test-Path -LiteralPath $lp) {
    $lnk = $ws.CreateShortcut($lp)
    if ($lnk.Arguments -match '--lang=') { $lnk.Arguments = ''; $lnk.Save(); Ok "已清除: $lp" }
  }
}

Step '启动 Claude...'
# 只杀包内的 claude.exe，不能按进程名全杀（本机其它 claude.exe 是 Claude Code CLI）
$pkgPrefix = $pkg.TrimEnd('\') + '\'
Get-CimInstance Win32_Process -Filter "Name='claude.exe'" -ErrorAction SilentlyContinue | ForEach-Object {
  $p = $_.ExecutablePath
  if ($p -and $p.StartsWith($pkgPrefix, [StringComparison]::OrdinalIgnoreCase)) { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
}
Start-Sleep -Seconds 2
if ($pfpn) { Start-Process -FilePath 'explorer.exe' -ArgumentList "shell:AppsFolder\$pfpn!Claude" }
else { Start-Process -FilePath (Join-Path $pkg 'app\claude.exe') }
Ok '已启动（英文原版）'
Write-Host "`n回滚完成。" -ForegroundColor Green
exit 0
