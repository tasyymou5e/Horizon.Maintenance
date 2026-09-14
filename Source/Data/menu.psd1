#
# menu.psd1 - the single definition of the console menu AND of the -Task
# values accepted on the command line.
#
# Show-IcMenu renders Groups. Start-IcMenuLoop dispatches on Key.
# Start-IcMaintenanceConsole dispatches on Task name, and build.ps1 reads
# Tasks to generate the [ValidateSet(...)] on the launcher's -Task parameter.
# Add an entry here and all four follow. There is no second list to update.
#
# Item fields
#   Key         what the operator types. Case-insensitive.
#   Text        the label. Show-IcMenu aligns the Note column itself, so do
#               NOT pad these with trailing spaces.
#   Note        optional right-hand annotation.
#   NoteToken   optional: resolve {0} in Note at render time. Show-IcMenu
#               knows 'DbChkTool'. Anything else renders literally.
#   Command     function to call. Must exist, or Start-IcMenuLoop refuses.
#   Arguments   optional hashtable, splatted onto Command.
#   Destructive $true draws the line in yellow. It does NOT create the
#               confirmation prompt - each command owns its own gate.
#   Pause       $true waits for a key before redrawing the menu. Commands
#               that run their own sub-menu set this false.
#   Task        optional: the -Task value that runs this command headless.
#
@{
    Title    = 'OMNISSA HORIZON 2603 - MAINTENANCE TOOLKIT'
    Subtitle = 'instant clones . pool database . ADAM . inventory'
    QuitKey  = 'Q'
    QuitText = 'Quit'

    Groups = @(
        @{
            Title = 'HEALTH AND BACKUP'
            Items = @(
                @{
                    Key     = '1'
                    Text    = 'Prerequisite and environment check'
                    Command = 'Invoke-IcPrereqCheck'
                    Pause   = $true
                    Task    = 'PrereqCheck'
                }
                @{
                    Key     = '2'
                    Text    = 'Back up the ADAM configuration'
                    Note    = '(vdmexport)'
                    Command = 'Invoke-IcAdamBackup'
                    Pause   = $true
                    Task    = 'AdamBackup'
                }
                @{
                    Key     = '3'
                    Text    = 'Horizon service health and restart'
                    Command = 'Invoke-IcServiceHealth'
                    Pause   = $true
                    Task    = 'ServiceHealth'
                }
                @{
                    Key     = '4'
                    Text    = 'ADAM LDAP health and machine export'
                    Command = 'Invoke-IcLdapCheck'
                    Pause   = $true
                    Task    = 'LdapCheck'
                }
            )
        }
        @{
            Title = 'INSTANT-CLONE CLEANUP'
            Items = @(
                @{
                    Key     = '5'
                    Text    = 'iccleanup - interactive session'
                    Note    = '(recommended)'
                    Command = 'Invoke-IcCleanupInteractive'
                    Pause   = $true
                }
                @{
                    Key       = '6'
                    Text      = 'iccleanup - list internal objects'
                    Note      = '(captured inventory)'
                    Command   = 'Invoke-IcCleanupScripted'
                    Arguments = @{ ListOnly = $true }
                    Pause     = $true
                }
                @{
                    Key         = '7'
                    Text        = 'iccleanup - scripted commands'
                    Note        = '[destructive]'
                    Command     = 'Invoke-IcCleanupScripted'
                    Destructive = $true
                    Pause       = $true
                }
                @{
                    Key         = '8'
                    Text        = 'IcUnprotect - detect/unprotect/delete'
                    Note        = '[destructive]'
                    Command     = 'Invoke-IcUnprotectLegacy'
                    Destructive = $true
                    Pause       = $true
                }
                @{
                    Key         = '9'
                    Text        = 'IcMaint - drain a host of parent VMs'
                    Note        = '[destructive]'
                    Command     = 'Invoke-IcMaintHost'
                    Destructive = $true
                    Pause       = $true
                }
            )
        }
        @{
            Title = 'POOL AND MACHINE DATABASE'
            Items = @(
                @{
                    Key       = '10'
                    Text      = 'Database check and repair menu'
                    Note      = '({0})'
                    NoteToken = 'DbChkTool'
                    Command   = 'Invoke-IcDbChkMenu'
                    Pause     = $false
                }
                @{
                    Key         = '23'
                    Text        = 'Orphaned machine records (pae-VM) cleanup'
                    Note        = '[destructive]'
                    Command     = 'Invoke-IcPaeVmCleanupMenu'
                    Destructive = $true
                    Pause       = $false
                }
            )
        }
        @{
            Title = 'REPORTING'
            Items = @(
                @{
                    Key     = '11'
                    Text    = 'REST API inventory and problem machines'
                    Command = 'Invoke-IcApiInventory'
                    Pause   = $true
                    Task    = 'ApiInventory'
                }
                @{
                    Key     = '12'
                    Text    = 'vCenter orphan cross-reference report'
                    Note    = '(PowerCLI)'
                    Command = 'Invoke-IcOrphanReport'
                    Pause   = $true
                    Task    = 'OrphanReport'
                }
            )
        }
        @{
            Title = 'TOOLS AND HOUSEKEEPING'
            Items = @(
                @{
                    Key     = '13'
                    Text    = 'Run any Horizon utility with custom arguments'
                    Command = 'Invoke-IcRawTool'
                    Pause   = $true
                }
                @{
                    Key     = '14'
                    Text    = 'Log folder maintenance'
                    Command = 'Invoke-IcLogMaintenance'
                    Pause   = $true
                    Task    = 'LogMaintenance'
                }
                @{
                    Key     = '15'
                    Text    = 'Full guided maintenance run'
                    Command = 'Invoke-IcFullMaintenance'
                    Pause   = $true
                }
                @{
                    Key     = '16'
                    Text    = 'Settings'
                    Command = 'Invoke-IcSettings'
                    Pause   = $false
                }
                @{
                    Key     = '17'
                    Text    = 'Session summary so far'
                    Command = 'Show-IcSessionSummary'
                    Pause   = $true
                }
            )
        }
        @{
            Title = 'HOST PATCHING, UPGRADE AND ADMIN CLI'
            Items = @(
                @{
                    Key     = '18'
                    Text    = 'Parent VM and ESXi host maintenance'
                    Note    = '(IcMaint.cmd)'
                    Command = 'Invoke-IcParentVmMenu'
                    Pause   = $false
                }
                @{
                    Key     = '19'
                    Text    = 'Horizon Advisor pre-checks'
                    Note    = '(Start-HorizonAdvisor.ps1)'
                    Command = 'Invoke-IcHorizonAdvisor'
                    Pause   = $true
                }
                @{
                    Key     = '20'
                    Text    = 'vdmadmin command-line administration'
                    Note    = '(vdmadmin.exe)'
                    Command = 'Invoke-IcVdmAdminMenu'
                    Pause   = $false
                }
                @{
                    Key     = '21'
                    Text    = 'Cloud Pod Architecture administration'
                    Note    = '(lmvutil.cmd)'
                    Command = 'Invoke-IcLmvUtilMenu'
                    Pause   = $false
                }
                @{
                    Key     = '22'
                    Text    = 'True SSO and URL content redirection'
                    Note    = '(vdmutil.cmd)'
                    Command = 'Invoke-IcVdmUtilMenu'
                    Pause   = $false
                }
            )
        }
    )

    # Headless entry points. 'Menu' must stay first - it is the default.
    # Tasks that are NOT menu items (DbChkScan) are listed here only; tasks
    # that are also menu items carry Task on the item above and are folded
    # in by Get-IcMenuDefinition, so each command appears once.
    Tasks = @(
        @{
            Name        = 'Menu'
            Command     = 'Start-IcMenuLoop'
            Description = 'Interactive menu (default).'
        }
        @{
            Name        = 'DbChkScan'
            Command     = 'Invoke-IcDbChkScan'
            Description = 'horizondbchk --scanMachines. Prompts for --limit and --force unless -DryRun.'
        }
    )
}
