#region ============================== MAIN ==================================

# In the generated single file this is the only statement that runs at load.
# -ExitWithCode makes the process exit code the session's exit code:
#   0  no errors logged
#   1  at least one error logged
#   2  the log tree could not be created
$icSession = @{
    ToolsPath    = $ToolsPath
    LogRoot      = $LogRoot
    Task         = $Task
    DryRun       = [bool]$DryRun
    NoBanner     = [bool]$NoBanner
    ScriptRoot   = $script:ScriptRoot
    ExitWithCode = $true
}

Start-IcMaintenanceConsole @icSession

#endregion
