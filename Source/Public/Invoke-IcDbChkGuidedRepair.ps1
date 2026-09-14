function Invoke-IcDbChkGuidedRepair {
    <#
      The sequence the Omnissa KB recommends for a pool stuck in deleting or
      error state: back up, disable the pool, scan, remove what is stuck, then
      re-enable. Every step is confirmed and logged.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'DbChkGuidedRepair' -Body {
        $pool = Read-IcLine -Prompt 'Desktop pool / farm name that is stuck'

        Write-Host ''
        Write-IcLog "Guided repair for '$pool':" -Level INFO
        Write-IcLog '  1. ADAM backup' -Level INFO
        Write-IcLog '  2. Locate the pool in the database        (--findDesktop)' -Level INFO
        Write-IcLog '  3. Disable the pool                       (--disableDesktop)' -Level INFO
        Write-IcLog '  4. Scan and auto-repair its machines      (--scanMachines --desktopName)' -Level INFO
        Write-IcLog '  5. Optionally remove machines still stuck (--removeMachine)' -Level INFO
        Write-IcLog '  6. Re-enable the pool                     (--enableDesktop)' -Level INFO
        Write-Host ''
        if (-not (Read-IcYesNo -Prompt 'Run this sequence?' -Default $true)) { return }

        # 1 - backup
        if (Read-IcYesNo -Prompt 'Step 1: back up ADAM now?' -Default $true) { Invoke-IcAdamBackup }

        # 2 - find
        Write-Host ''
        Invoke-IcDbChk -Operation '--findDesktop' -ExtraArgs @('--desktopName', $pool, '--verbose') -Target $pool | Out-Null

        # 3 - disable
        $disabled = $false
        if (Read-IcYesNo -Prompt "Step 3: disable pool '$pool'?" -Default $true) {
            $res = Invoke-IcDbChk -Operation '--disableDesktop' -ExtraArgs @('--desktopName', $pool) `
                                  -Destructive -Target $pool `
                                  -Impact 'Provisioning stops and no new sessions are handed out from this pool until step 6.'
            $disabled = ($null -ne $res -and $res.Succeeded)
        }

        # 4 - scan
        if (Read-IcYesNo -Prompt "Step 4: scan and auto-repair machines in '$pool'?" -Default $true) {
            Invoke-IcDbChk -Operation '--scanMachines' -ExtraArgs @('--desktopName', $pool, '--verbose') -Target $pool | Out-Null
        }

        # 5 - remove stragglers
        if (Read-IcYesNo -Prompt 'Step 5: remove specific machines that are still stuck?' -Default $false) {
            Invoke-IcDbChkBulkRemove
        }

        # 6 - re-enable
        if ($disabled -or (Read-IcYesNo -Prompt "Step 6: re-enable pool '$pool'?" -Default $true)) {
            Invoke-IcDbChk -Operation '--enableDesktop' -ExtraArgs @('--desktopName', $pool) -Target $pool | Out-Null
        } else {
            Write-IcLog "Pool '$pool' is still disabled - re-enable it when the repair is verified." -Level WARN
            Write-IcResult -Item "pool $pool" -Status Warn -Detail 'left disabled after guided repair' | Out-Null
        }

        Write-IcLog 'Guided repair finished. Confirm the pool state in the Horizon Console before handing it back to users.' -Level OK
    }
}
