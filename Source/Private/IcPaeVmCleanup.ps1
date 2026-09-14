<#
  The two actions behind menu item 23: scan (read-only, writes a CSV and
  keeps the result for this session) and remove (from that scan only).
#>

function Invoke-IcPaeVmScan {
    <#
      Find the Horizon partition, check the schema, read ADAM, Horizon and
      vCenter, classify every pae-VM, write the CSV.
    #>
    [CmdletBinding()]
    param([string]$LdapServer = 'localhost:389')

    Invoke-IcTask -Name 'PaeVmScan' -Body {
        # A failed or abandoned rescan must not leave an older report usable.
        $script:Ctx['PaeVmReport'] = $null

        $nc = Resolve-IcHorizonNamingContext -Server $LdapServer
        if (-not $nc) {
            Write-IcResult -Item 'pae-VM scan' -Status Fail -Detail 'no single naming context holds OU=Servers and OU=Server Groups' | Out-Null
            return
        }
        $schema = Test-IcPaeVmSchema -Server $LdapServer
        if (-not $schema.CanScan) {
            Write-IcResult -Item 'pae-VM scan' -Status Fail -Detail ('schema check: {0}' -f (@($schema.Reasons) -join '; ')) | Out-Null
            return
        }
        $reasons = @($schema.Reasons)

        $ldap = Read-IcPaeVmEntry -Server $LdapServer -NamingContext $nc
        if ($null -eq $ldap) {
            Write-IcResult -Item 'pae-VM scan' -Status Fail -Detail 'ADAM could not be read' | Out-Null
            return
        }
        $records = @($ldap)
        if ($records.Count -eq 0) {
            Write-IcLog 'No pae-VM objects under OU=Servers - nothing to check.' -Level OK
            Write-IcResult -Item 'pae-VM scan' -Status Pass -Detail 'no pae-VM objects' | Out-Null
            return
        }

        $poolMap = Read-IcPaeVmPool -Server $LdapServer -NamingContext $nc
        if ($null -eq $poolMap) {
            Write-IcLog 'Pool membership (OU=Server Groups) could not be read; scanning all pools, and removal will be refused.' -Level WARN
            $reasons += 'pool membership could not be read'
            $poolMap = ConvertTo-IcPaeVmPoolMap
        }
        $scope = Select-IcPaeVmPoolScope -PoolMap $poolMap -Row $records

        $inScope = @(foreach ($r in $records) {
            $p = $poolMap.ByCn[(Get-IcPaeVmRdnValue $r.DN)]
            $poolId = if ($p) { $p.Id } else { '' }
            if (Test-IcPaeVmInScope -PoolId $poolId -Scope $scope) { $r }
        })
        Write-IcLog "$($inScope.Count) of $($records.Count) record(s) in scope ($($scope.Label))." -Level INFO
        if ($inScope.Count -eq 0) {
            Write-IcResult -Item 'pae-VM scan' -Status Pass -Detail "no pae-VM records in $($scope.Label)" | Out-Null
            return
        }

        $visible = Read-IcYesNo -Prompt 'Does the Horizon account have MACHINE_VIEW on every pool''s access group, MACHINE_VIEW or POOL_VIEW on every farm''s access group (and GLOBAL_CONFIG_VIEW if there are unmanaged machines), and can every vCenter account see every VM?' -Default $false
        if (-not $visible) {
            Write-IcLog 'Full visibility not confirmed. A scoped account hides machines, and hidden machines look orphaned, so this scan is a report only.' -Level WARN
            $reasons += 'full Horizon and vCenter visibility was not confirmed'
        }

        Write-IcLog 'Step 1 of 2: Horizon REST inventory' -Level STEP
        $hv = Get-IcPaeVmHorizonInventory
        if (-not $hv.Ok -and -not (Read-IcYesNo -Prompt 'Horizon inventory is incomplete. Continue for a report only (removal will be refused)?' -Default $true)) {
            Write-IcResult -Item 'pae-VM scan' -Status Skipped -Detail 'stopped after Horizon inventory failed' | Out-Null
            return
        }

        Write-IcLog 'Step 2 of 2: vCenter inventory (add every vCenter this pod uses)' -Level STEP
        $vc = Get-IcPaeVmVCenterInventory

        $ageDays = 1
        try { $ageDays = [int]$script:Ctx.Config.OrphanAgeDays } catch { $ageDays = 1 }
        # whenCreated is UTC, so the cutoff is too.
        $cutoff = (Get-Date).ToUniversalTime().AddDays(-$ageDays)

        $index = New-IcPaeVmIndex -HorizonItem @($hv.Items) -VCenterVm @($vc.Vms)
        # Horizon and vCenter are matched in full whatever the scope, so a
        # machine that moved to another pool is still found.
        $rows  = @(foreach ($r in $inScope) {
            $p = $poolMap.ByCn[(Get-IcPaeVmRdnValue $r.DN)]
            Test-IcPaeVmOrphan -Row $r -Index $index -Cutoff $cutoff |
                Add-Member -PassThru -NotePropertyMembers ([ordered]@{
                    Pool   = if ($p) { $p.Name } else { '' }
                    PoolId = if ($p) { $p.Id } else { '' }
                    PoolDN = if ($p) { $p.DN } else { '' }
                })
        })

        if (-not $hv.Ok) { $reasons += 'Horizon inventory failed or was empty' }
        if (-not $vc.Ok) { $reasons += 'vCenter inventory failed, was empty, or no vCenter was queried' }

        # One order for the screen, the CSV and removal: orphans first, numbered
        # 1..n in the No column. Removal takes these numbers.
        $sorted = @($rows | Sort-Object -Property @{ Expression = 'Orphan'; Descending = $true }, DisplayName, CN)
        $n = 0
        foreach ($r in $sorted) {
            $no = ''
            if ($r.Orphan) { $n++; $no = $n }
            $r | Add-Member -NotePropertyName No -NotePropertyValue $no -Force
        }

        $columns = 'No', 'DisplayName', 'IpHostNumber', 'Pool', 'PoolId', 'WhenCreated', 'Orphan', 'Verdict',
                   'InHorizon', 'InVCenter', 'NoName', 'MOID', 'VmPath', 'CN', 'DN', 'PoolDN'
        $csv = Join-Path $script:Ctx.Dirs.Results ('paevm-orphans_{0}.csv' -f (Get-Date).ToString('yyyyMMdd-HHmmss'))
        try {
            $sorted | Select-Object -Property $columns |
                Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding utf8 -ErrorAction Stop
        } catch {
            Write-IcLog "Could not write $csv : $($_.Exception.Message)" -Level ERROR
            $reasons += 'the report CSV could not be written'
        }

        $report = @{
            Created       = Get-Date
            Scope         = $scope.Label
            Rows          = $sorted
            Csv           = $csv
            Trusted       = ($reasons.Count -eq 0)
            Reason        = ($reasons -join '; ')
            HorizonServer = [string]$hv.Server
            HorizonCount  = @($hv.Items).Count
            VCenters      = @($vc.VCenters)
            VCenterCount  = @($vc.Vms).Count
            LdapServer    = $LdapServer
            NamingContext = $nc
        }
        $script:Ctx['PaeVmReport'] = $report

        Show-IcPaeVmReport -Report $report

        $orphans = @($sorted | Where-Object { $_.Orphan }).Count
        $status  = if (-not $report.Trusted) { 'Warn' } elseif ($orphans) { 'Warn' } else { 'Pass' }
        Write-IcResult -Item 'pae-VM scan' -Status $status `
                       -Detail ("{0}: {1} record(s), {2} orphan(s), trusted={3} -> {4}" -f $scope.Label, $sorted.Count, $orphans, $report.Trusted, $csv) | Out-Null
    }
}

function Invoke-IcPaeVmRemoval {
    <# Delete chosen orphans from the last trusted scan, after a backup and a typed DELETE. #>
    [CmdletBinding()]
    param([int]$MaxReportAgeMinutes = 60)

    Invoke-IcTask -Name 'PaeVmRemove' -Body {
        $report = $script:Ctx['PaeVmReport']
        if (-not $report) {
            Write-IcLog 'No scan in this session. Run S (scan) first.' -Level WARN
            Write-IcResult -Item 'pae-VM removal' -Status Skipped -Detail 'no scan in this session' | Out-Null
            return
        }
        if (-not $report.Trusted) {
            Write-IcLog "The last scan is not trusted ($($report.Reason)). Fix that and scan again." -Level ERROR
            Write-IcResult -Item 'pae-VM removal' -Status Skipped -Detail "untrusted scan: $($report.Reason)" | Out-Null
            return
        }
        $age = (Get-Date) - $report.Created
        if ($age.TotalMinutes -gt $MaxReportAgeMinutes) {
            Write-IcLog ("The last scan is {0:n0} minute(s) old; the limit is {1}. Scan again." -f $age.TotalMinutes, $MaxReportAgeMinutes) -Level WARN
            Write-IcResult -Item 'pae-VM removal' -Status Skipped -Detail 'scan too old' | Out-Null
            return
        }

        $orphans = @($report.Rows | Where-Object { $_.Orphan -and -not $_.NoName } | Sort-Object -Property { [int]$_.No })
        if ($orphans.Count -eq 0) {
            Write-IcLog 'The last scan found no orphans to remove.' -Level OK
            Write-IcResult -Item 'pae-VM removal' -Status Info -Detail 'nothing to remove' | Out-Null
            return
        }

        Show-IcPaeVmReport -Report $report

        if ($script:Ctx.DryRun) {
            foreach ($o in $orphans) {
                Write-IcLog "[DRY-RUN] would delete $($o.DN)" -Level WARN
                Write-IcResult -Item $o.DN -Status DryRun -Detail 'would delete pae-VM' | Out-Null
            }
            return
        }
        if (-not (Test-IcInteractive)) {
            Write-IcLog 'Unattended runs never delete pae-VM records.' -Level WARN
            Write-IcResult -Item 'pae-VM removal' -Status Skipped -Detail 'non-interactive' | Out-Null
            return
        }

        # No GetNewClosure here: that would unbind the block from the module and
        # hide Select-IcPaeVmNumbered. $orphans is found by dynamic scope.
        $answer = Read-IcLine -Prompt "Records to remove: A = all $($orphans.Count), or numbers from the No column like 1,3,5-7 (blank cancels)" -AllowEmpty `
                              -Validate { param($t) $null -ne (Select-IcPaeVmNumbered -Text $t -Row $orphans) } `
                              -ValidateHelp 'Use A, or numbers and ranges from the No column of the list above.'
        $chosen = @()
        if (-not [string]::IsNullOrWhiteSpace($answer)) {
            $selection = Select-IcPaeVmNumbered -Text $answer -Row $orphans
            if ($null -ne $selection) { $chosen = @($selection) }
        }
        if ($chosen.Count -eq 0) {
            Write-IcLog 'Nothing selected - cancelled.' -Level INFO
            Write-IcResult -Item 'pae-VM removal' -Status Skipped -Detail 'nothing selected' | Out-Null
            return
        }

        # The published manual cleanup disables provisioning before it deletes
        # machine records, so a pool cannot recreate or reuse one mid-delete.
        $pools = @($chosen | ForEach-Object { if ($_.PSObject.Properties['Pool']) { [string]$_.Pool } } |
                   Where-Object { $_ } | Sort-Object -Unique)
        if ($pools.Count -gt 0) {
            $disabled = Read-IcYesNo -Prompt ("Provisioning must be disabled before these records are deleted. Is provisioning disabled on: {0}?" -f ($pools -join ', ')) -Default $false
            if (-not $disabled) {
                Write-IcLog 'Disable provisioning on those pools in Horizon Console, then run R again.' -Level WARN
                Write-IcResult -Item 'pae-VM removal' -Status Skipped -Detail 'provisioning not confirmed disabled' | Out-Null
                return
            }
        }

        $preview = (@($chosen | Select-Object -First 5 | ForEach-Object { $_.DisplayName }) -join ', ')
        if ($chosen.Count -gt 5) { $preview += ", ... (+$($chosen.Count - 5))" }
        $scopeLabel = if ($report.Scope) { $report.Scope } else { 'all pools' }
        $confirmed = Confirm-IcDestructive -Action 'delete pae-VM records from ADAM' -Target "$($chosen.Count) record(s) in $scopeLabel`: $preview" `
                                           -Impact 'The machine records are deleted from the Horizon LDAP. Restore needs the vdmexport backup taken next.' `
                                           -Phrase 'DELETE'
        if (-not $confirmed) { return }

        if (-not (Backup-IcAdamBeforeChange -Reason 'paevm')) {
            Write-IcLog 'Removal aborted: no verified ADAM backup.' -Level ERROR
            Write-IcResult -Item 'pae-VM removal' -Status Fail -Detail 'aborted - backup failed' | Out-Null
            return
        }

        $done = 0; $failed = 0
        for ($i = 0; $i -lt $chosen.Count; $i++) {
            $o = $chosen[$i]
            try {
                Remove-IcPaeVmEntry -DistinguishedName $o.DN -Server $report.LdapServer
                $done++
                $o.Orphan  = $false
                $o.Verdict = 'removed'
                Write-IcLog "Deleted $($o.DisplayName) [$($o.DN)]" -Level OK
                Write-IcResult -Item $o.DN -Status Changed -Detail "deleted pae-VM $($o.DisplayName)" | Out-Null
            } catch {
                $failed++
                Write-IcLog "Delete failed for $($o.DN): $($_.Exception.Message)" -Level ERROR
                Write-IcResult -Item $o.DN -Status Fail -Detail $_.Exception.Message | Out-Null
                $left = $chosen.Count - $i - 1
                if ($left -gt 0 -and -not (Read-IcYesNo -Prompt "Continue with the remaining $left record(s)?" -Default $false)) {
                    Write-IcLog "Stopped; $left record(s) not attempted." -Level WARN
                    break
                }
            }
        }

        $level = if ($failed) { 'WARN' } else { 'OK' }
        Write-IcLog "pae-VM removal: $done deleted, $failed failed, $($chosen.Count - $done - $failed) not attempted." -Level $level
        if ($pools.Count -gt 0) { Write-IcLog "Next: re-enable provisioning on $($pools -join ', ')." -Level INFO }
        Write-IcLog 'Next: run horizondbchk --scanMachines (menu 10), check the pools in Horizon Console, and remove computer accounts for the deleted machines that are still in Active Directory.' -Level INFO
    }
}
