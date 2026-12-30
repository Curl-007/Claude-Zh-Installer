param([switch]$RunTask)

$ErrorActionPreference = 'Stop'
$guardHome = Join-Path $env:ProgramData 'ClaudeZhInstaller\guard'
$manifestPath = Join-Path $guardHome 'manifest.json'
$out = Join-Path (Split-Path -Parent $PSCommandPath) 'guard-verify-final.out.txt'
$lines = [System.Collections.Generic.List[string]]::new()

try {
  $manifest = Get-Content -LiteralPath $manifestPath -Raw | ConvertFrom-Json
  $bad = @()
  foreach ($entry in $manifest.files) {
    $path = Join-Path $guardHome ($entry.path -replace '/', '\')
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
      $bad += "missing:$($entry.path)"
      continue
    }
    $item = Get-Item -LiteralPath $path
    $hash = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
    if ($item.Length -ne [int64]$entry.bytes -or $hash -ne $entry.sha256) {
      $bad += "mismatch:$($entry.path)"
    }
  }
  $paths = @($manifest.files | ForEach-Object { $_.path })
  $lines.Add("manifest_ok=$($bad.Count -eq 0)")
  $lines.Add("payload_files=$($manifest.files.Count)")
  $lines.Add("hardcoded_in_payload=$($paths -contains 'payload/lib/hardcoded.ts')")
  $lines.Add("upstream_dict_in_payload=$($paths -contains 'payload/dict/upstream/frontend-hardcoded-zh-CN.json')")
  foreach ($p in @('payload/install.ps1','payload/adapter.ts','payload/lib/hardcoded.ts','payload/dict/upstream/frontend-hardcoded-zh-CN.json')) {
    $entry = $manifest.files | Where-Object { $_.path -eq $p } | Select-Object -First 1
    $lines.Add("$p=$($entry.sha256)")
  }
  if ($bad.Count) { $lines.Add("bad=$($bad -join ',')") }
}
catch {
  $lines.Add("manifest_error=$($_.Exception.Message)")
}

try {
  $task = Get-ScheduledTask -TaskName 'ClaudeZhInstallerGuard'
  if ($RunTask) {
    Start-ScheduledTask -TaskName 'ClaudeZhInstallerGuard'
    $deadline = [DateTime]::UtcNow.AddMinutes(2)
    do {
      Start-Sleep -Milliseconds 500
      $task = Get-ScheduledTask -TaskName 'ClaudeZhInstallerGuard'
    } while ($task.State -eq 'Running' -and [DateTime]::UtcNow -lt $deadline)
    $lines.Add("task_run_requested=True")
    $lines.Add("task_run_final_state=$($task.State)")
  }
  $info = Get-ScheduledTaskInfo -TaskName 'ClaudeZhInstallerGuard'
  $lines.Add("task_state=$($task.State)")
  $lines.Add("task_principal=$($task.Principal.UserId)")
  $lines.Add("task_runlevel=$($task.Principal.RunLevel)")
  $lines.Add("task_last_result=$($info.LastTaskResult)")
  $lines.Add("task_last_run=$($info.LastRunTime.ToString('o'))")
}
catch {
  $lines.Add("task_error=$($_.Exception.Message)")
}

[IO.File]::WriteAllLines($out, $lines, [Text.UTF8Encoding]::new($false))
Get-Content -LiteralPath $out
