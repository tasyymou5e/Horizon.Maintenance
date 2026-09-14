function Invoke-IcDbChkMenu {
    <# Sub-menu for the full horizondbchk / viewdbchk command set. #>
    [CmdletBinding()] param()

    $toolName = Get-IcDbChkTool
    if (-not $toolName) {
        Write-IcLog "No database check utility on this host (looked for $((Get-IcDbChkToolName) -join ', '))." -Level ERROR
        Wait-IcKey
        return
    }

    while ($true) {
        Write-Host ''
        Write-Host ('  Database check and repair - ' + $toolName) -ForegroundColor White
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '    1  Show the utility help (captured to a process log)'
        Write-Host '    2  Scan all machines and auto-repair      --scanMachines'
        Write-Host '    3  Find a desktop pool / farm             --findDesktop'
        Write-Host '    4  Find a machine                         --findMachine'
        Write-Host '    5  Disable a pool (stop provisioning)     --disableDesktop'
        Write-Host '    6  Enable a pool                          --enableDesktop'
        Write-Host '    7  Remove ONE machine from the database   --removeMachine   [destructive]' -ForegroundColor Yellow
        Write-Host '    8  Remove MANY machines from a list       --removeMachine   [destructive]' -ForegroundColor Yellow
        Write-Host '    9  Guided stuck-pool repair (disable, scan, remove, enable)' -ForegroundColor Cyan
        Write-Host '   10  Preset: scan all pools, remove up to 1000 --scanMachines --limit 1000 --force --verbose  [destructive]' -ForegroundColor Yellow
        Write-Host '    0  Back'
        Write-Host ''

        $choice = Read-IcLine -Prompt 'Selection' -Default '0'
        switch ($choice) {

            '1' {
                Invoke-IcTask -Name 'DbChkHelp' -Body {
                    # --help on its own lists the commands; --commandName narrows it to one.
                    $cmdName = Read-IcLine -Prompt 'Help for one command (e.g. scanMachines; blank = the command list)' -AllowEmpty
                    if ($cmdName) {
                        $cmdName = $cmdName.TrimStart('-')
                        Invoke-IcDbChk -Operation '--help' -ExtraArgs @('--commandName', $cmdName) `
                                       -Label "dbchk_help_$cmdName" -Target $cmdName | Out-Null
                    } else {
                        Get-IcToolHelp -ToolName $toolName -Show -Refresh | Out-Null
                    }
                }
                Wait-IcKey
            }

            '2' { Invoke-IcDbChkScan; Wait-IcKey }

            '3' {
                Invoke-IcTask -Name 'DbChkFindDesktop' -Body {
                    $pool = Read-IcLine -Prompt 'Desktop pool or farm name (the Horizon ID, not the display name)'
                    $extra = @('--desktopName', $pool)
                    if (Read-IcYesNo -Prompt 'Verbose?' -Default $true) { $extra += '--verbose' }
                    Invoke-IcDbChk -Operation '--findDesktop' -ExtraArgs $extra -Target $pool | Out-Null
                }
                Wait-IcKey
            }

            '4' {
                Invoke-IcTask -Name 'DbChkFindMachine' -Body {
                    $vm = Read-IcLine -Prompt 'Machine name'
                    # The documented form of --findMachine names the pool as well; without
                    # it some builds cannot resolve a machine whose record is already broken.
                    $pool = Read-IcLine -Prompt 'Owning pool / farm name (blank to let the utility search)' -AllowEmpty
                    $extra = @('--machineName', $vm)
                    if ($pool) { $extra += @('--desktopName', $pool) }
                    if (Read-IcYesNo -Prompt 'Verbose?' -Default $true) { $extra += '--verbose' }
                    $tgt = if ($pool) { "$vm in $pool" } else { $vm }
                    Invoke-IcDbChk -Operation '--findMachine' -ExtraArgs $extra -Target $tgt | Out-Null
                }
                Wait-IcKey
            }

            '5' {
                Invoke-IcTask -Name 'DbChkDisableDesktop' -Body {
                    $pool = Read-IcLine -Prompt 'Desktop pool or farm name to disable'
                    Invoke-IcDbChk -Operation '--disableDesktop' -ExtraArgs @('--desktopName', $pool) `
                                   -Destructive -Target $pool `
                                   -Impact 'Provisioning stops and users cannot get new sessions from this pool until it is re-enabled.' | Out-Null
                }
                Wait-IcKey
            }

            '6' {
                Invoke-IcTask -Name 'DbChkEnableDesktop' -Body {
                    $pool = Read-IcLine -Prompt 'Desktop pool or farm name to enable'
                    Invoke-IcDbChk -Operation '--enableDesktop' -ExtraArgs @('--desktopName', $pool) -Target $pool | Out-Null
                }
                Wait-IcKey
            }

            '7' {
                Invoke-IcTask -Name 'DbChkRemoveMachine' -Body {
                    $vm   = Read-IcLine -Prompt 'Machine name to remove from the Horizon database'
                    $pool = Read-IcLine -Prompt 'Owning pool / farm name (blank to let the utility find it)' -AllowEmpty
                    $extra = @('--machineName', $vm)
                    if ($pool) { $extra += @('--desktopName', $pool) }
                    if (Read-IcYesNo -Prompt 'Add --force (skip the utility confirmation)?' -Default $false)       { $extra += '--force' }
                    if (Read-IcYesNo -Prompt 'Add --noErrorCheck (remove even if no error is detected)?' -Default $false) { $extra += '--noErrorCheck' }
                    $auto = -not ($extra -contains '--force')

                    Invoke-IcDbChk -Operation '--removeMachine' -ExtraArgs $extra -Destructive -Target $vm `
                                   -Impact 'The machine record is deleted from the Horizon database. The VM itself is NOT deleted in vCenter - clean that up with iccleanup or manually.' `
                                   -AutoAnswerYes:$auto | Out-Null
                }
                Wait-IcKey
            }

            '8' { Invoke-IcDbChkBulkRemove; Wait-IcKey }

            '9' { Invoke-IcDbChkGuidedRepair; Wait-IcKey }

            '10' { Invoke-IcDbChkScanPreset; Wait-IcKey }

            '0' { return }

            default { Write-IcLog "Not a valid selection: '$choice'" -Level WARN }
        }
    }
}
