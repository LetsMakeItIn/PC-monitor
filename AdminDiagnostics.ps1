<#
  AdminDiagnostics.ps1 - read-only collection of storage/driver info that requires admin rights.
  Run from an elevated terminal:  pwsh -ExecutionPolicy Bypass -File C:\Users\tanel\HangMonitor\AdminDiagnostics.ps1
  Output: C:\Users\tanel\HangMonitor\logs\admin-report.txt
#>
[cultureinfo]::CurrentCulture = [cultureinfo]::InvariantCulture
$out = Join-Path $PSScriptRoot 'logs\admin-report.txt'
$since = (Get-Date).AddDays(-14)
function Section($t) { "`n==================== $t ====================" }

& {
  "Generated $(Get-Date)"

  Section 'Disk health / SMART counters'
  Get-PhysicalDisk | ForEach-Object {
    $d = $_
    "--- $($d.FriendlyName) (DeviceId $($d.DeviceId), firmware $($d.FirmwareVersion))"
    $d | Get-StorageReliabilityCounter | Format-List Temperature, TemperatureMax, Wear, ReadErrorsTotal, ReadErrorsUncorrected, WriteErrorsTotal, WriteErrorsUncorrected, ReadLatencyMax, WriteLatencyMax, FlushLatencyMax, PowerOnHours, StartStopCycleCount | Out-String
  }

  Section 'StorPort operational log (timeouts, resets, latency summaries) - last 14 days'
  $sp = Get-WinEvent -LogName 'Microsoft-Windows-Storage-Storport/Operational' -ErrorAction SilentlyContinue | Where-Object TimeCreated -gt $since
  "Events: $($sp.Count)"
  $sp | Group-Object Id | Sort-Object Count -Descending | ForEach-Object { "Id $($_.Name) x$($_.Count)  last $($_.Group[0].TimeCreated)  " + (($_.Group[0].Message -split "`n")[0]) }
  "--- Newest non-informational / timeout-type events (full) ---"
  $sp | Where-Object { $_.Level -le 3 -or $_.Id -in 500,501,502,503,504,505,549,551 } | Select-Object -First 15 | ForEach-Object { "[$($_.TimeCreated)] Id $($_.Id)`n$($_.Message)`n" }
  "--- Latest latency summary per device (Id 505), if present ---"
  $sp | Where-Object Id -eq 505 | Select-Object -First 6 | ForEach-Object { "[$($_.TimeCreated)]`n$($_.Message)`n" }

  Section 'Storage ClassPnP / Disk operational'
  foreach ($log in 'Microsoft-Windows-Storage-ClassPnP/Operational','Microsoft-Windows-Storage-Disk/Admin','Microsoft-Windows-StorageSpaces-Driver/Operational') {
    $e = Get-WinEvent -LogName $log -ErrorAction SilentlyContinue | Where-Object { $_.TimeCreated -gt $since -and $_.Level -le 3 }
    "$log : $($e.Count) warnings/errors"
    $e | Group-Object Id | ForEach-Object { "  Id $($_.Name) x$($_.Count) last $($_.Group[0].TimeCreated)  " + (($_.Group[0].Message -split "`n")[0]) }
  }

  Section 'Diagnostics-Performance (Windows-detected slowdowns) - last 14 days'
  Get-WinEvent -LogName 'Microsoft-Windows-Diagnostics-Performance/Operational' -ErrorAction SilentlyContinue | Where-Object TimeCreated -gt $since |
    Select-Object -First 40 | ForEach-Object { "[$($_.TimeCreated)] Id $($_.Id)  " + (($_.Message -split "`n" | Select-Object -First 4) -join ' | ') }

  Section 'Kernel-Power / WHEA / bugcheck (30 days)'
  Get-WinEvent -FilterHashtable @{LogName='System'; ProviderName='Microsoft-Windows-Kernel-Power','Microsoft-Windows-WHEA-Logger'; StartTime=(Get-Date).AddDays(-30)} -ErrorAction SilentlyContinue |
    Where-Object { $_.Level -le 3 -or $_.Id -eq 41 } | Select-Object -First 20 | ForEach-Object { "[$($_.TimeCreated)] $($_.ProviderName) $($_.Id): " + (($_.Message -split "`n")[0]) }
  "--- Kernel-Power 41 details (bugcheck code 0 = power loss/hard hang) ---"
  Get-WinEvent -FilterHashtable @{LogName='System'; Id=41; StartTime=(Get-Date).AddDays(-30)} -ErrorAction SilentlyContinue | ForEach-Object {
    $x = [xml]$_.ToXml(); $d = @{}; $x.Event.EventData.Data | ForEach-Object { $d[$_.Name] = $_.'#text' }
    "[$($_.TimeCreated)] BugcheckCode=$($d.BugcheckCode) PowerButtonTimestamp=$($d.PowerButtonTimestamp) SleepInProgress=$($d.SleepInProgress)"
  }
  "--- Minidumps ---"
  Get-ChildItem C:\Windows\Minidump -ErrorAction SilentlyContinue | Select-Object Name, LastWriteTime, Length | Format-Table -AutoSize | Out-String

  Section 'File system filter drivers (antivirus, cloud sync etc. sit here)'
  fltmc filters

  Section 'Volume shadow copies on C:'
  vssadmin list shadowstorage
  vssadmin list shadows /for=C: | Select-String 'Erstellungszeit|creation time|Shadow Copy ID|Schattenkopie-ID'

  Section 'NVMe power settings (APST / PCIe link power)'
  powercfg /qh SCHEME_CURRENT SUB_DISK
  powercfg /qh SCHEME_CURRENT SUB_PCIEXPRESS
} *>&1 | Out-File -FilePath $out -Encoding utf8 -Width 300

"Report written to $out"
