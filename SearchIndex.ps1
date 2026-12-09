<#
  SearchIndex.ps1 - inspect Windows Search indexer activity, optionally exclude/re-include a folder.
    pwsh -File SearchIndex.ps1                        # status + what is being indexed
    pwsh -File SearchIndex.ps1 -Exclude C:\path\      # stop indexing that folder
    pwsh -File SearchIndex.ps1 -Include C:\path\      # undo: index it again
    pwsh -File SearchIndex.ps1 -Guard                 # re-exclude the folders below if they are back in the index (used by LogonWatch.ps1)
#>
param([string]$Exclude, [string]$Include, [int]$Samples = 10, [switch]$Guard, [string]$LogsDir)
# Folders to keep out of the index: the monitor's own logs plus SearchExcludedFolders from config.psd1 (see config.example.psd1).
$cfgFile = Join-Path $PSScriptRoot 'config.psd1'
$cfg = if (Test-Path $cfgFile) { Import-PowerShellDataFile $cfgFile } else { @{} }
if (-not $LogsDir) { $LogsDir = Join-Path $PSScriptRoot 'logs' }
$guarded = @($cfg.SearchExcludedFolders) + $LogsDir | Where-Object { $_ }

Add-Type @'
using System;
using System.Runtime.InteropServices;
namespace SI {
  [ComImport, Guid("AB310581-AC80-11D1-8DF3-00C04FB6EF69"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  public interface ISearchManager {
    void _0(); void _1(); void _2(); void _3(); void _4(); void _5(); void _6();
    ISearchCatalogManager GetCatalog([MarshalAs(UnmanagedType.LPWStr)] string name);
  }
  [ComImport, Guid("AB310581-AC80-11D1-8DF3-00C04FB6EF50"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  public interface ISearchCatalogManager {
    void _0(); void _1(); void _2();
    void GetCatalogStatus(out int status, out int pausedReason);
    void _4(); void _5(); void _6(); void _7(); void _8(); void _9(); void _10(); void _11();
    void NumberOfItems(out int count);
    void NumberOfItemsToIndex(out int incremental, out int notificationQueue, out int highPriority);
    void URLBeingIndexed([MarshalAs(UnmanagedType.LPWStr)] out string url);
    void _15(); void _16(); void _17(); void _18(); void _19(); void _20(); void _21(); void _22(); void _23(); void _24();
    ISearchCrawlScopeManager GetCrawlScopeManager();
  }
  [ComImport, Guid("AB310581-AC80-11D1-8DF3-00C04FB6EF55"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
  public interface ISearchCrawlScopeManager {
    void _0(); void _1(); void _2(); void _3(); void _4();
    void AddUserScopeRule([MarshalAs(UnmanagedType.LPWStr)] string url, [MarshalAs(UnmanagedType.Bool)] bool include,
                          [MarshalAs(UnmanagedType.Bool)] bool overrideChildren, int followFlags);
    void _6(); void _7(); void _8(); void _9();
    void IncludedInCrawlScope([MarshalAs(UnmanagedType.LPWStr)] string url, [MarshalAs(UnmanagedType.Bool)] out bool included);
    void _11(); void _12();
    void SaveAll();
  }
  // PowerShell can't call IUnknown-only COM interfaces, so all calls happen here
  public static class Idx {
    static ISearchCatalogManager cat;
    static ISearchCatalogManager Cat() {
      if (cat == null) {
        var m = (ISearchManager)Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("7D096C5F-AC08-4F1F-BEB7-5C22C517CE39")));
        cat = m.GetCatalog("SystemIndex");
      }
      return cat;
    }
    static string Url(string p) { return "file:///" + p.TrimEnd('\\') + "\\"; }
    public static string Status() {
      int st, pr, n, a, b, c;
      Cat().GetCatalogStatus(out st, out pr); Cat().NumberOfItems(out n); Cat().NumberOfItemsToIndex(out a, out b, out c);
      string[] s = { "Idle", "Paused", "Recovering", "FullCrawl", "IncrementalCrawl", "ProcessingNotifications", "ShuttingDown" };
      return String.Format("Status: {0} (paused reason {1})   items in index: {2}   queued: incremental {3}, notifications {4}, high-priority {5}",
                           st < s.Length ? s[st] : st.ToString(), pr, n, a, b, c);
    }
    public static string Current() { string u; Cat().URLBeingIndexed(out u); return u; }
    public static bool InScope(string p) { bool r; Cat().GetCrawlScopeManager().IncludedInCrawlScope(Url(p), out r); return r; }
    public static void SetRule(string p, bool include) {
      var sc = Cat().GetCrawlScopeManager(); sc.AddUserScopeRule(Url(p), include, true, 1); sc.SaveAll();
    }
  }
}
'@
$ErrorActionPreference = 'Stop'

if ($Guard) {
  foreach ($p in $guarded) { if ((Test-Path $p) -and [SI.Idx]::InScope($p)) { [SI.Idx]::SetRule($p, $false); "re-excluded $p" } }
  return
}

if ($Exclude -or $Include) {
  $path = if ($Exclude) { $Exclude } else { $Include }
  [SI.Idx]::SetRule($path, [bool]$Include)
  "Rule saved: $path -> $(if ($Include) { 'INCLUDED' } else { 'EXCLUDED' })"
}

[SI.Idx]::Status()
foreach ($p in ($guarded + (Join-Path $env:USERPROFILE 'Documents'))) { "In index scope: $([SI.Idx]::InScope($p))  $p" }
"Currently indexing (sampled every 0.5 s):"
1..$Samples | ForEach-Object { "  $([SI.Idx]::Current())"; Start-Sleep -Milliseconds 500 }
