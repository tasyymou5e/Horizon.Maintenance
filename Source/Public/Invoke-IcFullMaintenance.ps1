function Invoke-IcFullMaintenance {
    <# The whole read-first sequence, in the order that keeps you out of trouble. #>
    [CmdletBinding()] param()

    Write-Host ''
    Write-Host '  Full guided maintenance run' -ForegroundColor White
    Write-Host '  ---------------------------' -ForegroundColor DarkGray
    Write-Host '    1  Prerequisite and environment check          (read only)'
    Write-Host '    2  ADAM configuration backup                   (safe, recommended)'
    Write-Host '    3  Horizon service health                      (read only)'
    Write-Host '    4  ADAM LDAP health and machine export         (read only)'
    Write-Host '    5  REST API inventory and problem machines     (read only, needs admin credential)'
    Write-Host '    6  Database inconsistency scan                 (repairs what it safely can)'
    Write-Host '    7  Instant-clone internal object inventory     (read only, needs vCenter credential)'
    Write-Host '    8  vCenter orphan cross-reference report       (read only, needs PowerCLI)'
    Write-Host ''
    Write-IcLog 'Each step asks before it runs; answer no to skip one.' -Level INFO

    if (-not (Read-IcYesNo -Prompt 'Start the guided run?' -Default $true)) { return }

    Invoke-IcPrereqCheck

    if (Read-IcYesNo -Prompt 'Step 2: back up the ADAM configuration?' -Default $true)      { Invoke-IcAdamBackup }
    if (Read-IcYesNo -Prompt 'Step 3: check Horizon service health?' -Default $true)        { Invoke-IcServiceHealth }
    if (Read-IcYesNo -Prompt 'Step 4: check ADAM/LDAP health?' -Default $true)              { Invoke-IcLdapCheck }
    if (Read-IcYesNo -Prompt 'Step 5: pull the REST API inventory?' -Default $true)         { Invoke-IcApiInventory }
    if (Read-IcYesNo -Prompt 'Step 6: run the database inconsistency scan?' -Default $true) { Invoke-IcDbChkScan }
    if (Read-IcYesNo -Prompt 'Step 7: list internal instant-clone objects?' -Default $false){ Invoke-IcCleanupScripted -ListOnly }
    if (Read-IcYesNo -Prompt 'Step 8: run the vCenter orphan report?' -Default $false)      { Invoke-IcOrphanReport }

    Write-Host ''
    Write-IcLog 'Guided run finished. Review the results log, then act on findings from the individual menu items.' -Level OK
    Show-IcSessionSummary
}
