# 由计划任务以 SYSTEM 运行：复制中文 asar 并更新 exe 哈希（不改 ACL，这是关键）
param(
  [Parameter(Mandatory = $true)][string]$Pkg,
  [Parameter(Mandatory = $true)][string]$NewAsar,
  [string]$NewAppAsar = '',
  [Parameter(Mandatory = $true)][string]$Node,
  [Parameter(Mandatory = $true)][string]$ScriptDir,
  [Parameter(Mandatory = $true)][string]$LogPath
)
$ErrorActionPreference = 'Continue'
function Log($m) { Add-Content -LiteralPath $LogPath -Value ("{0} {1}" -f (Get-Date -Format 'HH:mm:ss'), $m) -Encoding utf8 }
Set-Content -LiteralPath $LogPath -Value "=== system writer start ===" -Encoding utf8

$asar = Join-Path $Pkg 'app\resources\ion-dist.asar'
$appAsar = Join-Path $Pkg 'app\resources\app.asar'
$exe = Join-Path $Pkg 'app\claude.exe'
try {
  Log ("running as: " + [Security.Principal.WindowsIdentity]::GetCurrent().Name)
  Get-Process -Name claude -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
  Start-Sleep -Seconds 2
  if ($NewAppAsar) {
    Copy-Item -LiteralPath $NewAppAsar -Destination $appAsar -Force -ErrorAction Stop
    Log ("app.asar replaced, size=" + (Get-Item -LiteralPath $appAsar).Length)
  }
  Copy-Item -LiteralPath $NewAsar -Destination $asar -Force -ErrorAction Stop
  Log ("asar replaced, size=" + (Get-Item -LiteralPath $asar).Length)
  $r = & $Node (Join-Path $ScriptDir 'update-exe-hash.ts') --pkg $Pkg 2>&1
  Log ("node exit=$LASTEXITCODE : " + ($r -join ' | '))
  if ($LASTEXITCODE -ne 0) { Log "FAILED: hash update"; Log "=== system writer done FAILED ==="; exit 4 }
  Log "=== system writer done ok ==="
} catch {
  Log ("FAILED: " + $_.Exception.Message)
  Log "=== system writer done FAILED ==="
  exit 5
}
exit 0