<#
  AdminStorportTimes.ps1 - lists when the storage driver saw very slow / stuck I/O, per drive. Read-only.
  Run elevated:  pwsh -ExecutionPolicy Bypass -File C:\Users\tanel\HangMonitor\AdminStorportTimes.ps1
  Output: C:\Users\tanel\HangMonitor\logs\storport-times.txt
#>
[cultureinfo]::CurrentCulture = [cultureinfo]::InvariantCulture
$out = Join-Path $PSScriptRoot 'logs\storport-times.txt'
$ports = @{ '1' = 'C: WD SN750'; '2' = 'E: WD SN770'; '3' = 'D: Samsung T7 (USB)'; '5' = 'Bitdefender virtual disk' }

& {
  "Generated $(Get-Date)"
  $ev = Get-WinEvent -LogName 'Microsoft-Windows-Storage-Storport/Operational' -ErrorAction Stop |
        Where-Object { $_.Id -in 549, 554, 557 }
  $rows = $ev | ForEach-Object {
    $port = if ($_.Message -match 'Port = (\d+)') { $Matches[1] } else { '?' }
    [pscustomobject]@{ Time = $_.TimeCreated; Id = $_.Id; Drive = $ports[$port] ?? "port $port" }
  }
  "`n=== Count per drive and type (557 = I/O took >30 s, 554 = queue over threshold, 549 = error) ==="
  $rows | Group-Object Drive, Id | Sort-Object Name | ForEach-Object { "{0,-40} x{1}" -f $_.Name, $_.Count }
  "`n=== Days with stuck I/O (557) ==="
  $rows | Where-Object Id -eq 557 | Group-Object { $_.Time.ToString('yyyy-MM-dd') }, Drive | Sort-Object Name | ForEach-Object { "{0,-50} x{1}" -f $_.Name, $_.Count }
  "`n=== Individual episodes (events within 2 min grouped) ==="
  $last = $null; $start = $null; $n = 0; $kinds = @{}
  foreach ($r in ($rows | Sort-Object Time)) {
    if ($last -and ($r.Time - $last).TotalMinutes -gt 2) { "{0:yyyy-MM-dd HH:mm:ss} - {1:HH:mm:ss}  {2} events  {3}" -f $start, $last, $n, (($kinds.Keys | Sort-Object) -join ', '); $n = 0; $kinds = @{}; $start = $null }
    if (-not $start) { $start = $r.Time }
    $n++; $kinds["$($r.Drive)/$($r.Id)"] = 1; $last = $r.Time
  }
  if ($start) { "{0:yyyy-MM-dd HH:mm:ss} - {1:HH:mm:ss}  {2} events  {3}" -f $start, $last, $n, (($kinds.Keys | Sort-Object) -join ', ') }
  "`n=== Full text of newest 557 and 549 ==="
  $ev | Where-Object Id -eq 557 | Select-Object -First 1 | ForEach-Object { "[$($_.TimeCreated)]`n$($_.Message)`n" }
  $ev | Where-Object Id -eq 549 | Select-Object -First 1 | ForEach-Object { "[$($_.TimeCreated)]`n$($_.Message)`n" }
} *>&1 | Out-File -FilePath $out -Encoding utf8 -Width 300

"Written to $out"
