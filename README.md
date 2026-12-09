# PC-monitor

PowerShell scripts that find out why a Windows PC freezes or feels slow, and a local dashboard that shows what they recorded. Nothing is uploaded anywhere. The dashboard is a single static HTML file.

Built for one specific PC (Windows 11, PowerShell 7). Part of it is general-purpose and part is machine-specific. See [Customizing](#customizing-for-another-pc).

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

## Cleanup scripts (change the system, need admin)

These **uninstall software and change system settings**. Read them before running. They were written for one machine's specific list of programs.

| Script | What it does |
|---|---|
| `RemoveOldPrograms.ps1` | Uninstalls a fixed list of old programs and startup entries |
| `RemoveGames.ps1` | Uninstalls five named games; `-AlsoSaves` also deletes their save files |
| `RemoveIntelSUR.ps1` | Stops, disables and uninstalls Intel Computing Improvement Program |
| `SystemProtection.ps1` | `-Off` disables System Restore on C: and **deletes existing restore points**; `-On` re-enables it |
| `AdminFixes.ps1` | Runs `SystemProtection.ps1 -Off` and the Intel uninstall in one go |

## `changes.json`

A log of the fixes applied to the PC, each with a timestamp, label and detail. `BuildDashboard.ps1` draws them on the dashboard timeline so you can see whether a fix changed anything.

```json
{ "t": "2026-11-02T23:34:00", "label": "System Protection off", "detail": "…" }
```

## Customizing for another PC

Several scripts contain values from the original machine. Edit them before use:

- **Paths:** usage comments and `SearchIndex.ps1` (the `$guarded` list) refer to the original install folder and user profile.
- **Drive labels:** `AdminStorportTimes.ps1` maps StorPort port numbers to named drives. Adjust the `$ports` table.
- **Program and game lists:** `RemoveOldPrograms.ps1`, `RemoveGames.ps1` and `RemoveIntelSUR.ps1` hard-code names, folders and uninstall GUIDs.
- **Language:** a few messages are in German, because of the original Windows language.

## Requirements

- Windows 10 or 11
- [PowerShell 7](https://github.com/PowerShell/PowerShell) (`pwsh`)
- Administrator rights for installing, diagnostics and cleanup
