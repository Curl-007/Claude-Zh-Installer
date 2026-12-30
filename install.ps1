# Claude Desktop 中文界面安装器（MSIX v20 体系，现场适配）
# 用法：
#   双击运行（自动请求管理员权限）
#   powershell -ExecutionPolicy Bypass -File install.ps1 -DryRun     # 只检测预览
#   powershell -ExecutionPolicy Bypass -File install.ps1 -NoLaunch   # 安装后不启动
param(
  [switch]$DryRun,
  [switch]$NoLaunch,
  [switch]$EnableAutoUpdates,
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

# 只杀包里那个 claude.exe（按可执行路径过滤）。本机其它 claude.exe 属于 Claude Code CLI，
# 按进程名全杀会把正在跑安装的会话一起干掉。
function Stop-PackagedClaude {
  $n = 0
  Get-CimInstance Win32_Process -Filter "Name='claude.exe'" -ErrorAction SilentlyContinue | ForEach-Object {
    $p = $_.ExecutablePath
    if ($p -and $p.StartsWith($pkgPrefix, [StringComparison]::OrdinalIgnoreCase)) {
      Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; $n++
    }
  }
  return $n
}

# ---------- 0) 自动提权（DryRun 只读，不需要管理员）----------
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin -and -not $DryRun) {
  Step '需要管理员权限，正在请求提权...'
  $argList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"")
  if ($DryRun) { $argList += '-DryRun' }
  if ($NoLaunch) { $argList += '-NoLaunch' }
  if ($EnableAutoUpdates) { $argList += '-EnableAutoUpdates' }
  if ($Lang -ne 'zh-CN') { $argList += @('-Lang', $Lang) }
  Start-Process powershell -Verb RunAs -ArgumentList $argList
  exit 0
}

Step 'Claude Desktop 中文界面安装器（MSIX v20 体系）'

# ---------- 1) 定位 Claude 包 ----------
Step '定位 Claude Desktop...'
$pkg = $null
$pfpn = $null
try {
  $appx = Get-AppxPackage -Name Claude -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($appx -and $appx.InstallLocation -and (Test-Path -LiteralPath $appx.InstallLocation)) {
    $pkg = $appx.InstallLocation
    $pfpn = $appx.PackageFamilyName
  }
} catch {}
if (-not $pkg) {
  $cand = Get-ChildItem 'C:\Program Files\WindowsApps' -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue |
    Sort-Object Name -Descending | Select-Object -First 1
  if ($cand) {
    $pkg = $cand.FullName
    $dirName = Split-Path $pkg -Leaf
    $pub = ($dirName -split '__')[-1]
    $name = ($dirName -split '_')[0] + '_' + ($dirName -split '_')[1]
    if ($pub) { $pfpn = "$name`_$pub" }
  }
}
if (-not $pkg) { Fail '未找到 MSIX 版 Claude Desktop（WindowsApps\Claude_*）。若你装的是传统安装版，请使用 claude-cowork-cn 原版 install.py。'; exit 10 }
# 目录前缀带尾部分隔符：避免同前缀的兄弟目录（版本号只差几位）被误匹配
$pkgPrefix = $pkg.TrimEnd('\') + '\'
$asar    = Join-Path $pkg 'app\resources\ion-dist.asar'
$appAsar = Join-Path $pkg 'app\resources\app.asar'
$exe     = Join-Path $pkg 'app\claude.exe'
$version = (Split-Path $pkg -Leaf) -replace '^Claude_([0-9.]+)_x64__.*$', '$1'
if (-not (Test-Path -LiteralPath $asar))    { Fail "未找到 ion-dist.asar：$asar"; exit 11 }
if (-not (Test-Path -LiteralPath $appAsar)) { Fail "未找到 app.asar：$appAsar"; exit 11 }
if (-not (Test-Path -LiteralPath $exe))     { Fail "未找到 claude.exe：$exe"; exit 12 }
if (-not $pfpn) { Fail '无法得到 PackageFamilyName，不能通过 AppsFolder 启动。'; exit 13 }
$appsFolder = "shell:AppsFolder\$pfpn!Claude"
Ok "Claude 版本: $version"
Ok "安装路径: $pkg"
Ok "启动标识: $appsFolder"

# user 侧数据（config.json 只能以用户身份写；SYSTEM 的 LOCALAPPDATA 是 systemprofile）
$cfgPath = Join-Path $env:LOCALAPPDATA 'Claude-3p\config.json'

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
$installLog = Join-Path $Root "install-$Stamp.log"
$needMB = 1000
Step "备份原文件（ion-dist 178MB + app 148MB + exe 240MB，约 590 MB）到 $backupDir ..."
$driveLetter = (Split-Path -Qualifier $Root).TrimEnd(':')
$free = (Get-PSDrive $driveLetter).Free / 1MB
if ($free -lt $needMB) { Fail "磁盘空间不足（剩余 $([math]::Round($free)) MB，需要约 $needMB MB）"; exit 30 }

if ($DryRun) {
  Step '[预演] 将执行：'
  Write-Host "  1. 备份 ion-dist.asar / app.asar / claude.exe / config.json -> $backupDir"
  Write-Host "  2. 生成中文 asar -> $workDir\ion-dist-zh-CN.asar 与 app-zh-CN.asar"
  Write-Host "  3. 以 SYSTEM 身份替换包内两份 asar 并更新 exe 内两个 asar 的哈希（不改 ACL）"
  Write-Host "  4. 清除快捷方式里的 --lang 参数并把目标指回真实 $exe（用户/公共/桌面 4 个位置）"
  Write-Host "  5. 以用户身份把 config.json 的 locale 写成 $Lang（应用启动后会自行改写，属尽力而为）"
  Write-Host "  6. 通过 AppsFolder 启动 Claude（$appsFolder），首次初始化后自动重启一次以稳定为中文界面"
  Ok '预演结束，未做任何修改。'
  exit 0
}

New-Item -ItemType Directory -Path $backupDir -Force | Out-Null
Copy-Item -LiteralPath $asar    -Destination (Join-Path $backupDir 'ion-dist-orig.asar') -Force
Copy-Item -LiteralPath $appAsar -Destination (Join-Path $backupDir 'app-orig.asar')      -Force
Copy-Item -LiteralPath $exe     -Destination (Join-Path $backupDir 'claude-orig.exe')    -Force
if (Test-Path -LiteralPath $cfgPath) { Copy-Item -LiteralPath $cfgPath -Destination (Join-Path $backupDir 'config-orig.json') -Force }
$cfgLibraryPath = Join-Path $env:LOCALAPPDATA 'Claude-3p\configLibrary'
if (Test-Path -LiteralPath $cfgLibraryPath) {
  Copy-Item -LiteralPath $cfgLibraryPath -Destination (Join-Path $backupDir 'configLibrary') -Recurse -Force
}
Ok '备份完成'

Start-Transcript -LiteralPath $installLog -Force | Out-Null

# ---------- 4) 现场生成中文 asar ----------
Step '生成中文 asar（检测版本结构 + 注入词典、语言白名单与首屏 locale 引导）...'
New-Item -ItemType Directory -Path $workDir -Force | Out-Null
$newAsar    = Join-Path $workDir 'ion-dist-zh-CN.asar'
$newAppAsar = Join-Path $workDir "app-$Lang.asar"
$adapterOut = & $node @($tsFlag + @((Join-Path $ScriptDir 'adapter.ts'), '--asar', $asar, '--out', $newAsar, '--dict', (Join-Path $ScriptDir 'dict'), '--app', $appAsar, '--out-app', $newAppAsar)) 2>&1
$adapterExit = $LASTEXITCODE
Write-Host ($adapterOut | Out-String)
if ($adapterExit -ne 0) { Fail "生成失败（退出码 $adapterExit）。见上方错误信息，未修改系统文件。"; exit 40 }
if (-not (Test-Path -LiteralPath $newAsar))    { Fail '生成的中文 ion-dist asar 不存在'; exit 41 }
if (-not (Test-Path -LiteralPath $newAppAsar)) { Fail '生成的中文 app asar 不存在'; exit 41 }
Ok "ion-dist 已生成: $([math]::Round((Get-Item $newAsar).Length / 1MB)) MB"
Ok "app.asar 已生成: $([math]::Round((Get-Item $newAppAsar).Length / 1MB)) MB"

# ---------- 5) SYSTEM 计划任务写入 ----------
Step '以 SYSTEM 身份写入包内文件（关键步骤，不改文件 ACL）...'
$taskName = "ClaudeZhW_$Stamp"
# schtasks 的 /TR 最长 261 字符：把完整参数写进一个短路径的 runner 脚本，/TR 只指向它。
$runner = Join-Path $Root "run-writer-$Stamp.ps1"
$runnerBody = @"
`$p = @{
  Pkg = '$($pkg.Replace("'", "''"))'
  NewAsar = '$($newAsar.Replace("'", "''"))'
  NewAppAsar = '$($newAppAsar.Replace("'", "''"))'
  Node = '$($node.Replace("'", "''"))'
  ScriptDir = '$($ScriptDir.Replace("'", "''"))'
  LogPath = '$($logPath.Replace("'", "''"))'
}
& '$((Join-Path $ScriptDir 'system-writer.ps1').Replace("'", "''"))' @p
exit `$LASTEXITCODE
"@
Set-Content -LiteralPath $runner -Value $runnerBody -Encoding UTF8
$tr = "powershell -NoProfile -ExecutionPolicy Bypass -File `"$runner`""
if ($tr.Length -gt 261) { Fail "计划任务命令过长（$($tr.Length) 字符，上限 261）：$tr"; exit 52 }
schtasks /Create /TN $taskName /TR $tr /SC ONCE /ST 00:00 /RU SYSTEM /RL HIGHEST /F | Out-Null
if ($LASTEXITCODE -ne 0) { Fail '创建 SYSTEM 计划任务失败（schtasks /Create 返回非零）。'; exit 52 }
schtasks /Run /TN $taskName | Out-Null
$done = $false
for ($i = 0; $i -lt 180; $i++) {
  if (Test-Path -LiteralPath $logPath) {
    $c = Get-Content -LiteralPath $logPath -Raw -ErrorAction SilentlyContinue
    if ($c -match 'system writer done') { $done = $true; break }
  }
  Start-Sleep -Seconds 1
}
schtasks /Delete /TN $taskName /F | Out-Null
if (Test-Path -LiteralPath $logPath) { Write-Host (Get-Content -LiteralPath $logPath -Raw) }
if (-not $done) { Fail ("SYSTEM 写入超时（180 秒）或失败。任务可能已开始改写包内文件，请先运行 rollback.ps1 -BackupDir `"$backupDir`" 确认恢复原版后再重试。备份: $backupDir"); exit 50 }
if ((Get-Content -LiteralPath $logPath -Raw) -match 'done FAILED') { Fail ("SYSTEM 写入失败（包内 asar 可能已被替换但 exe 哈希未同步，此时 Claude 无法启动）。请立即运行 rollback.ps1 恢复。备份: $backupDir"); exit 51 }
Ok '包内文件已替换，exe 内两个 asar 哈希均已更新并验证一致'

# ---------- 6) 快捷方式：清掉 --lang、指回真实 exe ----------
Step '修正快捷方式（--lang 在新版已无意义，指向失效的旧路径会导致启动失败）...'
$lnkPaths = @(
  (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Claude.lnk'),
  (Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Claude.lnk'),
  (Join-Path ([Environment]::GetFolderPath('Desktop')) 'Claude.lnk'),
  (Join-Path ([Environment]::GetFolderPath('CommonDesktopDirectory')) 'Claude.lnk')
) | Select-Object -Unique
$ws = New-Object -ComObject WScript.Shell
foreach ($lp in $lnkPaths) {
  if (Test-Path -LiteralPath $lp) {
    $lnk = $ws.CreateShortcut($lp)
    if ($lnk.TargetPath -match 'Claude.*\\app\\claude\.exe' -or $lnk.Arguments -match '--lang=') {
      $old = $lnk.TargetPath
      $lnk.TargetPath = $exe
      $lnk.Arguments = ''
      $lnk.WorkingDirectory = Split-Path $exe -Parent
      $lnk.Save()
      Ok "已修正: $lp (原目标 $old)"
    }
  }
}

# ---------- 7) config.json 主进程 locale（以用户身份写，不影响 SPA 主文案）----------
Step "以用户身份写入 config.json 的 locale=$Lang ..."
if (Test-Path -LiteralPath $cfgPath) {
  $raw = Get-Content -LiteralPath $cfgPath -Raw
  $before = (& $node -e "const fs=require('fs');const o=JSON.parse(fs.readFileSync(process.argv[1],'utf8'));console.log(Object.keys(o).length)" $cfgPath 2>$null)
  if ($raw -match '"locale"\s*:\s*"[^"]*"') {
    $newRaw = [regex]::Replace($raw, '"locale"\s*:\s*"[^"]*"', "`"locale`": `"$Lang`"", 1)
  } else {
    $newRaw = $raw -replace '^\s*\{', "{`"locale`": `"$Lang`","
  }
  if ($newRaw -ne $raw) {
    # PowerShell 5.1 的 Set-Content -Encoding UTF8 会加 BOM，config.json 原本无 BOM，用 .NET 无 BOM 写入
    [IO.File]::WriteAllText($cfgPath, $newRaw, (New-Object Text.UTF8Encoding($false)))
  }
  $after = (& $node -e "const fs=require('fs');const o=JSON.parse(fs.readFileSync(process.argv[1],'utf8'));console.log(Object.keys(o).length)" $cfgPath 2>$null)
  if ($before -ne $after) { Fail "config.json 键数变化（$before -> $after），已中止启动。原文件在 $backupDir\config-orig.json；完整恢复请运行 rollback.ps1 -BackupDir `"$backupDir`""; exit 60 }
  Ok "config.json locale=$Lang（键数 $after 未变）"
} else {
  Warn "未找到 $cfgPath（Claude 尚未启动过），跳过"
}

# ---------- 7.5) 禁止自动更新：避免 MSIX 整包升级覆盖中文 asar ----------
Step '设置 Claude 自动更新策略...'
if ($EnableAutoUpdates) {
  Warn '本次按 -EnableAutoUpdates 保留自动更新；升级后需重新运行本安装器'
} else {
  $disableResult = $null
  if (Test-Path -LiteralPath $cfgLibraryPath) {
    $metaPath = Join-Path $cfgLibraryPath '_meta.json'
    if (Test-Path -LiteralPath $metaPath) {
      try {
        $meta = Get-Content -LiteralPath $metaPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $appliedId = ([string]$meta.appliedId).Trim()
        $appliedCfg = if ($appliedId) { Join-Path $cfgLibraryPath "$appliedId.json" } else { $null }
        if ($appliedCfg -and (Test-Path -LiteralPath $appliedCfg)) {
          $nodeSetUpdate = "const fs=require('fs');const p=process.argv[1];const o=JSON.parse(fs.readFileSync(p,'utf8'));const before=o.disableAutoUpdates;o.disableAutoUpdates=true;fs.writeFileSync(p,JSON.stringify(o,null,2)+'\n',{encoding:'utf8'});console.log(JSON.stringify({before,after:o.disableAutoUpdates}))"
          $disableResult = (& $node -e $nodeSetUpdate $appliedCfg 2>&1 | Out-String).Trim()
          if ($LASTEXITCODE -ne 0 -or $disableResult -notmatch '"after":true') {
            Fail "写入第三方面板配置 disableAutoUpdates 失败：$disableResult"
          } else {
            Ok "已在当前配置（$appliedId）写入 disableAutoUpdates=true"
          }
        }
      } catch {
        Warn "解析 configLibrary 失败，跳过配置库策略：$($_.Exception.Message)"
      }
    }
  }
  if (-not $disableResult -or $disableResult -notmatch '"after":true') {
    $policy = 'HKCU:\SOFTWARE\Policies\Claude'
    New-Item -Path $policy -Force | Out-Null
    New-ItemProperty -Path $policy -Name 'disableAutoUpdates' -Value 1 -PropertyType DWord -Force | Out-Null
    Ok "已写入注册表策略: $policy\disableAutoUpdates=1"
  }
}

# ---------- 8) 启动 ----------
if (-not $NoLaunch) {
  Step '启动 Claude（通过 AppsFolder 激活 MSIX 应用）...'
  $k = Stop-PackagedClaude
  if ($k) { Start-Sleep -Seconds 2 }
  Start-Process -FilePath 'explorer.exe' -ArgumentList $appsFolder
  # 等首次启动的进程真正出现（最多 30 秒）再开始计时，避免慢启动被中途重启
  $appeared = $false
  for ($i = 0; $i -lt 60; $i++) {
    $alive = @(Get-CimInstance Win32_Process -Filter "Name='claude.exe'" -ErrorAction SilentlyContinue | Where-Object { $_.ExecutablePath -and $_.ExecutablePath.StartsWith($pkgPrefix, [StringComparison]::OrdinalIgnoreCase) }).Count
    if ($alive -gt 0) { $appeared = $true; break }
    Start-Sleep -Milliseconds 500
  }
  if (-not $appeared) { Warn '30 秒内未检测到 Claude 进程，仍按计划重启一次' }
  # 首次启动需要让首屏引导脚本把 spa:locale 写成 zh-CN 并填充 catalog 缓存；
  # 这一轮界面可能仍是英文，随后以用户身份重启一次，保证用户第一眼看到的是中文。
  Step '首次启动完成初始化后自动重启一次（使界面语言稳定为中文）...'
  Start-Sleep -Seconds 12
  $k2 = Stop-PackagedClaude
  Start-Sleep -Seconds 3
  Start-Process -FilePath 'explorer.exe' -ArgumentList $appsFolder
  Ok "已启动（重启前关闭的进程数 $k2）"
}

Stop-Transcript | Out-Null

Write-Host "`n安装完成！" -ForegroundColor Green
Write-Host "如果界面仍是英文：在 Claude 里打开 设置 → 语言，选一次「中文」，之后会一直记住。" -ForegroundColor Yellow
Write-Host "备份位置: $backupDir" -ForegroundColor DarkGray
Write-Host "回滚命令: powershell -File `"$(Join-Path $ScriptDir 'rollback.ps1')`" -BackupDir `"$backupDir`"" -ForegroundColor DarkGray
Write-Host "安装日志: $installLog" -ForegroundColor DarkGray
exit 0
