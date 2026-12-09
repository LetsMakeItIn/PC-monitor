# EXAMPLE - written for one specific PC (its programs, folders and uninstall GUIDs). Read it and edit the lists before running; it changes the system.
# Removes five games and their Apps-list entries. Run as administrator.
#   pwsh -ExecutionPolicy Bypass -File .\examples\RemoveGames.ps1             (keeps save games)
#   pwsh -ExecutionPolicy Bypass -File .\examples\RemoveGames.ps1 -AlsoSaves  (deletes saves too)
param([switch]$AlsoSaves)

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host 'Please run this in an administrator terminal.' -ForegroundColor Red; return
}
Start-Transcript "$PSScriptRoot\..\logs\games-remove.txt" | Out-Null
# .NET registry API, because PowerShell's registry paths can't handle the ':' in "Lust Theory: Season 1"
$uninst = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall', $true)
function Test-Entry($name) { $uninst.GetSubKeyNames() -contains $name }

$games = @(
    @{ Name = 'Lawn Mowing Simulator'; Folder = 'E:\Games\Lawn Mowing Simulator';  Save = 'C:\Users\tanel\AppData\LocalLow\Curve Digital\Lawn Mowing Simulator' }
    @{ Name = 'The Genesis Order';     Folder = 'E:\Games\The Genesis Order';      Save = $null }
    @{ Name = 'House Party';           Folder = 'E:\Games\House Party';            Save = 'C:\Users\tanel\AppData\LocalLow\Eek' }
    @{ Name = 'Lust Theory: Season 1'; Folder = 'E:\Games\Lust Theory - Season 1'; Save = 'C:\Users\tanel\AppData\Roaming\RenPy\LustTheoryS1-1536575576' }
    @{ Name = 'Lust Theory: Season 2'; Folder = 'E:\Games\Lust Theory - Season 2'; Save = 'C:\Users\tanel\AppData\Roaming\RenPy\LustTheory2-1536575576' }
)

foreach ($g in $games) {
    Write-Host "`n== $($g.Name)" -ForegroundColor Cyan
    $key = "$($g.Name)_is1"
    $unins = Join-Path $g.Folder 'unins000.exe'

    # 1. the game's own uninstaller, when it still exists
    if (Test-Path -LiteralPath $unins) {
        Write-Host '   running uninstaller ...'
        $p = Start-Process $unins -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART' -PassThru
        # the Inno uninstaller hands off to a temp copy of itself; wait until that one is done too
        $p.WaitForExit(600000) | Out-Null
        $deadline = (Get-Date).AddMinutes(10)
        while ((Get-Process | Where-Object { $_.Path -like '*\_iu*.tmp' }) -and (Get-Date) -lt $deadline) { Start-Sleep 2 }
    }
    # 2. whatever is left of the folder (only ever under E:\Games\)
    if ($g.Folder -like 'E:\Games\?*' -and (Test-Path -LiteralPath $g.Folder)) {
        Remove-Item -LiteralPath $g.Folder -Recurse -Force
        Write-Host '   removed leftover folder'
    }
    # 3. the Apps-list entry
    if (Test-Entry $key) { $uninst.DeleteSubKeyTree($key); Write-Host '   removed Apps entry' }
    # 4. save games, only with -AlsoSaves
    if ($AlsoSaves -and $g.Save -and (Test-Path -LiteralPath $g.Save)) {
        Remove-Item -LiteralPath $g.Save -Recurse -Force
        Write-Host "   removed saves: $($g.Save)"
    }

    $left = @()
    if (Test-Path -LiteralPath $g.Folder) { $left += 'folder' }
    if (Test-Entry $key) { $left += 'Apps entry' }
    if ($left) { Write-Host "   STILL THERE: $($left -join ', ')" -ForegroundColor Yellow } else { Write-Host '   done' -ForegroundColor Green }
}

Write-Host "`nFree on E: $([math]::Round((Get-PSDrive E).Free / 1GB)) GB"
Stop-Transcript | Out-Null
