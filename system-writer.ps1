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

$asar   = Join-Path $Pkg 'app\resources\ion-dist.asar'
$appAsar = Join-Path $Pkg 'app\resources\app.asar'
$exe    = Join-Path $Pkg 'app\claude.exe'

# 只杀包里这一个 claude.exe。本机其它 claude.exe 是 Claude Code CLI（npm 目录下），
# Get-Process -Name claude 会把当前会话自己一起杀掉，绝不能用。
# 目录前缀带尾部分隔符，避免同前缀兄弟目录被误匹配。
$pkgPrefix = $Pkg.TrimEnd('\') + '\'
function Stop-PackagedClaude {
  $killed = 0
  try {
    Get-CimInstance Win32_Process -Filter "Name='claude.exe'" -ErrorAction SilentlyContinue | ForEach-Object {
      $p = $_.ExecutablePath
      if ($p -and $p.StartsWith($pkgPrefix, [StringComparison]::OrdinalIgnoreCase)) {
        Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
        $killed++
      }
    }
  } catch { Log ("kill warning: " + $_.Exception.Message) }
  return $killed
}

try {
  Log ("running as: " + [Security.Principal.WindowsIdentity]::GetCurrent().Name)
  Log ("stopped packaged claude.exe count=" + (Stop-PackagedClaude))
  # 等进程真正退出并释放文件句柄
  $deadline = (Get-Date).AddSeconds(30)
  $busy = $true
  while ((Get-Date) -lt $deadline) {
    $busy = $false
    try { $fs = [IO.File]::Open($asar, 'Open', 'ReadWrite', 'None'); $fs.Close() } catch { $busy = $true }
    if (-not $busy) { break }
    Start-Sleep -Milliseconds 500
  }
  if ($busy) { Log "FAILED: ion-dist.asar 仍被占用（等待 30 秒超时），放弃写入"; Log "=== system writer done FAILED ==="; exit 6 }
  $left = @(Get-CimInstance Win32_Process -Filter "Name='claude.exe'" -ErrorAction SilentlyContinue |
            Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($pkgPrefix, [StringComparison]::OrdinalIgnoreCase) }).Count
  Log ("remaining packaged processes=" + $left)

  Copy-Item -LiteralPath $NewAsar -Destination $asar -Force -ErrorAction Stop
  Log ("ion-dist.asar replaced, size=" + (Get-Item -LiteralPath $asar).Length)

  $hashArgs = @('update-exe-hash.ts', '--exe', $exe, '--asar', $asar)
  if ($NewAppAsar -and (Test-Path -LiteralPath $NewAppAsar)) {
    Copy-Item -LiteralPath $NewAppAsar -Destination $appAsar -Force -ErrorAction Stop
    Log ("app.asar replaced, size=" + (Get-Item -LiteralPath $appAsar).Length)
    $hashArgs += @('--app-asar', $appAsar)
  } else {
    Log "app.asar skipped (no -NewAppAsar)"
  }

  $r = & $Node (Join-Path $ScriptDir $hashArgs[0]) $hashArgs[1..($hashArgs.Count - 1)] 2>&1
  Log ("node exit=$LASTEXITCODE : " + ($r -join ' | '))
  if ($LASTEXITCODE -ne 0) { Log "FAILED: hash update"; Log "=== system writer done FAILED ==="; exit 4 }
  Log "=== system writer done ok ==="
} catch {
  Log ("FAILED: " + $_.Exception.Message)
  Log "=== system writer done FAILED ==="
  exit 5
}
exit 0