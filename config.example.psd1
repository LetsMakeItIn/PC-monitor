# Per-PC settings. Copy this file to config.psd1 (git-ignored) and edit it.
# If config.psd1 is missing, the scripts still work with the defaults below.
@{
    # Windows Search: folders to keep out of the index. Big sync or backup folders
    # are the usual culprits (phone sync, cloud drives). The monitor's own logs\
    # folder is always excluded as well. Used by SearchIndex.ps1 -Guard, which
    # LogonWatch.ps1 runs at each sign-in. Re-run InstallMonitor.ps1 after changing it.
    SearchExcludedFolders = @(
        # 'C:\Users\you\PhoneSync'
    )

    # AdminStorportTimes.ps1: label for each StorPort port number, so the report names
    # the drive instead of "port 2". Ports not listed show as "port N".
    StorportPorts = @{
        # '1' = 'C: system SSD'
        # '2' = 'D: data SSD'
        # '3' = 'E: USB drive'
    }
}
