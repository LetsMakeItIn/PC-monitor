<#
  InstallMonitor.ps1 - keeps HangMonitor running all the time, whichever account is in use. Run elevated:
    pwsh -ExecutionPolicy Bypass -File .\InstallMonitor.ps1           # install / update
    pwsh -ExecutionPolicy Bypass -File .\InstallMonitor.ps1 -Remove   # uninstall

  Creates four scheduled tasks:
    HangMonitor-System  at boot, as SYSTEM: performance counters + STALL/WRITE/DISK, logs to .\logs
    HangMonitor-UI      at sign-in of any user, as that user: taskbar/foreground probes only,
                        logs to C:\ProgramData\HangMonitor\ui\<user>
    HangMonitor-Logon   at sign-in of any user and after waking from sleep, as SYSTEM: LogonWatch.ps1 records for 5 minutes
                        what starts and how busy the PC is, logs to .\logs\logon
    HangMonitor-Dashboard  every hour, as the user who runs this script (not SYSTEM, since BuildDashboard.ps1 sits in a
                        user-writable folder): rebuilds Dashboard.html
  The scripts are copied to C:\Program Files\HangMonitor (only admins can change them, since SYSTEM runs them).
  After editing HangMonitor.ps1 or LogonWatch.ps1, run this again to pick up the change.
#>
param([switch]$Remove)
$ErrorActionPreference = 'Stop'
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
  'Please run this from a terminal opened with "Run as administrator".'; exit 1
}

$src     = Join-Path $PSScriptRoot 'HangMonitor.ps1'
$binDir  = Join-Path $env:ProgramFiles 'HangMonitor'
$bin     = Join-Path $binDir 'HangMonitor.ps1'
$sysLogs = Join-Path $PSScriptRoot 'logs'
$uiRoot  = Join-Path $env:ProgramData 'HangMonitor\ui'
$pwsh    = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'

# stop every running monitor instance (user-started, SYSTEM and UI ones)
function Stop-Monitors {
  Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" | Where-Object CommandLine -match 'HangMonitor\.ps1' |
    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue; "Stopped monitor PID $($_.ProcessId)" }
}

foreach ($t in 'HangMonitor-System', 'HangMonitor-UI', 'HangMonitor-Logon', 'HangMonitor-Dashboard') {
  if (Get-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue) { Stop-ScheduledTask -TaskName $t -ErrorAction SilentlyContinue; Unregister-ScheduledTask -TaskName $t -Confirm:$false; "Removed task $t" }
}
Stop-Monitors
if ($Remove) { Remove-Item $binDir -Recurse -Force -ErrorAction SilentlyContinue; 'Uninstalled (logs were kept).'; exit }

New-Item -ItemType Directory -Force -Path $binDir, $uiRoot | Out-Null
Copy-Item $src $bin -Force
Copy-Item (Join-Path $PSScriptRoot 'LogonWatch.ps1'), (Join-Path $PSScriptRoot 'SearchIndex.ps1') $binDir -Force
$cfgSrc = Join-Path $PSScriptRoot 'config.psd1'
if (Test-Path $cfgSrc) { Copy-Item $cfgSrc $binDir -Force }   # SearchIndex.ps1 reads it from there
# every user may write their own UI log folder (Users group = S-1-5-32-545)
icacls $uiRoot /grant '*S-1-5-32-545:(OI)(CI)M' | Out-Null

$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) `
  -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -Priority 4

$sysArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$bin`" -OutDir `"$sysLogs`""
Register-ScheduledTask -TaskName 'HangMonitor-System' -Settings $settings `
  -Action (New-ScheduledTaskAction -Execute $pwsh -Argument $sysArgs) `
  -Trigger (New-ScheduledTaskTrigger -AtStartup) `
  -Principal (New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest) | Out-Null

$settings.MultipleInstances = 'Parallel'   # one UI instance per signed-in user
$uiArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$bin`" -UiOnly"
Register-ScheduledTask -TaskName 'HangMonitor-UI' -Settings $settings `
  -Action (New-ScheduledTaskAction -Execute $pwsh -Argument $uiArgs) `
  -Trigger (New-ScheduledTaskTrigger -AtLogOn) `
  -Principal (New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Limited) | Out-Null

# sign-in of any user, or waking from sleep (Power-Troubleshooter event 1); a trigger while it already runs is skipped
$wake = New-CimInstance -CimClass (Get-CimClass -Namespace Root/Microsoft/Windows/TaskScheduler -ClassName MSFT_TaskEventTrigger) -ClientOnly
$wake.Enabled = $true
$wake.Subscription = '<QueryList><Query Id="0" Path="System"><Select Path="System">*[System[Provider[@Name=''Microsoft-Windows-Power-Troubleshooter''] and EventID=1]]</Select></Query></QueryList>'
$logonSettings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 15) -MultipleInstances IgnoreNew `
  -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Priority 6
$logonArgs = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$(Join-Path $binDir 'LogonWatch.ps1')`" -OutDir `"$(Join-Path $sysLogs 'logon')`""
Register-ScheduledTask -TaskName 'HangMonitor-Logon' -Settings $logonSettings `
  -Action (New-ScheduledTaskAction -Execute $pwsh -Argument $logonArgs) `
  -Trigger @((New-ScheduledTaskTrigger -AtLogOn), $wake) `
  -Principal (New-ScheduledTaskPrincipal -UserId 'S-1-5-18' -LogonType ServiceAccount -RunLevel Highest) | Out-Null

# hourly dashboard rebuild; conhost --headless keeps a console window from flashing up every hour
$dashArgs = "--headless `"$pwsh`" -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'BuildDashboard.ps1')`""
$dashSettings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -MultipleInstances IgnoreNew `
  -StartWhenAvailable -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -Priority 7
Register-ScheduledTask -TaskName 'HangMonitor-Dashboard' -Settings $dashSettings `
  -Action (New-ScheduledTaskAction -Execute 'conhost.exe' -Argument $dashArgs -WorkingDirectory $PSScriptRoot) `
  -Trigger (New-ScheduledTaskTrigger -Once -At (Get-Date).Date.AddHours((Get-Date).Hour + 1) -RepetitionInterval (New-TimeSpan -Hours 1)) `
  -Principal (New-ScheduledTaskPrincipal -UserId ([Security.Principal.WindowsIdentity]::GetCurrent().Name) -LogonType Interactive -RunLevel Limited) | Out-Null

Start-ScheduledTask -TaskName 'HangMonitor-System'
Start-ScheduledTask -TaskName 'HangMonitor-Dashboard'
# removing the old task stopped the UI monitor of everyone signed in; start it again for them now
Start-ScheduledTask -TaskName 'HangMonitor-UI'
Start-Sleep -Seconds 5
Get-ScheduledTask -TaskName 'HangMonitor-*' | Select-Object TaskName, State | Format-Table -AutoSize | Out-String
Get-CimInstance Win32_Process -Filter "Name='pwsh.exe'" | Where-Object CommandLine -match 'HangMonitor\.ps1' |
  ForEach-Object { "Running: PID $($_.ProcessId)  $(($_.CommandLine -split '-File')[1])" }
'Done. The UI part is running for everyone signed in, and starts automatically at each sign-in.'
