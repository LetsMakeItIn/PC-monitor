# EXAMPLE - written for one specific PC (its programs, folders and uninstall GUIDs). Read it and edit the lists before running; it changes the system.
# Removes old programs and startup entries that cost performance. Run as administrator:
#   pwsh -NoExit -ExecutionPolicy Bypass -File .\examples\RemoveOldPrograms.ps1
# Kept on purpose: Surfshark, Parallels, Logitech, Polar FlowSync, TradingView, TeamViewer, all crypto programs and wallets.

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Please run this in an administrator terminal.' -ForegroundColor Red; return
}
Start-Transcript "$PSScriptRoot\..\logs\old-programs-remove.txt" | Out-Null

$uninstallKeys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
function Test-Installed($pattern) { [bool](Get-ItemProperty $uninstallKeys -ErrorAction SilentlyContinue | Where-Object DisplayName -match $pattern) }

function Remove-Program($name, $pattern, $exe, $arguments, [switch]$Interactive) {
    Write-Host "`n== $name" -ForegroundColor Cyan
    if (-not (Test-Installed $pattern)) { Write-Host '   not installed (anymore)' -ForegroundColor Green; return }
    if (-not (Test-Path -LiteralPath $exe) -and $exe -ne 'msiexec.exe') { Write-Host "   uninstaller missing: $exe" -ForegroundColor Yellow; return }
    if ($Interactive) { Write-Host '   its own uninstall window opens: click through it, the script waits' -ForegroundColor Magenta }
    $p = Start-Process $exe -ArgumentList $arguments -PassThru
    $p.WaitForExit(900000) | Out-Null
    Start-Sleep 3
    if (Test-Installed $pattern) { Write-Host "   STILL INSTALLED (exit code $($p.ExitCode)), remove it via Settings > Apps" -ForegroundColor Yellow }
    else { Write-Host '   removed' -ForegroundColor Green }
}

# silent uninstalls
Remove-Program 'Microsoft Bing Service' '^Microsoft Bing Service' 'msiexec.exe' '/x {2227F026-F64E-4D72-A2DD-376E29A97EF1} /qn /norestart'
Remove-Program 'Intel Driver & Support Assistant' 'Intel.*Driver.*Support Assistant' 'C:\ProgramData\Package Cache\{039CECE9-B083-4114-AFC7-5CDBA4321241}\Intel-Driver-and-Support-Assistant-Installer.exe' '/uninstall /quiet /norestart'
if (Test-Installed 'Intel Driver && Support Assistant') { Remove-Program 'Intel DSA (leftover part)' 'Intel Driver && Support Assistant' 'msiexec.exe' '/x {2C633E0E-1F95-42CC-95D8-63C12DD9672F} /qn /norestart' }
Remove-Program 'Wondershare Helper Compact' '^Wondershare Helper Compact' 'C:\Program Files (x86)\Common Files\Wondershare\Wondershare Helper Compact\unins000.exe' '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'
Remove-Program 'Wondershare NativePush' '^Wondershare NativePush' "$env:LOCALAPPDATA\Wondershare\Wondershare NativePush\unins000.exe" '/VERYSILENT /SUPPRESSMSGBOXES /NORESTART'

# these only come with their own uninstall window
Remove-Program 'BlueStacks 4' '^BlueStacks App Player' 'C:\Program Files\BlueStacks\BlueStacksUninstaller.exe' '-tmp' -Interactive
Remove-Program 'GoToMeeting' '^GoToMeeting' "$env:LOCALAPPDATA\GoToMeeting\19992\G2MUninstall.exe" '/uninstall' -Interactive
Remove-Program 'Twitch Studio' '^Twitch Studio' "$env:APPDATA\Twitch Studio\Bin\UninstallTwitchStudio.exe" '/X{DEE70742-F4E9-44CA-B2B9-EE95DCF372B0}' -Interactive
Remove-Program 'Bitdefender VPN (Surfshark stays)' '^Bitdefender VPN' 'C:\Program Files\Bitdefender\Bitdefender VPN\installer\installer.exe' '/uninstall' -Interactive

# HP Print and Scan Doctor has no uninstaller of its own (it comes with HP Smart): only start it when needed
Write-Host "`n== HP Print and Scan Doctor service" -ForegroundColor Cyan
if (Get-Service HPPrintScanDoctorService -ErrorAction SilentlyContinue) {
    Stop-Service HPPrintScanDoctorService -Force -ErrorAction SilentlyContinue
    Set-Service HPPrintScanDoctorService -StartupType Manual
    Write-Host '   set to start only when needed' -ForegroundColor Green
}

# startup entries: switched off the same way Task Manager does it (reversible there)
Write-Host "`n== Startup entries" -ForegroundColor Cyan
$approved = 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'
$off = [byte[]](3, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
foreach ($v in (Get-Item 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run').GetValueNames() | Where-Object { $_ -like 'MicrosoftEdgeAutoLaunch*' -or $_ -eq 'BingSvc' }) {
    New-ItemProperty $approved -Name $v -Value $off -PropertyType Binary -Force | Out-Null
    Write-Host "   switched off: $v" -ForegroundColor Green
}

# crypto wallets no longer start at sign-in; the shortcuts are kept in E:\Bitcoin\_startup-shortcuts
$startup = "$env:APPDATA\Microsoft\Windows\Start Menu\Programs\Startup"
$keep = 'E:\Bitcoin\_startup-shortcuts'
foreach ($lnk in 'Meowcoin.lnk', 'Neoxa Core.lnk', 'Neoxa.lnk', 'Neurai.lnk') {
    $f = Join-Path $startup $lnk
    if (Test-Path -LiteralPath $f) {
        New-Item -ItemType Directory $keep -Force | Out-Null
        Move-Item -LiteralPath $f -Destination $keep -Force
        Write-Host "   no longer starts at sign-in: $lnk" -ForegroundColor Green
    }
}

Write-Host "`nDone. Log: $PSScriptRoot\..\logs\old-programs-remove.txt"
Stop-Transcript | Out-Null
