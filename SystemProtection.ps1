<#
  SystemProtection.ps1 - turn System Restore (shadow copies) on C: off or back on. Needs an elevated terminal.
    pwsh -ExecutionPolicy Bypass -File C:\Users\tanel\HangMonitor\SystemProtection.ps1 -Off   # existing restore points are lost
    pwsh -ExecutionPolicy Bypass -File C:\Users\tanel\HangMonitor\SystemProtection.ps1 -On
#>
param([switch]$Off, [switch]$On)
if ($Off -eq $On) { 'Pass exactly one of -Off or -On'; exit 1 }

if ($Off) {
  Disable-ComputerRestore -Drive 'C:\'
  vssadmin delete shadows /for=C: /all /quiet
} else {
  Enable-ComputerRestore -Drive 'C:\'
  vssadmin resize shadowstorage /for=C: /on=C: /maxsize=10%
}
"--- now ---"
vssadmin list shadowstorage
vssadmin list shadows /for=C:
