# 由计划任务以 SYSTEM 运行：恢复备份的原 asar 和原 exe
param(
  [Parameter(Mandatory = $true)][string]$Pkg,
  [Parameter(Mandatory = $true)][string]$BackupDir,
  [Parameter(Mandatory = $true)][string]$LogPath
)
$ErrorActionPreference = 'Continue'
function Log($m) { Add-Content -LiteralPath $LogPath -Value ("{0} {1}" -f (Get-Date -Format 'HH:mm:ss'), $m) -Encoding utf8 }
Set-Content -LiteralPath $LogPath -Value "=== system restore start ===" -Encoding utf8

$asar = Join-Path $Pkg 'app\resources\ion-dist.asar'
$appAsar = Join-Path $Pkg 'app\resources\app.asar'
$exe = Join-Path $Pkg 'app\claude.exe'
$bakAsar = Join-Path $BackupDir 'ion-dist-orig.asar'
$bakAppAsar = Join-Path $BackupDir 'app-orig.asar'
$bakExe = Join-Path $BackupDir 'claude-orig.exe'
try {
  if (-not (Test-Path -LiteralPath $bakAsar)) { throw "备份 asar 不存在: $bakAsar" }
  if (-not (Test-Path -LiteralPath $bakExe)) { throw "备份 exe 不存在: $bakExe" }
  Get-Process -Name claude -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 2
  Copy-Item -LiteralPath $bakAsar -Destination $asar -Force
  Log "asar restored"
  if (Test-Path -LiteralPath $bakAppAsar) {
    Copy-Item -LiteralPath $bakAppAsar -Destination $appAsar -Force
    Log "app.asar restored"
  } else {
    Log "app.asar backup missing, skipped"
  }
  Copy-Item -LiteralPath $bakExe -Destination $exe -Force
  Log "exe restored"
  Log "=== system restore done ok ==="
} catch {
  Log ("FAILED: " + $_.Exception.Message)
  Log "=== system restore done FAILED ==="
  exit 5
}
exit 0