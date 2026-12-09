# EXAMPLE - written for one specific PC (its programs, folders and uninstall GUIDs). Read it and edit the lists before running; it changes the system.
<#
  AdminFixes.ps1 - one-time fixes that need admin rights. Run elevated:
    pwsh -ExecutionPolicy Bypass -File .\examples\AdminFixes.ps1
  1. Turns off System Protection (restore points / shadow copies) on C: - existing restore points are deleted.
     Undo later with SystemProtection.ps1 -On.
  2. Uninstalls "Intel(R) Computing Improvement Program" (usage-statistics collector, esrv_svc).
  Output: logs\admin-fixes.txt
#>
$log = Join-Path $PSScriptRoot '..\logs\admin-fixes.txt'
& {
  "Started $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
  if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    'NOT ELEVATED - run from a terminal opened with "Run as administrator".'; return
  }

  "`n=== 1. System Protection on C: ==="
  & (Join-Path $PSScriptRoot '..\SystemProtection.ps1') -Off

  "`n=== 2. Intel Computing Improvement Program ==="
  $guid = '{4F0C6FBD-5BAF-4668-B476-D9AC4437E903}'
  $p = Start-Process msiexec.exe -ArgumentList "/x $guid /qn /norestart" -Wait -PassThru
  "msiexec exit code: $($p.ExitCode)  (0 = removed, 3010 = removed, restart needed, 1605 = was not installed)"
  Get-Service ESRV_SVC_QUEENCREEK -ErrorAction SilentlyContinue | ForEach-Object { "Service still present: $($_.Status)" }

  "`nFinished $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
} *>&1 | Tee-Object -FilePath $log
