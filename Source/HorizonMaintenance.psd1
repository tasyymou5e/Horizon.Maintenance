@{
    RootModule        = 'HorizonMaintenance.psm1'

    # MUST match $script:ScriptVersion in Private\IcContext.ps1.
    # build.ps1 fails the build if the two drift apart.
    ModuleVersion     = '1.2.0'

    GUID              = 'b3c1f2a4-6d5e-4b8a-9c47-1f0e2d3a5b69'
    Author            = 'WCC Group'
    CompanyName       = 'WCC Group'
    Copyright         = '(c) WCC Group. All rights reserved.'

    Description       = 'Maintenance toolkit for Omnissa Horizon 8 (2406-2603) Connection Servers: instant-clone internal VM cleanup, pool and machine database repair, ADAM backup and health, REST and vCenter inventory, with logging and destructive-action confirmation.'

    PowerShellVersion = '7.0'

    # Deliberately empty. The toolkit must run on a Connection Server with
    # nothing installed but PowerShell 7. PowerCLI is used by the orphan
    # report and is probed for at run time; Pester and PSScriptAnalyzer are
    # build-time only.
    RequiredModules   = @()

    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()

    FunctionsToExport = @(
        # --- tasks, one file each in Public\ ---
        'Invoke-IcAdamBackup'
        'Invoke-IcApiInventory'
        'Invoke-IcCleanupInteractive'
        'Invoke-IcCleanupScripted'
        'Invoke-IcDbChk'
        'Invoke-IcDbChkBulkRemove'
        'Invoke-IcDbChkGuidedRepair'
        'Invoke-IcDbChkMenu'
        'Invoke-IcDbChkScan'
        'Invoke-IcFullMaintenance'
        'Invoke-IcHorizonAdvisor'
        'Invoke-IcLdapCheck'
        'Invoke-IcLmvUtilMenu'
        'Invoke-IcLogMaintenance'
        'Invoke-IcMaintHost'
        'Invoke-IcOrphanReport'
        'Invoke-IcPaeVmCleanupMenu'
        'Invoke-IcParentVmMenu'
        'Invoke-IcPrereqCheck'
        'Invoke-IcRawTool'
        'Invoke-IcServiceHealth'
        'Invoke-IcSettings'
        'Invoke-IcUnprotectLegacy'
        'Invoke-IcVdmAdminMenu'
        'Invoke-IcVdmUtilMenu'
        'Start-IcMaintenanceConsole'

        # --- accessors, for scripting and tests ---
        'Get-IcContext'
        'Get-IcData'
        'Get-IcMenuDefinition'
        'Get-IcPattern'
        'Initialize-IcContext'
        'Initialize-IcData'
        'New-IcContext'
        'Write-IcLog'
        'Write-IcResult'
    )

    FileList = @(
        'HorizonMaintenance.psd1'
        'HorizonMaintenance.psm1'
    )

    PrivateData = @{
        PSData = @{
            Tags         = @('Omnissa', 'Horizon', 'VDI', 'InstantClone', 'Maintenance', 'Windows')
            ReleaseNotes = 'See CHANGELOG.md'
        }
    }
}
