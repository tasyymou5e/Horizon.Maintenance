function Invoke-IcPaeVmCleanupMenu {
    <#
      Sub-menu for orphaned machine records (pae-VM objects in ADAM): scan
      against Horizon and vCenter, review, and remove with a backup and a
      typed confirmation.
    #>
    [CmdletBinding()] param()

    while ($true) {
        $report = $script:Ctx['PaeVmReport']
        $status = if ($report) {
            '{0}: {1} records, {2} orphans, trusted={3}, scanned {4}' -f $(if ($report.Scope) { $report.Scope } else { 'all pools' }),
                @($report.Rows).Count, @($report.Rows | Where-Object { $_.Orphan }).Count, $report.Trusted, $report.Created.ToString('HH:mm:ss')
        } else { 'no scan yet' }

        Write-Host ''
        Write-Host '  Orphaned machine records (pae-VM)' -ForegroundColor White
        Write-Host "  Last scan: $status" -ForegroundColor DarkGray
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '    S  Scan a pool (or all) against Horizon and vCenter  [read-only]'
        Write-Host '    V  View the last scan'
        Write-Host '    R  Remove orphans from the last scan              [destructive]' -ForegroundColor Yellow
        Write-Host '    ?  How it decides, and what to do first'
        Write-Host '    0  Back'
        Write-Host ''

        $choice = (Read-IcLine -Prompt 'Selection' -Default '0').ToUpperInvariant()
        switch ($choice) {
            '0' { return }
            '?' { Show-IcPaeVmNotes; Wait-IcKey }
            'S' { Invoke-IcPaeVmScan; Wait-IcKey }
            'V' {
                if ($report) { Show-IcPaeVmReport -Report $report } else { Write-IcLog 'No scan in this session yet.' -Level WARN }
                Wait-IcKey
            }
            'R' { Invoke-IcPaeVmRemoval; Wait-IcKey }
            default { Write-IcLog "Not a valid selection: '$choice'" -Level WARN }
        }
    }
}
