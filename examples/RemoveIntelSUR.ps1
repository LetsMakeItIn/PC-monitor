# EXAMPLE - written for one specific PC (its programs, folders and uninstall GUIDs). Read it and edit the lists before running; it changes the system.
<#
  RemoveIntelSUR.ps1 - removes "Intel(R) Computing Improvement Program" (Intel SUR / QUEENCREEK). Run elevated:
    pwsh -ExecutionPolicy Bypass -File .\examples\RemoveIntelSUR.ps1
  1. Stops and disables its services and processes (the uninstaller hangs while they run).
  2. Runs the MSI uninstall (max 10 min, verbose log in logs\intel-msi.log).
  Even if step 2 fails, the services stay disabled, so the program no longer runs.
  Output: logs\intel-remove.txt
#>
$logs = Join-Path $PSScriptRoot '..\logs'
Start-Transcript -Path (Join-Path $logs 'intel-remove.txt') -Force | Out-Null
try {
  if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    'NOT ELEVATED - run from a terminal opened with "Run as administrator".'; return
  }

  "=== 1. Stop and disable Intel SUR services ==="
  $svcs = Get-CimInstance Win32_Service | Where-Object PathName -match '\\Intel\\SUR\\'
  foreach ($s in $svcs) {
    sc.exe config "$($s.Name)" start= disabled | Out-Null
    Stop-Service -Name $s.Name -Force -ErrorAction SilentlyContinue
    "{0}: {1}" -f $s.Name, (Get-Service -Name $s.Name).Status
  }
  Get-CimInstance Win32_Process | Where-Object { $_.ExecutablePath -match '\\Intel\\SUR\\' } | ForEach-Object {
    Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; "killed $($_.Name) ($($_.ProcessId))"
  }
  Get-Process msiexec -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -ne 0 } | Stop-Process -Force -ErrorAction SilentlyContinue

  "`n=== 2. Uninstall ==="
  $guid = '{4F0C6FBD-5BAF-4668-B476-D9AC4437E903}'
  $p = Start-Process msiexec.exe -ArgumentList "/x $guid /qn /norestart /l*v `"$logs\intel-msi.log`"" -PassThru
  if (-not $p.WaitForExit(600000)) { $p | Stop-Process -Force; 'Uninstall still hanging after 10 min - stopped it. Services stay disabled.' }
  else { "msiexec exit code: $($p.ExitCode)  (0 = removed, 3010 = removed, restart needed, 1605 = was not installed)" }

  "`n=== Result ==="
  $left = Get-CimInstance Win32_Service | Where-Object PathName -match '\\Intel\\SUR\\'
  if ($left) { $left | ForEach-Object { "{0}: {1}, {2}" -f $_.Name, $_.State, $_.StartMode } } else { 'No Intel SUR services left.' }
}
finally {
  "Finished $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
  Stop-Transcript | Out-Null
}
