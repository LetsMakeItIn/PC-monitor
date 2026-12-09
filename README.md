# PC-monitor

PowerShell scripts that find out why a Windows PC freezes or feels slow, and a local dashboard that shows what they recorded. Nothing is uploaded anywhere. The dashboard is a single static HTML file.

Built on Windows 11 with PowerShell 7. The monitor, dashboard and diagnostics work on any PC. Per-PC values live in one optional [config file](#configuration), and one-off cleanup scripts from the original machine are kept in [`examples/`](examples/).

## Quick start

```powershell
git clone https://github.com/LetsMakeItIn/PC-monitor.git
cd PC-monitor

# optional: per-PC settings and your own change log
Copy-Item config.example.psd1 config.psd1
Copy-Item changes.example.json changes.json

# elevated PowerShell 7 terminal: install the monitor as scheduled tasks
pwsh -ExecutionPolicy Bypass -File .\InstallMonitor.ps1
```

Let it record for a day or two, then open `Dashboard.html` (rebuilt every hour), or run `pwsh -File .\BuildDashboard.ps1 -Open`.

## Screenshots

The dashboard (`Dashboard.html`) is one local page with no server.

**Overview: did each fix reduce the freezes?**

![Dashboard overview with freeze rate and a bar per fix](docs/screenshots/01-overview.png)

**Freezes per day**, split into PC stuck, writes held and drive slow:

![Bar chart of freezes per day](docs/screenshots/02-freezes-per-day.png)

**One day in detail**: CPU, timing and network charts, plus each freeze with its likely cause and the busiest programs at that moment:

![CPU, timing and network charts for one day with a table of freeze events](docs/screenshots/03-one-day-detail.png)

## How it works

```
HangMonitor.ps1  ──▶ logs\samples-YYYY-MM-DD.csv   (one row per second)
                 ──▶ logs\events.log               (one block per detected freeze)
LogonWatch.ps1   ──▶ logs\logon\run-*.json         (what starts at sign-in / wake)
                          │
BuildDashboard.ps1 ◀──────┴── + changes.json + Windows event log
        └──▶ Dashboard.html   (built from dashboard-template.html)
```

`logs/` and `Dashboard.html` are generated and git-ignored.

## Monitoring scripts

| Script | What it does |
|---|---|
| `HangMonitor.ps1` | Samples system health every second and records freezes. Detects `STALL` (monitor delayed), `WRITE` (log write over 500 ms), `DISK` (a disk averaging over 200 ms per I/O), `TASKBAR` (taskbar not responding) and `FG` (foreground window hung). `-UiOnly` runs only the taskbar and foreground probes. |
| `LogonWatch.ps1` | After each sign-in or wake from sleep, samples every process for 5 minutes. Records CPU and disk use per program, how long the PC took to calm down, and startup items added or removed since the last run. |
| `BuildDashboard.ps1` | Turns the logs, `changes.json` and Windows events (sleep/wake, shadow copies, sign-ins) into `Dashboard.html`. Finished days are cached, so a rebuild only re-reads today. Use `-Open` to open it in the browser. |
| `InstallMonitor.ps1` | Installs everything as scheduled tasks (admin required, see below). `-Remove` uninstalls. |

### Installing

From an elevated PowerShell 7 terminal:

```powershell
pwsh -ExecutionPolicy Bypass -File .\InstallMonitor.ps1           # install / update
pwsh -ExecutionPolicy Bypass -File .\InstallMonitor.ps1 -Remove   # uninstall (logs are kept)
```

This creates four scheduled tasks:

| Task | Runs | As |
|---|---|---|
| `HangMonitor-System` | at boot | SYSTEM: performance counters plus STALL/WRITE/DISK detection |
| `HangMonitor-UI` | at sign-in of any user | that user: taskbar and foreground probes |
| `HangMonitor-Logon` | at sign-in and after wake | SYSTEM: runs `LogonWatch.ps1` |
| `HangMonitor-Dashboard` | every hour | the installing user: rebuilds `Dashboard.html` |

The monitor scripts are copied to `C:\Program Files\HangMonitor` because SYSTEM runs them. After editing `HangMonitor.ps1` or `LogonWatch.ps1`, run the installer again to apply the change.

To build the dashboard once without installing anything:

```powershell
pwsh -File .\BuildDashboard.ps1 -Open
```

## Diagnostics (read-only, need admin)

| Script | Output |
|---|---|
| `AdminDiagnostics.ps1` | `logs\admin-report.txt`: disk SMART counters, StorPort timeouts and resets, storage driver events from the last 14 days |
| `AdminStorportTimes.ps1` | `logs\storport-times.txt`: when each drive saw stuck I/O (events 549, 554, 557), grouped into episodes |
| `SearchIndex.ps1` | Shows Windows Search indexer status. `-Exclude` / `-Include` change a folder, `-Guard` re-excludes the guarded folders (used by `LogonWatch.ps1`) |

## System settings

| Script | What it does |
|---|---|
| `SystemProtection.ps1` | `-Off` disables System Restore on C: and **deletes existing restore points**; `-On` re-enables it |

## Examples (change the system, need admin)

[`examples/`](examples/) holds the one-off cleanup scripts the author used on their own PC. They **uninstall software and change system settings**, and the program lists, folders and uninstall GUIDs in them are specific to that machine. Use them as templates: read each script and edit its lists first.

| Script | What it does |
|---|---|
| `RemoveOldPrograms.ps1` | Uninstalls a fixed list of old programs and startup entries |
| `RemoveGames.ps1` | Uninstalls five named games; `-AlsoSaves` also deletes their save files |
| `RemoveIntelSUR.ps1` | Stops, disables and uninstalls Intel Computing Improvement Program |
| `AdminFixes.ps1` | Runs `SystemProtection.ps1 -Off` and the Intel uninstall in one go |

## Configuration

Per-PC values go in `config.psd1`, which is git-ignored. Copy [`config.example.psd1`](config.example.psd1) to `config.psd1` and edit it. Without it, everything still works with defaults.

| Setting | Used by | Purpose |
|---|---|---|
| `SearchExcludedFolders` | `SearchIndex.ps1` | Folders kept out of the Windows Search index (big sync or backup folders). The monitor's own `logs\` folder is always excluded. |
| `StorportPorts` | `AdminStorportTimes.ps1` | Names the drive behind each StorPort port number. Unlisted ports show as `port N`. |

After changing the config, run `InstallMonitor.ps1` again so the scheduled tasks pick up the copy in `C:\Program Files\HangMonitor`.

## `changes.json`

A log of the fixes you apply to your PC, each with a timestamp, label and detail. `BuildDashboard.ps1` draws them on the dashboard timeline and the "Did the fixes work?" chart, so you can see whether a fix changed anything. Start from [`changes.example.json`](changes.example.json). The file is git-ignored, and the dashboard builds fine without it.

```json
{ "t": "2026-11-02T23:34:00", "label": "System Protection off", "detail": "…" }
```

## Requirements

- Windows 10 or 11
- [PowerShell 7](https://github.com/PowerShell/PowerShell) (`pwsh`)
- Administrator rights for installing, diagnostics and cleanup

## License

[MIT](LICENSE)
