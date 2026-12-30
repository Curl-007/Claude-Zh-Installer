# Claude Desktop localization guard.
#
# This script is designed to run at user logon under NT AUTHORITY\SYSTEM. It
# checks only the ASAR header plus a small portion of index.html. When the
# installed package version changes or the Chinese catalog/bootstrap markers
# are missing, it invokes the existing install.ps1 -NoLaunch flow.
#
# The guard never uses takeown or icacls and never edits package ACLs.

[CmdletBinding()]
param(
  [string]$InstallScript = '',
  [switch]$DryRun,
  [switch]$Force,
  [int]$FailureCooldownMinutes = 15,
  [string]$StatePath = '',
  [string]$AsarPath = '',
  [string]$AppAsarPath = ''
)

$ErrorActionPreference = 'Stop'
$script:DryRun = [bool]$DryRun
$script:LogPath = ''
$Root = Join-Path $env:ProgramData 'ClaudeZhInstaller'

if (-not $InstallScript) {
  $bundled = Join-Path $PSScriptRoot 'payload\install.ps1'
  $local = Join-Path $PSScriptRoot 'install.ps1'
  if (Test-Path -LiteralPath $bundled) {
    $InstallScript = $bundled
  } else {
    $InstallScript = $local
  }
}
if (-not $StatePath) {
  $StatePath = Join-Path $Root 'guard-state.json'
}

function Write-GuardLog {
  param(
    [ValidateSet('INFO', 'WARN', 'ERROR')]
    [string]$Level = 'INFO',
    [string]$Message
  )
  $line = '{0} [{1}] {2}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'), $Level, $Message
  Write-Host $line
  if ($script:LogPath -and -not $script:DryRun) {
    try {
      [IO.File]::AppendAllText(
        $script:LogPath,
        $line + [Environment]::NewLine,
        (New-Object Text.UTF8Encoding($false))
      )
    } catch {}
  }
}

function Test-IsAdministrative {
  return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
  )
}

function Get-WindowsAppsClaudePackages {
  $result = @()
  $dirs = Get-ChildItem -LiteralPath 'C:\Program Files\WindowsApps' -Directory -Filter 'Claude_*' -ErrorAction SilentlyContinue
  foreach ($dir in $dirs) {
    $m = [regex]::Match($dir.Name, '^Claude_([0-9]+(?:\.[0-9]+)+)_[^_]+__(.+)$')
    if (-not $m.Success) { continue }
    $manifest = Join-Path $dir.FullName 'AppxManifest.xml'
    $ion = Join-Path $dir.FullName 'app\resources\ion-dist.asar'
    if (-not (Test-Path -LiteralPath $manifest) -or -not (Test-Path -LiteralPath $ion)) { continue }
    $result += [pscustomobject]@{
      PackageFullName = $dir.Name
      Version = $m.Groups[1].Value
      InstallLocation = $dir.FullName
      PackageFamilyName = 'Claude_' + $m.Groups[2].Value
      Source = 'WindowsAppsFallback'
    }
  }
  return $result
}

function Get-ClaudePackage {
  $all = @()
  try {
    $all = @(Get-AppxPackage -Name 'Claude' -AllUsers -ErrorAction Stop)
  } catch {
    Write-GuardLog INFO ("Get-AppxPackage -AllUsers unavailable: " + $_.Exception.Message)
  }
  if ($all.Count -eq 0) {
    try {
      $all = @(Get-AppxPackage -Name 'Claude' -ErrorAction Stop)
    } catch {
      Write-GuardLog WARN ("Get-AppxPackage for the current user failed: " + $_.Exception.Message)
    }
  }
  $all = @($all | Where-Object { $_ -and $_.InstallLocation -and $_.Version })
  if ($all.Count -eq 0) {
    $all = @(Get-WindowsAppsClaudePackages)
  }
  if ($all.Count -eq 0) { return $null }

  $unique = @{}
  foreach ($pkg in $all) {
    $key = [string]$pkg.PackageFullName
    if (-not $key) { $key = [string]$pkg.InstallLocation }
    if (-not $unique.ContainsKey($key)) {
      $unique[$key] = [pscustomobject]@{
        PackageFullName = [string]$pkg.PackageFullName
        Version = [string]$pkg.Version
        InstallLocation = [string]$pkg.InstallLocation
        PackageFamilyName = [string]$pkg.PackageFamilyName
        Source = if ($pkg.Source) { [string]$pkg.Source } else { 'Get-AppxPackage' }
      }
    }
  }
  return @($unique.Values | Sort-Object { [version]$_.Version } -Descending | Select-Object -First 1)[0]
}

function Read-ExactBytes {
  param(
    [IO.Stream]$Stream,
    [byte[]]$Buffer,
    [int]$Count,
    [string]$Label
  )
  $offset = 0
  while ($offset -lt $Count) {
    $n = $Stream.Read($Buffer, $offset, $Count - $offset)
    if ($n -le 0) { throw "Unexpected EOF while reading $Label" }
    $offset += $n
  }
}

function Read-AsarInfo {
  param([Parameter(Mandatory = $true)][string]$Path)
  if (-not (Test-Path -LiteralPath $Path)) { throw "ASAR not found: $Path" }
  $stream = [IO.File]::Open(
    $Path,
    [IO.FileMode]::Open,
    [IO.FileAccess]::Read,
    [IO.FileShare]::ReadWrite
  )
  try {
    $head = New-Object byte[] 16
    Read-ExactBytes $stream $head 16 "$Path header"
    $magic = [BitConverter]::ToUInt32($head, 0)
    $pickleSize = [BitConverter]::ToUInt32($head, 4)
    $jsonSize = [BitConverter]::ToUInt32($head, 12)
    if ($magic -ne 4) { throw "Not an ASAR file (magic=$magic): $Path" }
    if ($pickleSize -le 0 -or $pickleSize -gt 256MB) { throw "Invalid ASAR pickle size: $pickleSize" }
    if ($jsonSize -le 2 -or $jsonSize -gt $pickleSize) { throw "Invalid ASAR JSON size: $jsonSize" }
    if ($jsonSize -gt 64MB) { throw "ASAR header is unexpectedly large: $jsonSize" }
    $jsonBuf = New-Object byte[] ([int]$jsonSize)
    Read-ExactBytes $stream $jsonBuf ([int]$jsonSize) "$Path header JSON"
    $jsonText = [Text.Encoding]::UTF8.GetString($jsonBuf).TrimEnd([char[]]@([char]0))
    $rootObject = ConvertFrom-Json -InputObject $jsonText
    if (-not $rootObject -or -not $rootObject.files) { throw "ASAR header has no file tree: $Path" }
    return [pscustomobject]@{
      Path = $Path
      Tree = $rootObject.files
      ContentBase = [int64](8 + $pickleSize)
      Size = (Get-Item -LiteralPath $Path).Length
    }
  } finally {
    $stream.Dispose()
  }
}

function Get-AsarNode {
  param(
    [Parameter(Mandatory = $true)]$Asar,
    [Parameter(Mandatory = $true)][string]$VirtualPath
  )
  $current = $Asar.Tree
  $parts = $VirtualPath.Split('/')
  for ($i = 0; $i -lt $parts.Count; $i++) {
    $part = $parts[$i]
    if ($null -eq $current) { return $null }
    $prop = $current.PSObject.Properties[$part]
    if (-not $prop) { return $null }
    $current = $prop.Value
    if ($i -lt ($parts.Count - 1)) {
      $filesProp = $current.PSObject.Properties['files']
      if (-not $filesProp) { return $null }
      $current = $filesProp.Value
    }
  }
  return $current
}

function Read-AsarFileText {
  param(
    [Parameter(Mandatory = $true)]$Asar,
    [Parameter(Mandatory = $true)][string]$VirtualPath
  )
  $node = Get-AsarNode -Asar $Asar -VirtualPath $VirtualPath
  if (-not $node -or $node.unpacked -eq $true -or $null -eq $node.offset) { return $null }
  $size = [int]$node.size
  if ($size -lt 0 -or $size -gt 16MB) { return $null }
  $offset = [int64]$node.offset
  $stream = [IO.File]::Open(
    $Asar.Path,
    [IO.FileMode]::Open,
    [IO.FileAccess]::Read,
    [IO.FileShare]::ReadWrite
  )
  try {
    [void]$stream.Seek($Asar.ContentBase + $offset, [IO.SeekOrigin]::Begin)
    $buf = New-Object byte[] $size
    if ($size -gt 0) { Read-ExactBytes $stream $buf $size "$($Asar.Path):$VirtualPath" }
    return [Text.Encoding]::UTF8.GetString($buf)
  } finally {
    $stream.Dispose()
  }
}

function Test-ClaudePatch {
  param(
    [Parameter(Mandatory = $true)][string]$IonAsarPath,
    [Parameter(Mandatory = $true)][string]$AppAsarPath
  )
  $missing = @()
  $ionMissing = @()
  $appMissing = @()
  $bootstrapPresent = $false
  $catalogInIndex = $false
  $ionReadable = $false
  $appReadable = $false

  try {
    $ion = Read-AsarInfo -Path $IonAsarPath
    $ionReadable = $true
    foreach ($vp in @(
      'i18n/zh-CN.json',
      'i18n/frame-shell/zh-CN.json',
      'i18n/dynamic/zh-CN.json'
    )) {
      if (-not (Get-AsarNode -Asar $ion -VirtualPath $vp)) {
        $ionMissing += $vp
        $missing += "ion:$vp"
      }
    }
    $indexText = Read-AsarFileText -Asar $ion -VirtualPath 'index.html'
    if ($null -ne $indexText) {
      $bootstrapPresent = $indexText.IndexOf('data-claude-zh-bootstrap', [StringComparison]::Ordinal) -ge 0
      $catalogInIndex = $indexText.IndexOf('zh-CN:', [StringComparison]::Ordinal) -ge 0
    }
    if (-not $bootstrapPresent) { $missing += 'ion:index.html:data-claude-zh-bootstrap' }
    if (-not $catalogInIndex) { $missing += 'ion:index.html:zh-CN-catalog' }
  } catch {
    $missing += ('ion:read-error:' + $_.Exception.Message)
  }

  try {
    $app = Read-AsarInfo -Path $AppAsarPath
    $appReadable = $true
    if (-not (Get-AsarNode -Asar $app -VirtualPath 'resources/i18n/zh-CN.json')) {
      $appMissing += 'resources/i18n/zh-CN.json'
      $missing += 'app:resources/i18n/zh-CN.json'
    }
  } catch {
    $missing += ('app:read-error:' + $_.Exception.Message)
  }

  return [pscustomobject]@{
    Patched = ($missing.Count -eq 0)
    IonReadable = $ionReadable
    AppReadable = $appReadable
    BootstrapPresent = $bootstrapPresent
    CatalogInIndex = $catalogInIndex
    IonMissing = $ionMissing
    AppMissing = $appMissing
    Missing = $missing
  }
}

function Read-GuardState {
  param([string]$Path)
  $state = @{}
  if (Test-Path -LiteralPath $Path) {
    try {
      $raw = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
      if ($raw.Trim()) {
        $obj = ConvertFrom-Json -InputObject $raw
        foreach ($prop in $obj.PSObject.Properties) {
          $state[$prop.Name] = $prop.Value
        }
      }
    } catch {
      Write-GuardLog WARN ("Ignoring unreadable state file: " + $_.Exception.Message)
    }
  }
  return $state
}

function Write-GuardState {
  param(
    [string]$Path,
    [System.Collections.IDictionary]$State
  )
  $dir = Split-Path -Parent $Path
  if ($dir -and -not (Test-Path -LiteralPath $dir)) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
  }
  $tmp = $Path + '.tmp-' + $PID
  $json = ($State | ConvertTo-Json -Depth 6)
  [IO.File]::WriteAllText($tmp, $json, (New-Object Text.UTF8Encoding($false)))
  Move-Item -LiteralPath $tmp -Destination $Path -Force
}

function Test-PayloadManifest {
  param(
    [string]$ManifestPath,
    [string]$RootPath,
    [string]$InstallScriptPath
  )
  if (-not (Test-Path -LiteralPath $ManifestPath)) {
    return [pscustomobject]@{ Checked = $false; Ok = $true; Files = 0; Reason = 'manifest not present (manual/development run)' }
  }

  $manifest = ConvertFrom-Json -InputObject (Get-Content -LiteralPath $ManifestPath -Raw)
  $payloadRoot = [IO.Path]::GetFullPath((Join-Path $RootPath 'payload'))
  $installFull = [IO.Path]::GetFullPath($InstallScriptPath)
  $prefix = $payloadRoot.TrimEnd('\') + '\'
  if (-not $installFull.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
    return [pscustomobject]@{ Checked = $true; Ok = $false; Files = 0; Reason = 'install.ps1 is outside the protected payload directory' }
  }

  $count = 0
  foreach ($entry in @($manifest.files)) {
    $count++
    $relative = [string]$entry.path
    if ($relative -match '(^|[\\/])\.\.([\\/]|$)') {
      return [pscustomobject]@{ Checked = $true; Ok = $false; Files = $count; Reason = "unsafe manifest path: $relative" }
    }
    $full = [IO.Path]::GetFullPath((Join-Path $RootPath $relative))
    if (-not $full.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
      return [pscustomobject]@{ Checked = $true; Ok = $false; Files = $count; Reason = "manifest path escapes payload: $relative" }
    }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) {
      return [pscustomobject]@{ Checked = $true; Ok = $false; Files = $count; Reason = "manifest file missing: $relative" }
    }
    $actual = (Get-FileHash -LiteralPath $full -Algorithm SHA256).Hash.ToLowerInvariant()
    $expected = ([string]$entry.sha256).ToLowerInvariant()
    if ($actual -ne $expected) {
      return [pscustomobject]@{ Checked = $true; Ok = $false; Files = $count; Reason = "hash mismatch: $relative" }
    }
  }
  return [pscustomobject]@{ Checked = $true; Ok = ($count -gt 0); Files = $count; Reason = if ($count -gt 0) { 'all payload hashes verified' } else { 'manifest is empty' } }
}

function Invoke-Installer {
  param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)][string]$LogDir
  )
  if (-not (Test-Path -LiteralPath $Path)) { throw "install.ps1 not found: $Path" }
  New-Item -ItemType Directory -Path $LogDir -Force | Out-Null
  $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
  $outLog = Join-Path $LogDir "guard-install-$stamp.stdout.log"
  $errLog = Join-Path $LogDir "guard-install-$stamp.stderr.log"
  $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $escapedInstall = $Path.Replace('"', '\"')
  $arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$escapedInstall`" -NoLaunch"
  $proc = Start-Process -FilePath $psExe -ArgumentList $arguments -WindowStyle Hidden -PassThru -Wait `
    -RedirectStandardOutput $outLog -RedirectStandardError $errLog
  return [pscustomobject]@{
    ExitCode = $proc.ExitCode
    StdoutLog = $outLog
    StderrLog = $errLog
  }
}

$exitCode = 0
$result = $null
$mutex = $null
$acquired = $false

try {
  if (-not $DryRun) {
    if (-not (Test-IsAdministrative)) {
      throw 'The guard must run elevated (normally as NT AUTHORITY\SYSTEM via Scheduled Tasks).'
    }
    $logDir = Join-Path $Root 'logs'
    New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    $script:LogPath = Join-Path $logDir ('guard-' + (Get-Date -Format 'yyyyMMdd') + '.log')
    $mutex = New-Object System.Threading.Mutex($false, 'Global\ClaudeZhInstaller.LogonGuard')
    try {
      $acquired = $mutex.WaitOne(0)
    } catch [System.Threading.AbandonedMutexException] {
      $acquired = $true
      Write-GuardLog WARN 'Recovered an abandoned previous guard mutex.'
    }
    if (-not $acquired) {
      Write-GuardLog WARN 'Another guard instance is already running; skipping this trigger.'
      exit 0
    }
  }

  Write-GuardLog INFO ("mode=" + $(if ($DryRun) { 'DryRun' } else { 'Apply' }) + "; user=" + [Security.Principal.WindowsIdentity]::GetCurrent().Name)

  $manifestCheck = Test-PayloadManifest `
    -ManifestPath (Join-Path $PSScriptRoot 'manifest.json') `
    -RootPath $PSScriptRoot `
    -InstallScriptPath $InstallScript
  Write-GuardLog INFO ("payload manifest: checked=$($manifestCheck.Checked) ok=$($manifestCheck.Ok) files=$($manifestCheck.Files) reason=$($manifestCheck.Reason)")
  if (-not $manifestCheck.Ok) { throw ("Protected payload verification failed: " + $manifestCheck.Reason) }

  $pkg = Get-ClaudePackage
  if (-not $pkg) {
    if (-not ($AsarPath -and $AppAsarPath)) { throw 'Claude MSIX package was not found.' }
    $pkg = [pscustomobject]@{ PackageFullName = '(test-paths)'; Version = 'unknown'; InstallLocation = '(none)'; PackageFamilyName = ''; Source = 'TestPaths' }
  }
  if (-not $AsarPath) { $AsarPath = Join-Path $pkg.InstallLocation 'app\resources\ion-dist.asar' }
  if (-not $AppAsarPath) { $AppAsarPath = Join-Path $pkg.InstallLocation 'app\resources\app.asar' }

  $state = Read-GuardState -Path $StatePath
  $patch = Test-ClaudePatch -IonAsarPath $AsarPath -AppAsarPath $AppAsarPath
  $lastGood = [string]$state['lastGoodVersion']
  $versionChanged = [bool]($lastGood -and ($lastGood -ne [string]$pkg.Version))
  $reasons = @()
  if ($versionChanged) { $reasons += "version-changed:$lastGood->$($pkg.Version)" }
  if (-not $patch.Patched) { $reasons += ('patch-markers-missing:' + ($patch.Missing -join ',')) }
  if ($Force) { $reasons += 'force-requested' }
  $needsPatch = ($reasons.Count -gt 0)

  $retryAfter = $null
  if ($state.ContainsKey('retryAfterUtc') -and $state['retryAfterUtc']) {
    try {
      $retryAfter = [DateTime]::Parse(
        [string]$state['retryAfterUtc'],
        [Globalization.CultureInfo]::InvariantCulture,
        [Globalization.DateTimeStyles]::RoundtripKind
      ).ToUniversalTime()
    } catch {}
  }
  $cooldownActive = [bool]($retryAfter -and ([DateTime]::UtcNow -lt $retryAfter) -and -not $Force)

  $result = [pscustomobject]@{
    mode = if ($DryRun) { 'DryRun' } else { 'Apply' }
    timestampUtc = [DateTime]::UtcNow.ToString('o')
    package = $pkg
    asarPath = $AsarPath
    appAsarPath = $AppAsarPath
    statePath = $StatePath
    lastGoodVersion = $lastGood
    versionChanged = $versionChanged
    patch = $patch
    needsPatch = $needsPatch
    reasons = $reasons
    cooldownActive = $cooldownActive
    retryAfterUtc = if ($retryAfter) { $retryAfter.ToString('o') } else { $null }
    wouldInvokeInstaller = [bool]($needsPatch -and -not $cooldownActive)
    installer = $InstallScript
  }

  if (-not $needsPatch) {
    $state['lastCheckUtc'] = [DateTime]::UtcNow.ToString('o')
    $state['lastResult'] = 'ok-no-action'
    if ($patch.Patched) { $state['lastGoodVersion'] = [string]$pkg.Version }
    $state['lastPackageFullName'] = [string]$pkg.PackageFullName
    if (-not $DryRun) { Write-GuardState -Path $StatePath -State $state }
    Write-GuardLog INFO ("No action needed: version=$($pkg.Version), patched=$($patch.Patched)")
    $result | ConvertTo-Json -Depth 7
    exit 0
  }

  if ($cooldownActive) {
    Write-GuardLog WARN ("Repair is required but failure cooldown is active until $($retryAfter.ToString('o')). Reasons: " + ($reasons -join '; '))
    $result | ConvertTo-Json -Depth 7
    exit 0
  }

  if ($DryRun) {
    Write-GuardLog WARN ('DryRun: installer would be invoked. Reasons: ' + ($reasons -join '; '))
    $result | ConvertTo-Json -Depth 7
    exit 0
  }

  Write-GuardLog WARN ('Repair required. Invoking installer: ' + ($reasons -join '; '))
  $installResult = Invoke-Installer -Path $InstallScript -LogDir (Join-Path $Root 'logs')
  Write-GuardLog INFO ("installer exit=$($installResult.ExitCode); stdout=$($installResult.StdoutLog); stderr=$($installResult.StderrLog)")

  if ($installResult.ExitCode -ne 0) {
    $state['lastCheckUtc'] = [DateTime]::UtcNow.ToString('o')
    $state['lastAttemptUtc'] = [DateTime]::UtcNow.ToString('o')
    $state['lastResult'] = 'installer-failed'
    $state['lastExitCode'] = $installResult.ExitCode
    $state['lastError'] = "install.ps1 exited with $($installResult.ExitCode)"
    $state['lastPackageFullName'] = [string]$pkg.PackageFullName
    if ($FailureCooldownMinutes -gt 0) {
      $state['retryAfterUtc'] = [DateTime]::UtcNow.AddMinutes($FailureCooldownMinutes).ToString('o')
    }
    Write-GuardState -Path $StatePath -State $state
    $result | Add-Member -NotePropertyName installerExitCode -NotePropertyValue $installResult.ExitCode
    $result | Add-Member -NotePropertyName installerStdout -NotePropertyValue $installResult.StdoutLog
    $result | Add-Member -NotePropertyName installerStderr -NotePropertyValue $installResult.StderrLog
    $result | ConvertTo-Json -Depth 7
    throw "Installer failed with exit code $($installResult.ExitCode)"
  }

  $verifyPkg = Get-ClaudePackage
  if (-not $verifyPkg) { $verifyPkg = $pkg }
  $verify = Test-ClaudePatch `
    -IonAsarPath (Join-Path $verifyPkg.InstallLocation 'app\resources\ion-dist.asar') `
    -AppAsarPath (Join-Path $verifyPkg.InstallLocation 'app\resources\app.asar')
  if (-not $verify.Patched) {
    $state['lastCheckUtc'] = [DateTime]::UtcNow.ToString('o')
    $state['lastAttemptUtc'] = [DateTime]::UtcNow.ToString('o')
    $state['lastResult'] = 'verification-failed'
    $state['lastError'] = 'post-install patch markers missing: ' + ($verify.Missing -join ', ')
    if ($FailureCooldownMinutes -gt 0) {
      $state['retryAfterUtc'] = [DateTime]::UtcNow.AddMinutes($FailureCooldownMinutes).ToString('o')
    }
    Write-GuardState -Path $StatePath -State $state
    $result | Add-Member -NotePropertyName installerExitCode -NotePropertyValue 0
    $result | Add-Member -NotePropertyName verification -NotePropertyValue $verify
    $result | ConvertTo-Json -Depth 7
    throw ("Post-install verification failed: " + ($verify.Missing -join ', '))
  }

  $state['lastCheckUtc'] = [DateTime]::UtcNow.ToString('o')
  $state['lastAttemptUtc'] = [DateTime]::UtcNow.ToString('o')
  $state['lastPatchUtc'] = [DateTime]::UtcNow.ToString('o')
  $state['lastResult'] = 'patched'
  $state['lastExitCode'] = 0
  $state['lastGoodVersion'] = [string]$verifyPkg.Version
  $state['lastPackageFullName'] = [string]$verifyPkg.PackageFullName
  $state.Remove('retryAfterUtc')
  $state.Remove('lastError')
  Write-GuardState -Path $StatePath -State $state
  Write-GuardLog INFO ("Repair completed and verified; version=$($verifyPkg.Version)")
  $result | Add-Member -NotePropertyName installerExitCode -NotePropertyValue 0
  $result | Add-Member -NotePropertyName verification -NotePropertyValue $verify
  $result | ConvertTo-Json -Depth 7
} catch {
  Write-GuardLog ERROR ($_.Exception.Message)
  if ($script:LogPath -and $_.InvocationInfo -and $_.InvocationInfo.PositionMessage) {
    Write-GuardLog ERROR ($_.InvocationInfo.PositionMessage -replace '\r?\n', ' ')
  }
  $exitCode = 1
} finally {
  if ($mutex) {
    try { if ($acquired) { $mutex.ReleaseMutex() } } catch {}
    try { $mutex.Dispose() } catch {}
  }
}

exit $exitCode
