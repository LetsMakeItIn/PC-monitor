<#
  BuildDashboard.ps1 - turns the monitor logs into Dashboard.html (a single local page, nothing is uploaded).
    pwsh -File C:\Users\tanel\HangMonitor\BuildDashboard.ps1          # rebuild
    pwsh -File C:\Users\tanel\HangMonitor\BuildDashboard.ps1 -Open    # rebuild and open in the browser
  Inputs:  logs\samples-*.csv, logs\events.log, C:\ProgramData\HangMonitor\ui\*\events.log (if present),
           changes.json (list of fixes we made), Windows event log (sleep/wake, shadow copies, sign-ins)
  Completed days are cached in logs\dashboard-cache so a rebuild only re-reads today's file.
#>
param([switch]$Open)
[cultureinfo]::CurrentCulture = [cultureinfo]::InvariantCulture
$ErrorActionPreference = 'Stop'
$root     = $PSScriptRoot
$logs     = Join-Path $root 'logs'
$cacheDir = Join-Path $logs 'dashboard-cache'
$template = Join-Path $root 'dashboard-template.html'
$outFile  = Join-Path $root 'Dashboard.html'
New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
$inv = [cultureinfo]::InvariantCulture
function Num([string]$s) { $d = 0.0; if ([double]::TryParse($s, [Globalization.NumberStyles]::Float, $inv, [ref]$d) -and -not [double]::IsNaN($d)) { $d } else { $null } }

# read a log while the monitor keeps appending to it (File.ReadLines would block the monitor's writes)
function Read-SharedLines([string]$path) {
  $r = [IO.StreamReader]::new([IO.FileStream]::new($path, 'Open', 'Read', 'ReadWrite'))
  try { $r.ReadToEnd() -split '\r?\n' } finally { $r.Dispose() }
}

# ---------- samples: per-minute aggregates + sleep/off gaps ----------
# minute row: [minuteOfDay, samples, cpuAvg, cpuMax, delayMaxMs, diskMaxMs, commitMax, downAvgMbps, upAvgMbps]
function Read-SampleFile([IO.FileInfo]$f) {
  $date = [datetime]::ParseExact($f.BaseName.Substring(8, 10), 'yyyy-MM-dd', $inv)
  $min = @{}; $first = $null; $last = $null; $gaps = [Collections.Generic.List[object]]::new(); $n = 0
  foreach ($line in (Read-SharedLines $f.FullName)) {
    if ($line.Length -lt 20 -or $line.StartsWith('Time')) { continue }
    $c = $line.Split(',')
    if ($c.Count -lt 23) { continue }
    $ts = [timespan]::Zero
    if (-not [timespan]::TryParseExact($c[0], 'hh\:mm\:ss', $inv, [ref]$ts)) { continue }
    $t = $date + $ts
    if ($last -and ($t - $last).TotalSeconds -gt 120) { $gaps.Add(@($last.ToString('s'), $t.ToString('s'))) }
    if (-not $first) { $first = $t }
    $last = $t; $n++
    $m = [int]$ts.TotalMinutes
    $cpu = Num $c[1]; $commit = Num $c[6]; $disk = Num $c[10]
    $delay = [math]::Max([math]::Max([double](Num $c[13]), [double](Num $c[14])), [double](Num $c[15]))
    $a = $min[$m]
    if (-not $a) { $a = [double[]]@($m, 0, 0, 0, 0, 0, 0, 0, 0, 0); $min[$m] = $a }
    $a[1]++
    if ($null -ne $cpu) { $a[2] += $cpu; $a[3] = [math]::Max($a[3], $cpu) }
    $a[4] = [math]::Max($a[4], $delay)
    if ($null -ne $disk) { $a[5] = [math]::Max($a[5], $disk) }
    if ($null -ne $commit) { $a[6] = [math]::Max($a[6], $commit) }
    # network columns (added 2026-11-05): download / upload Mbit/s of the busiest adapter
    if ($c.Count -ge 27) { $dn = Num $c[23]; $up = Num $c[24]; if ($null -ne $dn -and $null -ne $up) { $a[7] += $dn; $a[8] += $up; $a[9]++ } }
  }
  # minute row: [..., commitMax, downAvgMbps, upAvgMbps] (the last two are null before network logging started)
  $rows = foreach ($k in ($min.Keys | Sort-Object)) {
    $a = $min[$k]
    $dnAvg = if ($a[9]) { [math]::Round($a[7] / $a[9], 2) } else { $null }
    $upAvg = if ($a[9]) { [math]::Round($a[8] / $a[9], 2) } else { $null }
    , @([int]$a[0], [int]$a[1], [math]::Round($a[2] / [math]::Max(1, $a[1]), 1), [math]::Round($a[3]), [math]::Round($a[4]), [math]::Round($a[5], 1), [math]::Round($a[6]), $dnAvg, $upAvg)
  }
  [ordered]@{ date = $date.ToString('yyyy-MM-dd'); samples = $n; first = $first.ToString('s'); last = $last.ToString('s'); gaps = @($gaps); minutes = @($rows) }
}

$days = [Collections.Generic.List[object]]::new()
$files = Get-ChildItem $logs -Filter 'samples-????-??-??.csv' | Sort-Object Name
foreach ($f in $files) {
  $key = '{0}-{1}' -f $f.Length, $f.LastWriteTimeUtc.Ticks
  $cache = Join-Path $cacheDir ($f.BaseName + '.json')
  $d = $null
  if (Test-Path $cache) { $c = Get-Content $cache -Raw | ConvertFrom-Json -AsHashtable; if ($c.key -eq $key) { $d = $c.data } }
  if (-not $d) {
    Write-Host "Reading $($f.Name) ..."
    $d = Read-SampleFile $f
    if ($f.LastWriteTime.Date -lt (Get-Date).Date) { @{ key = $key; data = $d } | ConvertTo-Json -Depth 6 -Compress | Set-Content $cache -Encoding utf8 }
  }
  $days.Add($d)
}
# gaps between files (PC off / asleep across midnight)
$allGaps = [Collections.Generic.List[object]]::new()
for ($i = 0; $i -lt $days.Count; $i++) {
  foreach ($g in $days[$i].gaps) { $allGaps.Add(@($g[0], $g[1])) }
  if ($i -gt 0 -and $days[$i - 1].last -and $days[$i].first) {
    if (([datetime]$days[$i].first - [datetime]$days[$i - 1].last).TotalSeconds -gt 120) { $allGaps.Add(@($days[$i - 1].last, $days[$i].first)) }
  }
}
$rangeStart = if ($days.Count) { ([datetime]$days[0].first).AddDays(-1) } else { (Get-Date).AddDays(-7) }

# ---------- Windows event log: shadow copies, sign-ins, sleep ----------
$vss = @(Get-WinEvent -FilterHashtable @{ LogName = 'Application'; StartTime = $rangeStart } -ErrorAction SilentlyContinue |
  Where-Object { $_.ProviderName -match '^(VSS|Microsoft-Windows-SystemRestore)$' } | ForEach-Object TimeCreated)
$vss += @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'volsnap'; StartTime = $rangeStart } -ErrorAction SilentlyContinue | ForEach-Object TimeCreated)
$logons = [Collections.Generic.List[object]]::new()
Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Winlogon'; StartTime = $rangeStart } -ErrorAction SilentlyContinue | ForEach-Object {
  $x = [xml]$_.ToXml(); $sid = ($x.Event.EventData.Data | Where-Object Name -eq 'UserSid').'#text'
  $u = try { (New-Object Security.Principal.SecurityIdentifier $sid).Translate([Security.Principal.NTAccount]).Value -replace '^.*\\', '' } catch { '?' }
  $logons.Add([ordered]@{ t = $_.TimeCreated.ToString('s'); user = $u; what = $(if ($_.Id -eq 7001) { 'sign-in' } else { 'sign-out' }) })
}
# clock corrections (time sync) of 1 s or more: older monitor versions see them as a STALL
$clockSteps = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-General'; Id = 1; StartTime = $rangeStart } -ErrorAction SilentlyContinue | Where-Object {
  $d = ([xml]$_.ToXml()).Event.EventData.Data
  [math]::Abs(([datetime]($d | Where-Object Name -eq 'NewTime').'#text' - [datetime]($d | Where-Object Name -eq 'OldTime').'#text').TotalSeconds) -ge 1
} | ForEach-Object TimeCreated)
$powerOff = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 41; StartTime = $rangeStart } -ErrorAction SilentlyContinue | ForEach-Object { $_.TimeCreated.ToString('s') })

# ---------- freeze events ----------
function Parse-Row([string]$s) {
  $c = $s.Trim().Split(',')
  if ($c.Count -lt 23) { return $null }
  [pscustomobject]@{
    time = $c[0]; cpu = Num $c[1]; commit = Num $c[6]; disk = Num $c[10]; diskName = $c[11]
    lag = [math]::Max([double](Num $c[13]), [double](Num $c[14])); write = [double](Num $c[15])
    fg = $c[20]; topCpu = $c[21].Trim('"'); topIo = $c[22].Trim('"')
  }
}

$starts = [Collections.Generic.List[datetime]]::new()
$events = [Collections.Generic.List[object]]::new()
$eventFiles = @(Join-Path $logs 'events.log') + @(Get-ChildItem (Join-Path $env:ProgramData 'HangMonitor\ui') -Filter events.log -Recurse -ErrorAction SilentlyContinue | ForEach-Object FullName)
foreach ($ef in $eventFiles) {
  if (-not (Test-Path $ef)) { continue }
  $uiFile = $ef -ne (Join-Path $logs 'events.log')
  $uiUser = if ($uiFile) { Split-Path (Split-Path $ef) -Leaf } else { '' }
  $cur = $null
  foreach ($line in (Read-SharedLines $ef)) {
    if ($line -match '^=== Monitor started (\S+ \S+)') { if (-not $uiFile) { $starts.Add([datetime]$Matches[1]) }; continue }
    if ($line -match '^### FREEZE BEGIN (\S+ \S+)') { $cur = @{ start = [datetime]$Matches[1]; rows = [Collections.Generic.List[object]]::new(); during = $false }; continue }
    if (-not $cur) { continue }
    if ($line -match '^\s+during:') { $cur.during = $true; continue }
    if ($line -match '^\s{4}\d\d:\d\d:\d\d,') { $r = Parse-Row $line; if ($r) { $r | Add-Member during $cur.during; $cur.rows.Add($r) }; continue }
    if ($line -match '^### FREEZE END\s+(\S+)\s+duration ~(\d+)s\s+types: (.+?)\s+max sleep-lag (\d+)ms, taskbar (-?\d+)ms, foreground (-?\d+)ms') {
      $end = $cur.start.Date + [timespan]::Parse($Matches[1]); if ($end -lt $cur.start) { $end = $end.AddDays(1) }
      $types = $Matches[3] -split ',\s*'
      if ($uiFile) { $types = @($types | Where-Object { $_ -match '^(TASKBAR|FG)' }) }
      if ($types) {
        $events.Add([pscustomobject]@{ start = $cur.start; end = $end; dur = [int]$Matches[2]; types = $types; lag = [int]$Matches[4]
          tb = [int]$Matches[5]; fgMs = [int]$Matches[6]; rows = $cur.rows; user = $uiUser })
      }
      $cur = $null
    }
  }
}

$probeFix = [datetime]'2026-10-30 07:59:08'   # before this, slow window probes were also counted as STALL
$out = foreach ($e in ($events | Sort-Object start)) {
  $during = @($e.rows | Where-Object during)
  $all = @($e.rows)
  $hasStall = $e.types -contains 'STALL'; $hasWrite = $e.types -contains 'WRITE'
  $diskT = $e.types | Where-Object { $_ -match '^DISK\((.+)\)' } | Select-Object -First 1
  $uiT = @($e.types | Where-Object { $_ -match '^(TASKBAR|FG)' })
  if ($hasStall -and $e.start -lt $probeFix -and [math]::Max($e.tb, $e.fgMs) -ge 2900) { $hasStall = $false }
  $kind = if ($hasStall) { 'stall' } elseif ($hasWrite) { 'write' } elseif ($diskT) { 'disk' } elseif ($uiT) { 'ui' } else { 'other' }

  $cpuMax = ($during | Measure-Object cpu -Maximum).Maximum
  $commitMax = ($during | Measure-Object commit -Maximum).Maximum
  $writeMax = ($during | Measure-Object write -Maximum).Maximum
  $lagMax = [math]::Max([double]$e.lag, [double](($during | Measure-Object lag -Maximum).Maximum))
  $diskRow = $during | Sort-Object disk -Descending | Select-Object -First 1
  $worst = switch ($kind) {
    'stall' { $during | Sort-Object lag -Descending | Select-Object -First 1 }
    'write' { $during | Sort-Object write -Descending | Select-Object -First 1 }
    'disk'  { $diskRow }
    default { $during | Select-Object -First 1 }
  }
  $stuckMs = switch ($kind) { 'stall' { $lagMax } 'write' { $writeMax } 'disk' { [double]$diskRow.disk } 'ui' { [math]::Max($e.tb, $e.fgMs) } default { 0 } }

  # was the PC asleep/off right before? (the first minutes after waking are always rough)
  $afterWake = $false
  foreach ($g in $allGaps) { $ge = [datetime]$g[1]; if ($e.start -ge $ge.AddSeconds(-5) -and $e.start -le $ge.AddSeconds(180)) { $afterWake = $true; break } }
  if ($e.dur -gt 600 -or $lagMax -gt 60000) { $afterWake = $true }
  $afterStart = [bool]($starts | Where-Object { $e.start -ge $_ -and $e.start -le $_.AddSeconds(90) })
  $lock = [bool]($all | Where-Object { $_.fg -match '^(LockApp|LogonUI)$' })
  $vssNear = [bool]($vss | Where-Object { ($e.start - $_).TotalSeconds -ge -15 -and ($e.start - $_).TotalSeconds -le 90 })
  $clockNear = $kind -eq 'stall' -and [bool]($clockSteps | Where-Object { [math]::Abs(($e.start - $_).TotalSeconds) -le 10 })
  $logonNear = $logons | Where-Object { [math]::Abs(($e.start - [datetime]$_.t).TotalSeconds) -le 90 } | Select-Object -First 1
  $topProc = if ($worst -and $worst.topCpu) { ($worst.topCpu -split ' ')[0] -replace ':\d+=', ' ' } else { '' }
  $indexer = [bool]($during | Where-Object { $_.topIo -match 'SearchIndexer:\d+=(\d+)' -and [double]$Matches[1] -ge 50 })

  $harmless = $false
  $cause =
    if ($afterWake)                         { $harmless = $true; 'Waking from sleep / starting up' }
    elseif ($afterStart)                    { $harmless = $true; 'Monitor was just starting' }
    elseif ($clockNear)                     { $harmless = $true; 'Clock adjusted by time sync (not a real freeze)' }
    elseif ($kind -eq 'ui' -and $lock)      { $harmless = $true; 'Lock screen / switching accounts' }
    elseif ($vssNear)                       { 'Shadow copy (System Protection)' }
    elseif ($cpuMax -ge 90)                 { "Heavy CPU load (top: $(($topProc -split ' ')[0]))" }
    elseif ($logonNear)                     { "Account $($logonNear.what) ($($logonNear.user))" }
    elseif ($indexer)                       { 'Windows Search indexing' }
    elseif ($commitMax -ge 90)              { 'Memory nearly full' }
    elseif ($kind -eq 'disk')               { "Drive $($diskT -replace '^DISK\((.+)\)$','$1') slow to respond" }
    elseif ($kind -eq 'ui')                 { $(if ($uiT -contains 'TASKBAR') { 'Taskbar not responding' } else { "$($uiT[0] -replace '^FG\((.*)\)$','$1') not responding" }) }
    else                                    { 'No clear cause' }
  if ($kind -eq 'ui' -or $kind -eq 'other') { $harmless = $true }   # one app / the taskbar, not the whole PC

  [ordered]@{
    t = $e.start.ToString('s'); end = $e.end.ToString('s'); dur = $e.dur; kind = $kind; types = ($e.types -join ', ')
    harmless = $harmless; cause = $cause; cpuBusy = $cause.StartsWith('Heavy CPU'); stuckMs = [int]$stuckMs
    cpuMax = $(if ($null -ne $cpuMax) { [int]$cpuMax } else { $null }); commitMax = $(if ($null -ne $commitMax) { [int]$commitMax } else { $null })
    topCpu = $(if ($worst) { $worst.topCpu } else { '' }); topIo = $(if ($worst) { $worst.topIo } else { '' }); user = $e.user
  }
}

# ---------- status, changes, output ----------
$changesFile = Join-Path $root 'changes.json'
$changes = if (Test-Path $changesFile) { Get-Content $changesFile -Raw | ConvertFrom-Json } else { @() }
# what started at each sign-in / wake (LogonWatch.ps1), newest 40, plus the current startup items except Windows' own services
$logonDir = Join-Path $logs 'logon'
$startupRuns = @(Get-ChildItem $logonDir -Filter 'run-*.json' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 40 |
  ForEach-Object { try { Get-Content $_.FullName -Raw | ConvertFrom-Json } catch {} })
$startupItems = @()
$invFile = Join-Path $logonDir 'startup-items.json'
if (Test-Path $invFile) { $startupItems = @((Get-Content $invFile -Raw | ConvertFrom-Json).items | Where-Object kind -ne 'Windows service') }
# the SYSTEM instance's command line is hidden from normal users, so judge by how fresh the data is
$lastSample = if ($days.Count) { $days[-1].last } else { $null }
$data = [ordered]@{
  generated = (Get-Date).ToString('s')
  monitorRunning = [bool]($lastSample -and ((Get-Date) - [datetime]$lastSample).TotalSeconds -lt 180)
  lastSample = $lastSample
  days = @($days | ForEach-Object { [ordered]@{ date = $_.date; samples = $_.samples; first = $_.first; last = $_.last; minutes = $_.minutes } })
  gaps = @($allGaps)
  events = @($out)
  changes = @($changes)
  logons = @($logons)
  powerLoss = $powerOff
  startupRuns = $startupRuns
  startupItems = $startupItems
}
$json = ($data | ConvertTo-Json -Depth 8 -Compress) -replace '</', '<\/'
$html = (Get-Content $template -Raw).Replace('/*__DATA__*/null', $json)
[IO.File]::WriteAllText($outFile, $html, [Text.UTF8Encoding]::new($false))
Write-Host ("Dashboard written: {0}  ({1} days, {2} events, {3:N0} KB)" -f $outFile, $days.Count, @($out).Count, ((Get-Item $outFile).Length / 1KB))
if ($Open) { Start-Process $outFile }
