<#
  LogonWatch.ps1 - records what starts when someone signs in to the PC or wakes it from sleep.
  Runs as SYSTEM from the HangMonitor-Logon task (installed by InstallMonitor.ps1), so it sees every process,
  service and user. For a test, run it by hand in an elevated terminal.

  For -Minutes after the trigger it samples all processes every -EverySec seconds (CPU time, disk I/O) and writes to -OutDir:
    run-<yyyyMMdd-HHmmss>.json   one per sign-in/wake: who, CPU/disk per program, how long until the PC calmed down,
                                 startup items added/removed since the previous run, boot timing from Windows
    startup-items.json           current startup programs (Run keys, Startup folders), sign-in/boot tasks, auto-start services
    logon.log                    a short text summary per run
#>
param(
  [string]$OutDir = (Join-Path $PSScriptRoot 'logs\logon'),
  [double]$Minutes = 5,
  [int]$EverySec = 5
)
[cultureinfo]::CurrentCulture = [cultureinfo]::InvariantCulture
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$t0 = Get-Date
$cores = [Environment]::ProcessorCount

# ---------- who and why ----------
$account = ''
for ($i = 0; $i -lt 15 -and -not $account; $i++) { $account = (Get-CimInstance Win32_ComputerSystem).UserName; if (-not $account) { Start-Sleep 2 } }
$user = if ($account) { ($account -split '\\')[-1] } else { '' }
$sid = try { (New-Object Security.Principal.NTAccount $account).Translate([Security.Principal.SecurityIdentifier]).Value } catch { '' }
$profilePath = if ($sid) { (Get-CimInstance Win32_UserProfile -Filter "SID='$sid'").LocalPath } else { '' }
$woke = Get-WinEvent -FilterHashtable @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Power-Troubleshooter'; Id = 1; StartTime = $t0.AddMinutes(-2) } -MaxEvents 1 -ErrorAction SilentlyContinue
$reason = if ($woke) { 'wake' } else { 'sign-in' }
$bootTime = (Get-CimInstance Win32_OperatingSystem).LastBootUpTime

# Windows Search once re-added a folder that had been excluded from the index; put the exclusions back right away if that happens again
$searchFix = @(try { & (Join-Path $PSScriptRoot 'SearchIndex.ps1') -Guard -LogsDir (Split-Path $OutDir) } catch { "search check failed: $($_.Exception.Message)" })

# ---------- sample processes ----------
function Get-Snapshot {
  $h = @{}
  foreach ($p in Get-CimInstance Win32_Process -Property ProcessId, Name, ExecutablePath, CreationDate, KernelModeTime, UserModeTime, ReadTransferCount, WriteTransferCount) {
    if ($p.ProcessId -eq 0) { continue }   # System Idle Process
    $h["$($p.ProcessId)|$($p.CreationDate.Ticks)"] = $p
  }
  $h
}
$progs = @{}      # program name -> totals
$series = [Collections.Generic.List[object]]::new()   # [secondsSinceStart, cpuPct, diskMBps]
$prev = Get-Snapshot
$clock = [Diagnostics.Stopwatch]::StartNew(); $lastMs = 0
$startedCutoff = $t0.AddSeconds(-15)
while ($clock.Elapsed.TotalMinutes -lt $Minutes) {
  Start-Sleep -Seconds $EverySec
  $cur = Get-Snapshot
  $nowMs = $clock.ElapsedMilliseconds; $spanSec = ($nowMs - $lastMs) / 1000; $lastMs = $nowMs
  $cpuSum = 0.0; $ioSum = 0.0
  foreach ($k in $cur.Keys) {
    $p = $cur[$k]; $o = $prev[$k]
    $cpu = [double]$p.KernelModeTime + $p.UserModeTime; $io = [double]$p.ReadTransferCount + $p.WriteTransferCount
    if ($o) { $cpu -= [double]$o.KernelModeTime + $o.UserModeTime; $io -= [double]$o.ReadTransferCount + $o.WriteTransferCount }
    elseif ($p.CreationDate -lt $startedCutoff) { continue }   # existed before, but was missed by the previous snapshot
    $cpu = [math]::Max(0, $cpu); $io = [math]::Max(0, $io)
    $cpuSum += $cpu; $ioSum += $io
    $name = $p.Name -replace '\.exe$', ''
    $g = $progs[$name]
    if (-not $g) { $g = @{ name = $name; path = ''; cpu = 0.0; io = 0.0; procs = @{}; started = 0 }; $progs[$name] = $g }
    if (-not $g.path -and $p.ExecutablePath) { $g.path = $p.ExecutablePath }
    $g.cpu += $cpu; $g.io += $io
    if (-not $g.procs.ContainsKey($k)) { $g.procs[$k] = 1; if ($p.CreationDate -ge $startedCutoff) { $g.started++ } }
  }
  $series.Add(@([int]($nowMs / 1000), [math]::Round($cpuSum / ($spanSec * 1e7 * $cores) * 100, 1), [math]::Round($ioSum / 1MB / $spanSec, 1)))
  $prev = $cur
}

$calmAfter = 0   # seconds until CPU stayed below 50% for the rest of the window
foreach ($s in $series) { if ($s[1] -ge 50) { $calmAfter = $s[0] } }
$top = @($progs.Values | Where-Object { $_.cpu -gt 0 -or $_.io -gt 0 } |
  Sort-Object { $_.cpu / 1e7 + $_.io / 50MB } -Descending | Select-Object -First 30 | ForEach-Object {
    [ordered]@{ name = $_.name; cpuSec = [math]::Round($_.cpu / 1e7, 1); diskMB = [math]::Round($_.io / 1MB); procs = $_.procs.Count; started = $_.started; path = $_.path }
  })

# ---------- startup items ----------
function Test-Approved($key, $name) {
  $v = (Get-ItemProperty -LiteralPath $key -ErrorAction SilentlyContinue).$name
  if ($v -is [byte[]]) { ($v[0] % 2) -eq 0 } else { $true }   # first byte odd = turned off in Task Manager
}
$items = [Collections.Generic.List[object]]::new()
$approvedHklm = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved'
$approvedHkcu = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved"
$runKeys = @(
  @{ where = 'all users'; key = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; approved = "$approvedHklm\Run" }
  @{ where = 'all users'; key = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; approved = "$approvedHklm\Run32" }
)
if ($sid) { $runKeys += @{ where = $user; key = "Registry::HKEY_USERS\$sid\Software\Microsoft\Windows\CurrentVersion\Run"; approved = "$approvedHkcu\Run" } }
foreach ($r in $runKeys) {
  $vals = Get-ItemProperty -LiteralPath $r.key -ErrorAction SilentlyContinue
  if (-not $vals) { continue }
  foreach ($prop in $vals.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' -and "$($_.Value)".Trim() }) {
    $items.Add([ordered]@{ kind = 'Startup program'; where = $r.where; name = $prop.Name; cmd = [string]$prop.Value; enabled = (Test-Approved $r.approved $prop.Name) })
  }
}
$folders = @(@{ where = 'all users'; dir = "$env:ProgramData\Microsoft\Windows\Start Menu\Programs\StartUp"; approved = "$approvedHklm\StartupFolder" })
if ($profilePath) { $folders += @{ where = $user; dir = "$profilePath\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup"; approved = "$approvedHkcu\StartupFolder" } }
foreach ($f in $folders) {
  Get-ChildItem -LiteralPath $f.dir -File -ErrorAction SilentlyContinue | Where-Object Name -ne 'desktop.ini' | ForEach-Object {
    $items.Add([ordered]@{ kind = 'Startup program'; where = $f.where; name = $_.BaseName; cmd = $_.FullName; enabled = (Test-Approved $f.approved $_.Name) })
  }
}
Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.State -ne 'Disabled' -and $_.TaskPath -notmatch '^\\Microsoft\\' } | ForEach-Object {
  $trig = @($_.Triggers | ForEach-Object { $_.CimClass.CimClassName } | Where-Object { $_ -match 'Logon|Boot' })
  if ($trig) {
    $items.Add([ordered]@{ kind = 'Task'; where = $(if ($trig -match 'Boot') { 'at boot' } else { 'at sign-in' }); name = ($_.TaskPath + $_.TaskName).TrimStart('\')
      cmd = (@($_.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)".Trim() }) -join '; '); enabled = $true })
  }
}
Get-CimInstance Win32_Service -Filter "StartMode='Auto'" -Property Name, DisplayName, PathName, DelayedAutoStart | ForEach-Object {
  $windows = $_.PathName -match '^"?[A-Za-z]:\\WINDOWS\\' -and $_.PathName -notmatch '\\WINDOWS\\(Temp|Installer)\\'
  $items.Add([ordered]@{ kind = $(if ($windows) { 'Windows service' } else { 'Service' }); where = $(if ($_.DelayedAutoStart) { 'delayed' } else { 'at boot' })
    name = $_.DisplayName; cmd = $_.PathName; enabled = $true })
}

$invFile = Join-Path $OutDir 'startup-items.json'
$old = if (Test-Path $invFile) { @((Get-Content $invFile -Raw | ConvertFrom-Json).items) } else { @() }
function Key($x) { "$($x.kind)|$($x.where)|$($x.name)" }
$oldKeys = @{}; foreach ($x in $old) { $oldKeys[(Key $x)] = $x }
$newKeys = @{}; foreach ($x in $items) { $newKeys[(Key $x)] = $x }
$changes = [Collections.Generic.List[object]]::new()
if ($old.Count) {
  foreach ($k in $newKeys.Keys) {
    $x = $newKeys[$k]
    if (-not $oldKeys.ContainsKey($k)) { $changes.Add([ordered]@{ what = 'added'; kind = $x.kind; where = $x.where; name = $x.name; cmd = $x.cmd }) }
    elseif ([bool]$oldKeys[$k].enabled -ne [bool]$x.enabled) { $changes.Add([ordered]@{ what = $(if ($x.enabled) { 'turned on' } else { 'turned off' }); kind = $x.kind; where = $x.where; name = $x.name; cmd = $x.cmd }) }
  }
  foreach ($k in $oldKeys.Keys) { if (-not $newKeys.ContainsKey($k)) { $x = $oldKeys[$k]; $changes.Add([ordered]@{ what = 'removed'; kind = $x.kind; where = $x.where; name = $x.name; cmd = $x.cmd }) } }
}
# per-user Run keys and Startup folders are only listed for the user who signed in; keep the other users' entries
$keep = @($old | Where-Object { $_.kind -eq 'Startup program' -and $_.where -ne 'all users' -and $_.where -ne $user })
$changes = @($changes | Where-Object { -not ($_.what -eq 'removed' -and $_.kind -eq 'Startup program' -and $_.where -ne 'all users' -and $_.where -ne $user) })
[ordered]@{ updated = (Get-Date).ToString('s'); items = @($items) + $keep } | ConvertTo-Json -Depth 4 | Set-Content $invFile -Encoding utf8

# ---------- boot timing from Windows (Diagnostics-Performance, written a few minutes after each boot) ----------
$lastRun = Get-ChildItem $OutDir -Filter 'run-*.json' | Sort-Object Name | Select-Object -Last 1
$since = if ($lastRun) { $lastRun.LastWriteTime } else { $t0.AddDays(-14) }
$boot = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-Diagnostics-Performance/Operational'; Id = 100..110; StartTime = $since } -ErrorAction SilentlyContinue |
  Sort-Object TimeCreated | ForEach-Object {
    $d = @{}; foreach ($n in ([xml]$_.ToXml()).Event.EventData.Data) { $d[$n.Name] = $n.'#text' }
    if ($_.Id -eq 100) { [ordered]@{ t = $_.TimeCreated.ToString('s'); what = 'boot'; totalSec = [math]::Round([double]$d.BootTime / 1000, 1); untilDesktopSec = [math]::Round([double]$d.MainPathBootTime / 1000, 1); afterDesktopSec = [math]::Round([double]$d.BootPostBootTime / 1000, 1) } }
    else { [ordered]@{ t = $_.TimeCreated.ToString('s'); what = 'slowed boot'; name = $(if ($d.FriendlyName) { $d.FriendlyName } else { $d.Name }); file = $d.Name; extraSec = [math]::Round([double]$d.DegradationTime / 1000, 1) } }
  })

# ---------- write ----------
$run = [ordered]@{
  t = $t0.ToString('s'); reason = $reason; user = $user; minutesSinceBoot = [int]($t0 - $bootTime).TotalMinutes; cores = $cores
  calmAfterSec = $calmAfter; cpuAvg = [math]::Round(($series | ForEach-Object { $_[1] } | Measure-Object -Average).Average, 1)
  cpuPeak = ($series | ForEach-Object { $_[1] } | Measure-Object -Maximum).Maximum
  diskMB = [int](($series | ForEach-Object { $_[2] * $EverySec } | Measure-Object -Sum).Sum)
  series = @($series); top = $top; changes = @($changes); boot = $boot; searchFix = $searchFix
}
$run | ConvertTo-Json -Depth 5 -Compress | Set-Content (Join-Path $OutDir ("run-{0:yyyyMMdd-HHmmss}.json" -f $t0)) -Encoding utf8

$lines = @("=== {0:yyyy-MM-dd HH:mm:ss} {1}, user {2}, {3} min after boot: busy for {4} s, CPU avg {5}% / peak {6}%, disk {7} MB" -f $t0, $reason, $user, $run.minutesSinceBoot, $calmAfter, $run.cpuAvg, $run.cpuPeak, $run.diskMB)
$lines += '  top: ' + (($top | Select-Object -First 6 | ForEach-Object { "$($_.name) $($_.cpuSec)s/$($_.diskMB)MB" }) -join ', ')
foreach ($s in $searchFix) { $lines += "  Windows Search: $s" }
foreach ($c in $changes) { $lines +="  startup item $($c.what): [$($c.kind), $($c.where)] $($c.name)" }
foreach ($b in $boot) { $lines += $(if ($b.what -eq 'boot') { "  boot $($b.t): $($b.totalSec) s total, desktop after $($b.untilDesktopSec) s" } else { "  boot slowed by $($b.name): +$($b.extraSec) s" }) }
Add-Content (Join-Path $OutDir 'logon.log') $lines
