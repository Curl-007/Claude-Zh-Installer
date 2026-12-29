# 由计划任务以 SYSTEM 运行：把备份的原版 ion-dist / app.asar / claude.exe 恢复回包里（不改 ACL）
param(
  [Parameter(Mandatory = $true)][string]$Pkg,
  [Parameter(Mandatory = $true)][string]$BackupDir,
  [Parameter(Mandatory = $true)][string]$LogPath
)
$ErrorActionPreference = 'Continue'
function Log($m) { Add-Content -LiteralPath $LogPath -Value ("{0} {1}" -f (Get-Date -Format 'HH:mm:ss'), $m) -Encoding utf8 }
Set-Content -LiteralPath $LogPath -Value "=== system restore start ===" -Encoding utf8

$bakAsar    = Join-Path $BackupDir 'ion-dist-orig.asar'
$bakAppAsar = Join-Path $BackupDir 'app-orig.asar'
$bakExe     = Join-Path $BackupDir 'claude-orig.exe'
$asar       = Join-Path $Pkg 'app\resources\ion-dist.asar'
$appAsar    = Join-Path $Pkg 'app\resources\app.asar'
$exe        = Join-Path $Pkg 'app\claude.exe'

# 只杀包内的 claude.exe（本机其它 claude.exe 是 Claude Code CLI，按名全杀会误伤当前会话）
# 目录前缀带尾部分隔符，避免同前缀兄弟目录被误匹配。
$pkgPrefix = $Pkg.TrimEnd('\') + '\'
function Stop-PackagedClaude {
  $killed = 0
  try {
    Get-CimInstance Win32_Process -Filter "Name='claude.exe'" -ErrorAction SilentlyContinue | ForEach-Object {
      $p = $_.ExecutablePath
      if ($p -and $p.StartsWith($pkgPrefix, [StringComparison]::OrdinalIgnoreCase)) { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; $killed++ }
    }
  } catch { Log ("kill warning: " + $_.Exception.Message) }
  return $killed
}

try {
  Log ("running as: " + [Security.Principal.WindowsIdentity]::GetCurrent().Name)
  if (-not (Test-Path -LiteralPath $bakAsar)) { throw "备份 asar 不存在: $bakAsar" }
  if (-not (Test-Path -LiteralPath $bakExe))  { throw "备份 exe 不存在: $bakExe" }
  Log ("stopped packaged claude.exe count=" + (Stop-PackagedClaude))
  Start-Sleep -Seconds 2

  Copy-Item -LiteralPath $bakAsar -Destination $asar -Force -ErrorAction Stop
  Log ("ion-dist.asar restored, size=" + (Get-Item -LiteralPath $asar).Length)
  if (Test-Path -LiteralPath $bakAppAsar) {
    Copy-Item -LiteralPath $bakAppAsar -Destination $appAsar -Force -ErrorAction Stop
    Log ("app.asar restored, size=" + (Get-Item -LiteralPath $appAsar).Length)
  } else { Log "app.asar skipped (no backup in this backup dir)" }
  Copy-Item -LiteralPath $bakExe -Destination $exe -Force -ErrorAction Stop
  Log ("claude.exe restored, size=" + (Get-Item -LiteralPath $exe).Length)
  Log "=== system restore done ok ==="
} catch {
  Log ("FAILED: " + $_.Exception.Message)
  Log "=== system restore done FAILED ==="
  exit 5
}
exit 0