<#
  HangMonitor.ps1 - samples system health once per second and records freezes.

  Output (in .\logs):
    samples-YYYY-MM-DD.csv  one row per second
    events.log              one block per detected freeze (with context before/during)

  Freeze types detected:
    STALL     the monitor itself was delayed (sleep woke late or a loop iteration took >1.5s longer than planned)
    WRITE     appending the monitor's own log line took >500ms (log lives on C:, so this is a C: write stall)
    DISK(x)   a physical disk averaged >200ms per I/O over the last second
    TASKBAR   explorer's taskbar did not answer a window message in time
    FG        the foreground window did not answer / is flagged hung by Windows

  -UiOnly: skip the performance counters and only probe the taskbar / foreground window (plus STALL/WRITE).
  Used for the per-user instance when the main instance runs as SYSTEM, which has no desktop to probe.
#>
param(
  [string]$OutDir = (Join-Path $PSScriptRoot 'logs'),
  [int]$IntervalMs = 1000,
  [int]$ProbeTimeoutMs = 3000,
  [int]$SlowMs = 700,
  [switch]$UiOnly
)

if ($UiOnly -and -not $PSBoundParameters.ContainsKey('OutDir')) { $OutDir = Join-Path $env:ProgramData "HangMonitor\ui\$env:USERNAME" }
[cultureinfo]::CurrentCulture = [cultureinfo]::InvariantCulture
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$pidFile = Join-Path $OutDir 'monitor.pid'
if (Test-Path $pidFile) {
  $old = Get-Content $pidFile -ErrorAction SilentlyContinue
  if ($old -and (Get-Process -Id $old -ErrorAction SilentlyContinue | Where-Object ProcessName -match 'pwsh|powershell')) { Write-Host "Already running (PID $old)"; exit }
}
Set-Content $pidFile $PID
try { (Get-Process -Id $PID).PriorityClass = 'AboveNormal' } catch {}

Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;

public class PdhItem { public string Name; public double Value; }

public class PdhSet {
  [DllImport("pdh.dll", CharSet=CharSet.Unicode)] static extern uint PdhOpenQueryW(string src, IntPtr user, out IntPtr q);
  [DllImport("pdh.dll", CharSet=CharSet.Unicode)] static extern uint PdhAddEnglishCounterW(IntPtr q, string path, IntPtr user, out IntPtr c);
  [DllImport("pdh.dll")] static extern uint PdhCollectQueryData(IntPtr q);
  [DllImport("pdh.dll", CharSet=CharSet.Unicode)] static extern uint PdhGetFormattedCounterArrayW(IntPtr c, uint fmt, ref uint size, out uint count, IntPtr buf);

  IntPtr q;
  Dictionary<string, IntPtr> counters = new Dictionary<string, IntPtr>();

  public PdhSet() {
    uint r = PdhOpenQueryW(null, IntPtr.Zero, out q);
    if (r != 0) throw new Exception("PdhOpenQuery failed 0x" + r.ToString("X"));
  }
  public bool Add(string key, string path) {
    IntPtr c;
    if (PdhAddEnglishCounterW(q, path, IntPtr.Zero, out c) != 0) return false;
    counters[key] = c; return true;
  }
  public void Collect() { PdhCollectQueryData(q); }
  public List<PdhItem> Get(string key) {
    var res = new List<PdhItem>();
    IntPtr c;
    if (!counters.TryGetValue(key, out c)) return res;
    const uint FMT = 0x00000200 | 0x00008000; // DOUBLE | NOCAP100
    uint size = 0, count;
    if (PdhGetFormattedCounterArrayW(c, FMT, ref size, out count, IntPtr.Zero) != 0x800007D2) return res;
    IntPtr buf = Marshal.AllocHGlobal((int)size);
    try {
      if (PdhGetFormattedCounterArrayW(c, FMT, ref size, out count, buf) != 0) return res;
      int valOff = IntPtr.Size == 8 ? 16 : 8, stride = valOff + 8;
      for (int i = 0; i < count; i++) {
        IntPtr item = IntPtr.Add(buf, i * stride);
        int status = Marshal.ReadInt32(item, IntPtr.Size);
        if (status != 0 && status != 1) continue;
        res.Add(new PdhItem {
          Name = Marshal.PtrToStringUni(Marshal.ReadIntPtr(item)),
          Value = BitConverter.Int64BitsToDouble(Marshal.ReadInt64(item, valOff))
        });
      }
    } finally { Marshal.FreeHGlobal(buf); }
    return res;
  }
}

public class ProbeResult { public int Ms; public bool Ok; public uint Pid; }

public static class Ui {
  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll")] public static extern bool IsHungAppWindow(IntPtr h);
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindowW(string cls, string name);
  [DllImport("user32.dll")] static extern IntPtr SendMessageTimeoutW(IntPtr h, uint msg, IntPtr w, IntPtr l, uint flags, uint timeout, out IntPtr result);

  // Sends WM_NULL and measures how long the window's thread takes to answer.
  public static ProbeResult Probe(IntPtr h, uint timeoutMs) {
    var pr = new ProbeResult();
    if (h == IntPtr.Zero) { pr.Ms = -1; pr.Ok = true; return pr; }
    GetWindowThreadProcessId(h, out pr.Pid);
    IntPtr res;
    var sw = Stopwatch.StartNew();
    pr.Ok = SendMessageTimeoutW(h, 0, IntPtr.Zero, IntPtr.Zero, 0x0002 /*SMTO_ABORTIFHUNG*/, timeoutMs, out res) != IntPtr.Zero;
    pr.Ms = (int)sw.ElapsedMilliseconds;
    return pr;
  }
}
'@

$ncpu = [Environment]::ProcessorCount
$pdh = [PdhSet]::new()
$sysCounters = [ordered]@{
  cpu    = '\Processor(_Total)\% Processor Time'
  dpc    = '\Processor(_Total)\% DPC Time'
  irq    = '\Processor(_Total)\% Interrupt Time'
  pq     = '\System\Processor Queue Length'
  avail  = '\Memory\Available MBytes'
  commit = '\Memory\% Committed Bytes In Use'
  pages  = '\Memory\Pages/sec'
  preads = '\Memory\Page Reads/sec'
  dq     = '\PhysicalDisk(*)\Current Disk Queue Length'
  dlat   = '\PhysicalDisk(*)\Avg. Disk sec/Transfer'
  drd    = '\PhysicalDisk(*)\Avg. Disk sec/Read'
  dwr    = '\PhysicalDisk(*)\Avg. Disk sec/Write'
  gpu    = '\GPU Engine(*)\Utilization Percentage'
  netrx  = '\Network Interface(*)\Bytes Received/sec'
  nettx  = '\Network Interface(*)\Bytes Sent/sec'
  rt4    = '\TCPv4\Segments Retransmitted/sec'
  rt6    = '\TCPv6\Segments Retransmitted/sec'
}
$missing = @()
$procSet = 'none (UI only)'
if (-not $UiOnly) {
  foreach ($k in $sysCounters.Keys) { if (-not $pdh.Add($k, $sysCounters[$k])) { $missing += $sysCounters[$k] } }
  $procSet = 'Process V2'
  if (-not $pdh.Add('pcpu', '\Process V2(*)\% Processor Time')) { $procSet = 'Process'; [void]$pdh.Add('pcpu', '\Process(*)\% Processor Time') }
  [void]$pdh.Add('pio', "\$procSet(*)\IO Data Bytes/sec")
}

$eventsLog = Join-Path $OutDir 'events.log'
function Write-Event([string]$text) { [IO.File]::AppendAllText($eventsLog, $text + [Environment]::NewLine) }
Write-Event ("=== Monitor started {0:yyyy-MM-dd HH:mm:ss} PID {1} as {2} (process counters: {3}){4}" -f (Get-Date), $PID, [Environment]::UserName, $procSet, $(if ($missing) { "; missing: " + ($missing -join ', ') } else { '' }))

$header = 'Time,CPU%,DPC%,IRQ%,ProcQueue,AvailMB,Commit%,Pages/s,PageReads/s,Disks(queue/readMs/writeMs),WorstDiskMs,WorstDisk,GPU,SleepLagMs,LoopGapMs,PrevWriteMs,CollectMs,TaskbarMs,FgMs,FgHung,FgProc,TopCPU,TopIO,NetDownMbps,NetUpMbps,NetAdapter,TcpRetrans/s'
$pidNames = @{}
function Get-PName([uint32]$id) {
  if ($id -eq 0) { return '' }
  if (-not $pidNames.ContainsKey($id)) { $p = Get-Process -Id $id -ErrorAction SilentlyContinue; $pidNames[$id] = if ($p) { $p.ProcessName } else { "pid$id" } }
  $pidNames[$id]
}
function First([object]$list) { if ($list -and $list.Count) { $list[0].Value } else { [double]::NaN } }

$recent = [System.Collections.Generic.Queue[string]]::new()
$inEvent = $false; $evStart = $null; $evReasons = @{}; $evMax = @{}; $calm = 0
$sleepLag = 0; $writeMs = 0; $lastStart = $null; $probeMs = 0
$clock = [Diagnostics.Stopwatch]::StartNew()   # monotonic: time-sync clock corrections must not look like stalls
$pdh.Collect()
Start-Sleep -Milliseconds 500

while ($true) {
  try {
    $iter = [Diagnostics.Stopwatch]::StartNew()
    $now = Get-Date
    # how much later than planned this iteration started (covers stalls anywhere in the loop, not just in sleep);
    # time spent waiting on the window probes is excluded, since a busy app is reported separately as FG/TASKBAR
    $nowMs = $clock.ElapsedMilliseconds
    $loopGap = if ($null -ne $lastStart) { [math]::Max(0, [int]($nowMs - $lastStart - $IntervalMs - $probeMs)) } else { 0 }
    $lastStart = $nowMs
    $sw = [Diagnostics.Stopwatch]::StartNew(); $pdh.Collect(); $collectMs = $sw.ElapsedMilliseconds

    $disks = $pdh.Get('dq') | Where-Object Name -ne '_Total'
    $lat = @{}; foreach ($d in ($pdh.Get('dlat') | Where-Object Name -ne '_Total')) { $lat[$d.Name] = $d.Value * 1000 }
    $rd = @{};  foreach ($d in ($pdh.Get('drd')  | Where-Object Name -ne '_Total')) { $rd[$d.Name]  = $d.Value * 1000 }
    $wr = @{};  foreach ($d in ($pdh.Get('dwr')  | Where-Object Name -ne '_Total')) { $wr[$d.Name]  = $d.Value * 1000 }
    $short = { param($n) $n -replace '^\d+\s+(?=\S)', '' -replace '\s+', '' }
    $diskStr = ($disks | ForEach-Object { '{0}={1:F0}/{2:F1}/{3:F1}' -f (& $short $_.Name), $_.Value, $rd[$_.Name], $wr[$_.Name] }) -join ' '
    $worst = $lat.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1
    $worstDisk = if ($worst) { $worst.Value } else { 0 }
    $worstName = if ($worst) { & $short $worst.Name } else { '' }

    $gpuByEng = @{}
    foreach ($g in $pdh.Get('gpu')) { if ($g.Name -match 'engtype_(\w+)') { $gpuByEng[$Matches[1]] += $g.Value } }
    $gpuTop = $gpuByEng.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1
    $gpuStr = if ($gpuTop) { '{0}:{1:F0}' -f $gpuTop.Key, [math]::Min(100.0, [double]$gpuTop.Value) } else { '' }

    # network: the busiest adapter, not the sum (VPN traffic shows on both the VPN and the physical adapter)
    $net = @{}
    foreach ($n in $pdh.Get('netrx')) { $net[$n.Name] = @([double]$n.Value, 0.0) }
    foreach ($n in $pdh.Get('nettx')) { if ($net.ContainsKey($n.Name)) { $net[$n.Name][1] = [double]$n.Value } else { $net[$n.Name] = @(0.0, [double]$n.Value) } }
    $netTop = $net.GetEnumerator() | Sort-Object { $_.Value[0] + $_.Value[1] } -Descending | Select-Object -First 1
    $netDown = if ($netTop) { $netTop.Value[0] * 8 / 1e6 } else { [double]::NaN }
    $netUp   = if ($netTop) { $netTop.Value[1] * 8 / 1e6 } else { [double]::NaN }
    $netIf   = if ($netTop -and ($netTop.Value[0] + $netTop.Value[1]) -gt 0) { ($netTop.Key -replace '[,"]', ' ').Substring(0, [math]::Min(40, $netTop.Key.Length)).Trim() } else { '' }
    $retrans = [double](First ($pdh.Get('rt4'))) + $(if ($pdh.Get('rt6')) { [double](First ($pdh.Get('rt6'))) } else { 0 })

    $skip = '^(_Total|Idle)(:|$)'
    $topCpu = ($pdh.Get('pcpu') | Where-Object { $_.Name -notmatch $skip } | Sort-Object Value -Descending | Select-Object -First 4 | ForEach-Object { '{0}={1:F1}' -f $_.Name, ($_.Value / $ncpu) }) -join ' '
    $topIo  = ($pdh.Get('pio')  | Where-Object { $_.Name -notmatch $skip -and $_.Value -gt 1MB } | Sort-Object Value -Descending | Select-Object -First 3 | ForEach-Object { '{0}={1:F1}MB' -f $_.Name, ($_.Value / 1MB) }) -join ' '

    $tb = [Ui]::Probe([Ui]::FindWindowW('Shell_TrayWnd', $null), $ProbeTimeoutMs)
    $fgWnd = [Ui]::GetForegroundWindow()
    $fg = [Ui]::Probe($fgWnd, $ProbeTimeoutMs)
    $fgHung = if ($fgWnd -ne [IntPtr]::Zero) { [Ui]::IsHungAppWindow($fgWnd) } else { $false }
    $fgName = Get-PName $fg.Pid
    $probeMs = [math]::Max(0, $tb.Ms) + [math]::Max(0, $fg.Ms)

    $vals = @{}; foreach ($k in 'cpu','dpc','irq','pq','avail','commit','pages','preads') { $vals[$k] = First ($pdh.Get($k)) }
    $tbMs = if ($tb.Ok) { $tb.Ms } else { "NORESP($($tb.Ms))" }
    $fgMs = if ($fg.Ok) { $fg.Ms } else { "NORESP($($fg.Ms))" }
    $line = '{0:HH:mm:ss},{1:F0},{2:F1},{3:F1},{4:F0},{5:F0},{6:F0},{7:F0},{8:F0},{9},{10:F1},{11},{12},{13},{14},{15},{16},{17},{18},{19},{20},"{21}","{22}",{23:F2},{24:F2},"{25}",{26:F0}' -f `
      $now, $vals.cpu, $vals.dpc, $vals.irq, $vals.pq, $vals.avail, $vals.commit, $vals.pages, $vals.preads, $diskStr, $worstDisk, $worstName, $gpuStr, `
      $sleepLag, $loopGap, $writeMs, $collectMs, $tbMs, $fgMs, $fgHung, $fgName, $topCpu, $topIo, $netDown, $netUp, $netIf, $retrans

    $csv = Join-Path $OutDir ('samples-{0:yyyy-MM-dd}.csv' -f $now)
    $sw.Restart()
    if (-not (Test-Path $csv)) { [IO.File]::WriteAllText($csv, $header + [Environment]::NewLine) }
    [IO.File]::AppendAllText($csv, $line + [Environment]::NewLine)
    $writeMs = $sw.ElapsedMilliseconds

    # --- freeze detection ---
    $reasons = @()
    if ($sleepLag -gt 1000 -or $loopGap -gt 1500)    { $reasons += 'STALL' }
    if ($writeMs -gt 500)                            { $reasons += 'WRITE' }
    if ($worstDisk -gt 200)                          { $reasons += "DISK($worstName)" }
    if (-not $tb.Ok -or $tb.Ms -ge $SlowMs)          { $reasons += 'TASKBAR' }
    if (-not $fg.Ok -or $fg.Ms -ge $SlowMs -or $fgHung) { $reasons += "FG($fgName)" }
    if ($collectMs -gt 2000)                         { $reasons += 'PERFCOUNTERS' }

    if ($reasons) {
      if (-not $inEvent) {
        $inEvent = $true; $evStart = $now; $evReasons = @{}; $evMax = @{ lag = 0; tb = 0; fg = 0 }
        Write-Event ("`n### FREEZE BEGIN {0:yyyy-MM-dd HH:mm:ss}  [{1}]" -f $now, ($reasons -join ', '))
        Write-Event "  context (preceding seconds):"
        Write-Event "    $header"
        foreach ($r in $recent) { Write-Event "    $r" }
        Write-Event "  during:"
      }
      Write-Event "    $line"
      foreach ($r in $reasons) { $evReasons[$r] = 1 }
      $evMax.lag = [math]::Max($evMax.lag, [math]::Max($sleepLag, $loopGap)); $evMax.tb = [math]::Max($evMax.tb, $tb.Ms); $evMax.fg = [math]::Max($evMax.fg, $fg.Ms)
      $calm = 0
    } elseif ($inEvent) {
      $calm++
      Write-Event "    $line"
      if ($calm -ge 2) {
        Write-Event ("### FREEZE END   {0:HH:mm:ss}  duration ~{1:F0}s  types: {2}  max sleep-lag {3}ms, taskbar {4}ms, foreground {5}ms" -f `
          $now, ($now - $evStart).TotalSeconds, (($evReasons.Keys | Sort-Object) -join ', '), $evMax.lag, $evMax.tb, $evMax.fg)
        $inEvent = $false
      }
    }

    $recent.Enqueue($line); while ($recent.Count -gt 5) { [void]$recent.Dequeue() }
    if ($pidNames.Count -gt 5000) { $pidNames.Clear() }

    # Sleep for the rest of the interval and measure how late we wake up.
    $want = [math]::Max(200, $IntervalMs - $iter.ElapsedMilliseconds)
    $sw.Restart(); Start-Sleep -Milliseconds $want
    $sleepLag = [math]::Max(0, $sw.ElapsedMilliseconds - $want)
  } catch {
    Write-Event ("!! {0:HH:mm:ss} monitor error: {1}" -f (Get-Date), $_.Exception.Message)
    Start-Sleep -Seconds 1
  }
}
