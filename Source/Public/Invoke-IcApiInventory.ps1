function Invoke-IcApiInventory {
    <#
      Pull pods, pools, machines and component health from the REST API, write
      CSV/JSON reports, and single out the machines that need attention.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'ApiInventory' -Body {
        if (-not (Connect-IcHorizonApi)) { return }

        try {
            # --- component health -------------------------------------------
            $cs = Invoke-IcApiGet -PathTemplate 'monitor/{v}/connection-servers' -Versions @('v2','v1','v3') -NoPaging
            foreach ($s in $cs) {
                $name   = Get-IcProp $s @('name','id') 'unknown'
                $status = Get-IcProp $s @('status','state') 'unknown'
                $lvl    = if ($status -match (Get-IcPattern -Name 'HealthyState')) { 'OK' } else { 'WARN' }
                Write-IcLog ("connection server {0,-28} {1}" -f $name, $status) -Level $lvl
                Write-IcResult -Item "connection server: $name" -Status $(if ($lvl -eq 'OK') { 'Pass' } else { 'Warn' }) -Detail "status=$status" | Out-Null
            }

            $vcs = Invoke-IcApiGet -PathTemplate 'monitor/{v}/virtual-centers' -Versions @('v2','v1','v3') -NoPaging
            foreach ($v in $vcs) {
                $name   = Get-IcProp $v @('name','id') 'unknown'
                $status = Get-IcProp $v @('status','state') 'unknown'
                $lvl    = if ($status -match (Get-IcPattern -Name 'HealthyVcState')) { 'OK' } else { 'WARN' }
                Write-IcLog ("vCenter {0,-35} {1}" -f $name, $status) -Level $lvl
                Write-IcResult -Item "vCenter: $name" -Status $(if ($lvl -eq 'OK') { 'Pass' } else { 'Warn' }) -Detail "status=$status" | Out-Null
            }

            # --- pools -------------------------------------------------------
            $pools = Invoke-IcApiGet -PathTemplate 'inventory/{v}/desktop-pools' -Versions @('v6','v5','v4','v3','v2','v1')
            $poolRows = foreach ($p in $pools) {
                [pscustomobject]@{
                    Id             = Get-IcProp $p @('id')
                    Name           = Get-IcProp $p @('name','display_name')
                    DisplayName    = Get-IcProp $p @('display_name','name')
                    Type           = Get-IcProp $p @('type','desktop_pool_type')
                    Source         = Get-IcProp $p @('source','supported_display_protocols_source')
                    Enabled        = Get-IcProp $p @('enabled') 'n/a'
                    Provisioning   = Get-IcProp $p @('provisioning_enabled','enable_provisioning') 'n/a'
                    ImageState     = Get-IcProp $p @('pending_image_state','image_state') ''
                    AccessGroup    = Get-IcProp $p @('access_group_id','access_group') ''
                }
            }
            $poolRows = @($poolRows)
            if ($poolRows.Count -gt 0) {
                $csv = Join-Path $script:Ctx.Dirs.Results ('api-pools_{0}.csv' -f $script:Ctx.Stamp)
                $poolRows | Sort-Object Name | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding utf8
                Write-IcLog "$($poolRows.Count) desktop pool(s) -> $csv" -Level OK
                Write-IcResult -Item 'desktop pools' -Status Info -Detail "$($poolRows.Count) -> $csv" | Out-Null

                $disabled = @($poolRows | Where-Object { "$($_.Enabled)" -eq 'False' -or "$($_.Provisioning)" -eq 'False' })
                foreach ($d in $disabled) {
                    Write-IcLog "pool '$($d.Name)' enabled=$($d.Enabled) provisioning=$($d.Provisioning)" -Level WARN
                    Write-IcResult -Item "pool: $($d.Name)" -Status Warn -Detail "enabled=$($d.Enabled) provisioning=$($d.Provisioning)" | Out-Null
                }
            } else {
                Write-IcLog 'No desktop pools returned.' -Level WARN
            }

            # --- machines ----------------------------------------------------
            $machines = Invoke-IcApiGet -PathTemplate 'inventory/{v}/machines' -Versions @('v3','v2','v1','v4','v5')
            $poolById = @{}
            foreach ($p in $poolRows) { if ($p.Id) { $poolById[[string]$p.Id] = $p.Name } }

            $machineRows = foreach ($m in $machines) {
                $poolId = [string](Get-IcProp $m @('desktop_pool_id','pool_id'))
                [pscustomobject]@{
                    Name        = Get-IcProp $m @('name','machine_name','dns_name')
                    State       = Get-IcProp $m @('state','operation_state')
                    PoolId      = $poolId
                    PoolName    = if ($poolId -and $poolById.ContainsKey($poolId)) { $poolById[$poolId] } else { '' }
                    User        = Get-IcProp $m @('user_id','assigned_user_id','session_user_id')
                    AgentVersion= Get-IcProp $m @('agent_version')
                    Type        = Get-IcProp $m @('type','managed_machine_type')
                    Id          = Get-IcProp $m @('id')
                }
            }
            $machineRows = @($machineRows)

            if ($machineRows.Count -gt 0) {
                $csv = Join-Path $script:Ctx.Dirs.Results ('api-machines_{0}.csv' -f $script:Ctx.Stamp)
                $machineRows | Sort-Object Name | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding utf8
                Write-IcLog "$($machineRows.Count) machine(s) -> $csv" -Level OK

                Write-Host ''
                Write-Host '    Machines by state' -ForegroundColor White
                Write-Host ('    ' + ('-' * 60)) -ForegroundColor DarkGray
                foreach ($g in ($machineRows | Group-Object State | Sort-Object Count -Descending)) {
                    $bad = $g.Name -match (Get-IcPattern -Name 'ProblemStateGroup')
                    Write-Host ('    {0,-40} {1,5}' -f $g.Name, $g.Count) -ForegroundColor $(if ($bad) { 'Yellow' } else { 'Green' })
                    Write-IcResult -Item "machine state: $($g.Name)" -Status $(if ($bad) { 'Warn' } else { 'Info' }) -Detail "$($g.Count) machine(s)" | Out-Null
                }

                $problem = @($machineRows | Where-Object {
                    $_.State -match (Get-IcPattern -Name 'ProblemMachineState')
                })

                if ($problem.Count -gt 0) {
                    $pcsv = Join-Path $script:Ctx.Dirs.Results ('api-problem-machines_{0}.csv' -f $script:Ctx.Stamp)
                    $ptxt = Join-Path $script:Ctx.Dirs.Results ('api-problem-machines_{0}.txt' -f $script:Ctx.Stamp)
                    $problem | Sort-Object PoolName, Name | Export-Csv -LiteralPath $pcsv -NoTypeInformation -Encoding utf8
                    $problem | ForEach-Object { $_.Name } | Set-Content -LiteralPath $ptxt -Encoding utf8

                    Write-Host ''
                    Write-IcLog "$($problem.Count) machine(s) need attention:" -Level WARN
                    foreach ($m in ($problem | Select-Object -First 25)) {
                        Write-IcLog ('  {0,-34} {1,-28} {2}' -f $m.Name, $m.State, $m.PoolName) -Level INFO
                    }
                    if ($problem.Count -gt 25) { Write-IcLog "  ... and $($problem.Count - 25) more (see the CSV)" -Level INFO }

                    Write-IcResult -Item 'problem machines' -Status Warn -Detail "$($problem.Count) -> $pcsv" | Out-Null
                    Write-Host ''
                    Write-IcLog "Name-only list for bulk repair: $ptxt" -Level INFO
                    Write-IcLog "Feed it to menu item 10 -> 8 (remove MANY machines from a list) after a --scanMachines pass." -Level INFO

                    $deleting = @($problem | Where-Object { $_.State -match (Get-IcPattern -Name 'DeletingState') })
                    if ($deleting.Count -gt 0) {
                        Write-IcLog "$($deleting.Count) of those are stuck in the Deleting state. --scanMachines does NOT remove machines in that state." -Level WARN
                        Write-IcLog 'Deal with them from the vCenter side first: menu item 12 (orphan report), then iccleanup (items 5-7) for the internal cp-* objects.' -Level INFO
                    }
                } else {
                    Write-IcLog 'No machines in an error or transitional state.' -Level OK
                    Write-IcResult -Item 'problem machines' -Status Pass -Detail 'none' | Out-Null
                }

                # ADAM vs API cross-check: a strong hint at database drift.
                $ldapCsv = Get-ChildItem -LiteralPath $script:Ctx.Dirs.Results -Filter 'ldap-machines_*.csv' -ErrorAction SilentlyContinue |
                           Sort-Object LastWriteTime -Descending | Select-Object -First 1
                if ($ldapCsv) {
                    $ldapCount = @(Import-Csv -LiteralPath $ldapCsv.FullName).Count
                    $delta = $ldapCount - $machineRows.Count
                    $lvl = if ([math]::Abs($delta) -gt 0) { 'WARN' } else { 'OK' }
                    Write-IcLog "ADAM pae-VM entries: $ldapCount, API machines: $($machineRows.Count), difference: $delta" -Level $lvl
                    Write-IcResult -Item 'ADAM vs API machine count' -Status $(if ($lvl -eq 'OK') { 'Pass' } else { 'Warn' }) `
                                   -Detail "ldap=$ldapCount api=$($machineRows.Count) delta=$delta" | Out-Null
                }
            } else {
                Write-IcLog 'No machines returned by the API.' -Level WARN
            }

            # --- farms and sessions -----------------------------------------
            $farms = Invoke-IcApiGet -PathTemplate 'inventory/{v}/farms' -Versions @('v3','v2','v1')
            if ($farms.Count -gt 0) {
                Write-IcLog "$($farms.Count) RDS farm(s)" -Level INFO
                Write-IcResult -Item 'RDS farms' -Status Info -Detail "$($farms.Count)" | Out-Null
            }

            $sessions = Invoke-IcApiGet -PathTemplate 'inventory/{v}/sessions' -Versions @('v2','v1','v3')
            if ($sessions.Count -gt 0) {
                Write-IcLog "$($sessions.Count) active session(s)" -Level INFO
                Write-IcResult -Item 'active sessions' -Status Info -Detail "$($sessions.Count)" | Out-Null
                Write-IcLog 'Consider running destructive maintenance outside business hours while sessions are live.' -Level WARN
            }

            # --- raw json snapshot -------------------------------------------
            $json = Join-Path $script:Ctx.Dirs.Results ('api-inventory_{0}.json' -f $script:Ctx.Stamp)
            [pscustomobject]@{
                CapturedAt        = (Get-Date).ToString('u')
                Server            = $script:Ctx.Api.Server
                ConnectionServers = $cs
                VirtualCenters    = $vcs
                Pools             = $poolRows
                Machines          = $machineRows
                FarmCount         = $farms.Count
                SessionCount      = $sessions.Count
            } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $json -Encoding utf8
            Write-IcLog "Full inventory snapshot: $json" -Level OK
        } finally {
            Disconnect-IcHorizonApi
        }
    }
}
