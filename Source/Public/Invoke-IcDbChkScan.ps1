function Invoke-IcDbChkScan {
    <# --scanMachines: the main sweep for pool/machine database inconsistencies. #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'DbChkScan' -Body {
        $toolName = Get-IcDbChkTool
        if (-not $toolName) {
            Write-IcLog "No database check utility found (looked for $((Get-IcDbChkToolName) -join ', ')) - scan not run." -Level ERROR
            return
        }

        Write-IcLog 'Scanning for machines whose Horizon LDAP, vCenter and Active Directory records disagree.' -Level INFO
        Write-IcLog 'The utility fixes what it safely can and reports the rest. Back up ADAM first (menu item 2).' -Level INFO

        Write-Host ''
        Write-Host '    Two things about --scanMachines that surprise people' -ForegroundColor White
        Write-Host '    ----------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '      --limit defaults to 1. The scan LISTS every inconsistent machine but' -ForegroundColor Yellow
        Write-Host '      only removes one of them unless you raise the limit. A first pass with' -ForegroundColor Yellow
        Write-Host '      the default is the safe way to see the scale of the problem.' -ForegroundColor Yellow
        Write-Host '      Machines sitting in the "Deleting" state are NOT removed by this' -ForegroundColor Yellow
        Write-Host '      command - those are a vCenter/iccleanup problem, not a database one.' -ForegroundColor Yellow
        Write-Host ''
        Write-Host '    The utility offers to disable the pool before it removes anything and to' -ForegroundColor Gray
        Write-Host '    re-enable it afterwards. Say yes: removing a machine from a pool that is' -ForegroundColor Gray
        Write-Host '    still provisioning invites the same inconsistency straight back.' -ForegroundColor Gray
        Write-Host ''

        $extra = @()
        $pool = Read-IcLine -Prompt 'Limit to one desktop pool or farm (blank = all)' -AllowEmpty
        if ($pool) { $extra += @('--desktopName', $pool) }
        $target = if ($pool) { $pool } else { 'all pools' }

        $limit = Read-IcLine -Prompt 'Max machines to remove this pass (--limit, blank = tool default of 1)' `
                             -AllowEmpty -Pattern '^[1-9][0-9]{0,4}$' `
                             -PatternHelp 'Enter a whole number from 1 to 99999, or leave it blank for the default of 1.'
        if ($limit) { $extra += @('--limit', $limit) }

        $force = $false
        if ($limit -and [int]$limit -gt 1) {
            Write-IcLog "--limit $limit lets this pass remove up to $limit machines from the Horizon database." -Level WARN
            $force = Read-IcYesNo -Prompt "Add --force (remove all $limit WITHOUT asking per machine)?" -Default $false
        } else {
            $force = Read-IcYesNo -Prompt 'Add --force (skip the per-machine confirmation)?' -Default $false
        }
        if ($force) { $extra += '--force' }

        # horizondbchk 8.18.0 (2603) reads only --desktopName, --limit and
        # --force for --scanMachines. --noErrorCheck belongs to --removeMachine
        # and is not offered here. --verbose and --debug are global options.
        if (Read-IcYesNo -Prompt 'Verbose output (--verbose)?' -Default $true) { $extra += '--verbose' }
        if (Read-IcYesNo -Prompt 'Debug output (--debug)?' -Default $false) { $extra += '--debug' }

        Write-IcLog "Starting scan of $target - this can take several minutes on a large pod." -Level INFO

        if ($force) {
            # --force means the utility never asks, so this prompt is the only gate.
            $lim = if ($limit) { $limit } else { '1' }
            Invoke-IcDbChk -Operation '--scanMachines' -ExtraArgs $extra -Label 'dbchk_scanMachines' `
                           -Destructive -Target $target `
                           -Impact "Up to $lim machine(s) are removed from the Horizon database with no further confirmation. Restore needs the ADAM backup from menu item 2." | Out-Null
        } else {
            Invoke-IcDbChk -Operation '--scanMachines' -ExtraArgs $extra -Label 'dbchk_scanMachines' -Target $target | Out-Null
        }
    }
}
