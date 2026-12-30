# Register or remove the Claude Desktop localization logon guard.
#
# The guard payload is copied into a SYSTEM/Administrators-only directory under
# ProgramData. This avoids leaving a SYSTEM scheduled task pointed at a
# user-writable Desktop directory, and does not change any MSIX package ACL.

[CmdletBinding()]
param(
  [string]$TaskName = 'ClaudeZhInstallerGuard',
  [string]$GuardScript = '',
  [string]$InstallScript = '',
  [string]$GuardHome = '',
  [int]$FailureCooldownMinutes = 15,
  [switch]$DryRun,
  [switch]$Uninstall,
  [switch]$RunNow,
  [switch]$NoAclHardening
)

$ErrorActionPreference = 'Stop'
$ProjectRoot = $PSScriptRoot
$ProgramDataRoot = Join-Path $env:ProgramData 'ClaudeZhInstaller'
if (-not $GuardHome) { $GuardHome = Join-Path $ProgramDataRoot 'guard' }
if (-not $GuardScript) { $GuardScript = Join-Path $ProjectRoot 'guard.ps1' }
if (-not $InstallScript) { $InstallScript = Join-Path $ProjectRoot 'install.ps1' }

function Write-InstallerLog {
  param(
    [ValidateSet('INFO', 'WARN', 'ERROR')]
    [string]$Level = 'INFO',
    [string]$Message
  )
  Write-Host ('[{0}] {1}' -f $Level, $Message)
}

function Test-IsAdministrative {
  return ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator
  )
}

function Quote-Argument {
  param([string]$Value)
  return '"' + $Value.Replace('"', '\"') + '"'
}

function Assert-SafeGuardHome {
  param([string]$Path)
  $full = [IO.Path]::GetFullPath($Path)
  $programDataFull = [IO.Path]::GetFullPath($ProgramDataRoot)
  $prefix = $programDataFull.TrimEnd('\') + '\'
  if (-not $full.StartsWith($prefix, [StringComparison]::OrdinalIgnoreCase)) {
    throw "GuardHome must be inside $ProgramDataRoot. Got: $full"
  }
  if ($full -eq $programDataFull) {
    throw "GuardHome cannot be the ProgramData installer root itself."
  }
  return $full
}

function Set-ProtectedDirectoryAcl {
  param([Parameter(Mandatory = $true)][string]$Path)
  $acl = New-Object System.Security.AccessControl.DirectorySecurity
  $acl.SetAccessRuleProtection($true, $false)
  $inheritance = (
    [System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor
    [System.Security.AccessControl.InheritanceFlags]::ObjectInherit
  )
  $propagation = [System.Security.AccessControl.PropagationFlags]::None
  foreach ($identity in @('NT AUTHORITY\SYSTEM', 'BUILTIN\Administrators')) {
    $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
      $identity,
      [System.Security.AccessControl.FileSystemRights]::FullControl,
      $inheritance,
      $propagation,
      [System.Security.AccessControl.AccessControlType]::Allow
    )
    [void]$acl.AddAccessRule($rule)
  }
  Set-Acl -LiteralPath $Path -AclObject $acl
}

function Copy-GuardPayload {
  param(
    [string]$SourceGuard,
    [string]$SourceInstall,
    [string]$Destination
  )
  if (-not (Test-Path -LiteralPath $SourceGuard -PathType Leaf)) { throw "guard.ps1 not found: $SourceGuard" }
  if (-not (Test-Path -LiteralPath $SourceInstall -PathType Leaf)) { throw "install.ps1 not found: $SourceInstall" }
  $adapter = Join-Path $ProjectRoot 'adapter.ts'
  $hashTool = Join-Path $ProjectRoot 'update-exe-hash.ts'
  $writer = Join-Path $ProjectRoot 'system-writer.ps1'
  $lib = Join-Path $ProjectRoot 'lib'
  $dict = Join-Path $ProjectRoot 'dict'
  foreach ($required in @($adapter, $hashTool, $writer, $lib, $dict)) {
    if (-not (Test-Path -LiteralPath $required)) { throw "Installer dependency not found: $required" }
  }

  if (-not (Test-Path -LiteralPath $Destination)) {
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
  }
  if (-not $NoAclHardening) {
    Set-ProtectedDirectoryAcl -Path $Destination
    Write-InstallerLog INFO "Protected directory ACL applied (no icacls/takeown): $Destination"
  } else {
    Write-InstallerLog WARN "ACL hardening skipped by request: $Destination"
  }

  $payload = Join-Path $Destination 'payload'
  $resolvedDestination = [IO.Path]::GetFullPath($Destination).TrimEnd('\')
  $resolvedPayload = [IO.Path]::GetFullPath($payload)
  $expectedPrefix = $resolvedDestination + '\'
  if (-not $resolvedPayload.StartsWith($expectedPrefix, [StringComparison]::OrdinalIgnoreCase) -or
      $resolvedPayload -eq $resolvedDestination) {
    throw "Refusing to replace payload outside guard destination: $resolvedPayload"
  }
  if (Test-Path -LiteralPath $resolvedPayload) {
    Remove-Item -LiteralPath $resolvedPayload -Recurse -Force
  }
  New-Item -ItemType Directory -Path $payload -Force | Out-Null
  Copy-Item -LiteralPath $SourceGuard -Destination (Join-Path $Destination 'guard.ps1') -Force
  Copy-Item -LiteralPath $SourceInstall -Destination (Join-Path $payload 'install.ps1') -Force
  Copy-Item -LiteralPath $adapter -Destination (Join-Path $payload 'adapter.ts') -Force
  Copy-Item -LiteralPath $hashTool -Destination (Join-Path $payload 'update-exe-hash.ts') -Force
  Copy-Item -LiteralPath $writer -Destination (Join-Path $payload 'system-writer.ps1') -Force
  Copy-Item -LiteralPath $lib -Destination (Join-Path $payload 'lib') -Recurse -Force
  Copy-Item -LiteralPath $dict -Destination (Join-Path $payload 'dict') -Recurse -Force

  $files = @(
    Get-ChildItem -LiteralPath $payload -Recurse -File |
      Sort-Object FullName
  )
  if ($files.Count -eq 0) { throw "No payload files copied." }
  $entries = @()
  foreach ($file in $files) {
    $relative = $file.FullName.Substring($Destination.TrimEnd('\').Length).TrimStart('\').Replace('\', '/')
    $entries += [pscustomobject]@{
      path = $relative
      sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
      bytes = $file.Length
    }
  }
  $manifest = [pscustomobject]@{
    schema = 1
    generatedUtc = [DateTime]::UtcNow.ToString('o')
    source = $ProjectRoot
    files = $entries
  }
  $manifestPath = Join-Path $Destination 'manifest.json'
  [IO.File]::WriteAllText(
    $manifestPath,
    ($manifest | ConvertTo-Json -Depth 6),
    (New-Object Text.UTF8Encoding($false))
  )
  Write-InstallerLog INFO "Staged $($entries.Count) payload files and wrote manifest: $manifestPath"
  return [pscustomobject]@{
    Guard = Join-Path $Destination 'guard.ps1'
    Install = Join-Path $payload 'install.ps1'
    Manifest = $manifestPath
    PayloadFiles = $entries.Count
  }
}

function New-GuardTaskDefinition {
  param(
    [string]$ProtectedGuard,
    [string]$ProtectedInstall,
    [int]$CooldownMinutes
  )
  $psExe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
  $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -WindowStyle Hidden -File {0} -InstallScript {1} -FailureCooldownMinutes {2}' -f `
    (Quote-Argument $ProtectedGuard),
    (Quote-Argument $ProtectedInstall),
    $CooldownMinutes
  $action = New-ScheduledTaskAction `
    -Execute $psExe `
    -Argument $arguments `
    -WorkingDirectory (Split-Path -Parent $ProtectedGuard)
  $trigger = New-ScheduledTaskTrigger -AtLogOn
  $principal = New-ScheduledTaskPrincipal `
    -UserId 'NT AUTHORITY\SYSTEM' `
    -LogonType ServiceAccount `
    -RunLevel Highest
  $settings = New-ScheduledTaskSettingsSet `
    -StartWhenAvailable `
    -MultipleInstances IgnoreNew `
    -ExecutionTimeLimit (New-TimeSpan -Minutes 30) `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries
  return [pscustomobject]@{
    Action = $action
    Trigger = $trigger
    Principal = $principal
    Settings = $settings
    Execute = $psExe
    Arguments = $arguments
    WorkingDirectory = (Split-Path -Parent $ProtectedGuard)
  }
}

$isAdmin = Test-IsAdministrative
if (-not $DryRun -and -not $isAdmin) {
  Write-InstallerLog INFO 'Administrator rights are required; requesting elevation.'
  $argParts = @(
    '-NoProfile',
    '-ExecutionPolicy', 'Bypass',
    '-File', (Quote-Argument $PSCommandPath),
    '-TaskName', (Quote-Argument $TaskName),
    '-GuardScript', (Quote-Argument $GuardScript),
    '-InstallScript', (Quote-Argument $InstallScript),
    '-GuardHome', (Quote-Argument $GuardHome),
    '-FailureCooldownMinutes', [string]$FailureCooldownMinutes
  )
  if ($Uninstall) { $argParts += '-Uninstall' }
  if ($RunNow) { $argParts += '-RunNow' }
  if ($NoAclHardening) { $argParts += '-NoAclHardening' }
  Start-Process -FilePath 'powershell.exe' -Verb RunAs -ArgumentList ($argParts -join ' ')
  exit 0
}

try {
  Write-InstallerLog INFO ("mode=" + $(if ($Uninstall) { 'Uninstall' } elseif ($DryRun) { 'DryRun' } else { 'Register' }))
  Write-InstallerLog INFO "TaskName=$TaskName"
  if (-not (Get-Command Register-ScheduledTask -ErrorAction SilentlyContinue)) {
    throw 'The ScheduledTasks PowerShell module is unavailable.'
  }

  if ($Uninstall) {
    $existing = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
    if (-not $existing) {
      Write-InstallerLog INFO "Task does not exist: $TaskName"
      exit 0
    }
    if ($DryRun) {
      Write-InstallerLog WARN "DryRun: Unregister-ScheduledTask -TaskName '$TaskName' -Confirm:`$false"
      exit 0
    }
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false
    Write-InstallerLog INFO "Removed task: $TaskName"
    Write-InstallerLog INFO "Staged guard files were preserved at $GuardHome for audit/reuse."
    exit 0
  }

  $safeGuardHome = Assert-SafeGuardHome -Path $GuardHome
  $guardTarget = Join-Path $safeGuardHome 'guard.ps1'
  $installTarget = Join-Path $safeGuardHome 'payload\install.ps1'

  if ($DryRun) {
    $taskDef = New-GuardTaskDefinition `
      -ProtectedGuard $guardTarget `
      -ProtectedInstall $installTarget `
      -CooldownMinutes $FailureCooldownMinutes
    $plan = [pscustomobject]@{
      taskName = $TaskName
      sourceGuard = $GuardScript
      sourceInstall = $InstallScript
      guardHome = $safeGuardHome
      protectedGuard = $guardTarget
      protectedInstall = $installTarget
      trigger = 'AtLogOn (any user)'
      principal = 'NT AUTHORITY\SYSTEM, ServiceAccount, RunLevel Highest'
      multipleInstances = 'IgnoreNew'
      executionTimeLimitMinutes = 30
      aclHardening = (-not $NoAclHardening)
      execute = $taskDef.Execute
      arguments = $taskDef.Arguments
      workingDirectory = $taskDef.WorkingDirectory
      triggerType = $taskDef.Trigger.CimClass.CimClassName
      principalUser = $taskDef.Principal.UserId
      principalLogonType = $taskDef.Principal.LogonType
      registerCommand = "Register-ScheduledTask -TaskName '$TaskName' -Action <guard action> -Trigger <AtLogOn> -Principal <SYSTEM> -Settings <IgnoreNew> -Force"
      guardDrillCommand = "powershell -NoProfile -ExecutionPolicy Bypass -File `"$GuardScript`" -DryRun"
      runNow = [bool]$RunNow
    }
    $plan | ConvertTo-Json -Depth 5
    exit 0
  }

  $existingTask = Get-ScheduledTask -TaskName $TaskName -ErrorAction SilentlyContinue
  if ($existingTask -and $existingTask.State -eq 'Running') {
    throw "Task '$TaskName' is already running; refusing to replace its protected payload."
  }

  $stage = Copy-GuardPayload `
    -SourceGuard $GuardScript `
    -SourceInstall $InstallScript `
    -Destination $safeGuardHome
  $taskDef = New-GuardTaskDefinition `
    -ProtectedGuard $stage.Guard `
    -ProtectedInstall $stage.Install `
    -CooldownMinutes $FailureCooldownMinutes
  Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $taskDef.Action `
    -Trigger $taskDef.Trigger `
    -Principal $taskDef.Principal `
    -Settings $taskDef.Settings `
    -Description 'Runs a protected Claude Desktop zh-CN patch check at user logon.' `
    -Force | Out-Null
  Write-InstallerLog INFO "Registered task: $TaskName"
  Write-InstallerLog INFO "Action: `"$($taskDef.Execute)`" $($taskDef.Arguments)"
  Write-InstallerLog INFO "Trigger: AtLogOn; Principal: NT AUTHORITY\SYSTEM"

  if ($RunNow) {
    Start-ScheduledTask -TaskName $TaskName
    Start-Sleep -Seconds 2
    $info = Get-ScheduledTaskInfo -TaskName $TaskName
    Write-InstallerLog INFO ("Started task now. LastRunTime=$($info.LastRunTime); LastTaskResult=$($info.LastTaskResult)")
  }
} catch {
  Write-InstallerLog ERROR $_.Exception.Message
  exit 1
}

exit 0
