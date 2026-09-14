function Invoke-IcParentVmMenu {
    <#
      Sub-menu for patching and upgrading ESXi hosts that run instant clones:
      the Disable ParentVMs guidance, a parent VM host report, IcMaint.cmd ON
      and OFF across a host list, and the KB 80369 cluster opt-out attribute.
    #>
    [CmdletBinding()] param()

    while ($true) {
        Write-Host ''
        Write-Host '  Parent VM and ESXi host maintenance' -ForegroundColor White
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '    1  How to disable parent VMs (Console, IcMaint, KB 80369)'
        Write-Host '    2  Host report: parent VMs and maintenance annotations   (PowerCLI, CSV)'
        Write-Host '    3  Drain parent VMs from host(s)      IcMaint -maintenance ON   [destructive]' -ForegroundColor Yellow
        Write-Host '    4  Return host(s) to service          IcMaint -maintenance OFF'
        Write-Host '    5  Set or clear InstantClone.SkipMaintenance on a cluster   (PowerCLI)' -ForegroundColor Yellow
        Write-Host '    0  Back'
        Write-Host ''

        $choice = Read-IcLine -Prompt 'Selection' -Default '0'
        switch ($choice) {

            '1' {
                Show-IcParentVmGuidance
                Show-IcIcMaintSummary
                Wait-IcKey
            }

            '2' {
                Invoke-IcTask -Name 'ParentVmReport' -Body {
                    $vi = Connect-IcParentVmVCenter -Purpose 'Parent VM host report'
                    if (-not $vi) { return }
                    try {
                        $cluster = Read-IcLine -Prompt 'Cluster name (blank = every cluster)' -AllowEmpty
                        $rows = @(Get-IcParentVmHostReport -Server $vi -ClusterName $cluster)
                        if ($rows.Count -eq 0) {
                            Write-IcLog 'No hosts found.' -Level WARN
                            Write-IcResult -Item 'Parent VM host report' -Status Warn -Detail 'no hosts' | Out-Null
                            return
                        }
                        $rows | Format-Table -AutoSize | Out-String | Write-Host
                        $csv = Join-Path $script:Ctx.Dirs.Results ('parentvm-hosts_{0}.csv' -f $script:Ctx.Stamp)
                        $rows | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding utf8
                        $withParents = @($rows | Where-Object { $_.ParentVmCount -gt 0 }).Count
                        Write-IcResult -Item 'Parent VM host report' -Status Info `
                                       -Detail "$($rows.Count) host(s), $withParents with parent VMs -> $csv" | Out-Null
                    } catch {
                        Write-IcLog "Host report failed: $($_.Exception.Message)" -Level ERROR
                        Write-IcResult -Item 'Parent VM host report' -Status Fail -Detail $_.Exception.Message | Out-Null
                    } finally {
                        Disconnect-IcParentVmVCenter -Server $vi
                    }
                }
                Wait-IcKey
            }

            '3' {
                Invoke-IcTask -Name 'ParentVmDrain' -Body {
                    if (-not (Test-IcIcMaintPresent)) { return }
                    Show-IcIcMaintSummary
                    $conn  = Read-IcIcMaintConnection
                    $hosts = @(Read-IcParentVmHostList -Mode ON)
                    if ($hosts.Count -eq 0) {
                        Write-IcLog 'No hosts to process.' -Level WARN
                        return
                    }
                    Write-IcLog ('Hosts: ' + ($hosts -join ', ')) -Level INFO
                    $ok = Confirm-IcDestructive -Action 'IcMaint.cmd -maintenance ON (remove instant-clone parent VMs)' `
                                                -Target ('{0} host(s) via {1}: {2}' -f $hosts.Count, $conn.VCenter, ($hosts -join ', ')) `
                                                -Impact 'Horizon removes the cp-parent VMs from these hosts and places no new ones there until maintenance is turned OFF.' `
                                                -Phrase 'DISABLE'
                    if (-not $ok) { return }
                    Invoke-IcIcMaintBatch -VCenter $conn.VCenter -User $conn.User -HostName $hosts -Mode ON -SkipCertVeri:$conn.SkipCertVeri | Out-Null
                    Write-IcLog 'Run option 4 (OFF) for each host once patching is finished.' -Level WARN
                }
                Wait-IcKey
            }

            '4' {
                Invoke-IcTask -Name 'ParentVmRestore' -Body {
                    if (-not (Test-IcIcMaintPresent)) { return }
                    $conn  = Read-IcIcMaintConnection
                    $hosts = @(Read-IcParentVmHostList -Mode OFF)
                    if ($hosts.Count -eq 0) {
                        Write-IcLog 'No hosts to process.' -Level WARN
                        return
                    }
                    Write-IcLog ('Clearing InstantClone.Maintenance on: ' + ($hosts -join ', ')) -Level INFO
                    if (-not (Read-IcYesNo -Prompt 'Proceed?' -Default $true)) { return }
                    Invoke-IcIcMaintBatch -VCenter $conn.VCenter -User $conn.User -HostName $hosts -Mode OFF -SkipCertVeri:$conn.SkipCertVeri | Out-Null
                }
                Wait-IcKey
            }

            '5' {
                Invoke-IcTask -Name 'ParentVmSkipMaintenance' -Body {
                    $attr = 'InstantClone.SkipMaintenance'
                    $vi = Connect-IcParentVmVCenter -Purpose $attr
                    if (-not $vi) { return }
                    try {
                        $clusterName = Read-IcLine -Prompt 'Cluster name'
                        $cl = Get-Cluster -Server $vi -Name $clusterName -ErrorAction Stop
                        $current = Get-IcAnnotationValue -Entity $cl -Name $attr
                        Write-IcLog "Current $attr on ${clusterName}: '$current'" -Level INFO

                        $set = Read-IcYesNo -Prompt "Set $attr = 1 (exclude the cluster)? No clears it" -Default ($current -ne '1')
                        $value = if ($set) { '1' } else { '' }
                        $impact = if ($set) { 'Horizon skips instant-clone maintenance handling for every host in this cluster (KB 80369).' }
                                  else { 'Horizon resumes instant-clone maintenance handling for this cluster.' }
                        $ok = Confirm-IcDestructive -Action "set $attr = '$value'" -Target "cluster $clusterName" -Impact $impact
                        if (-not $ok) { return }

                        $ca = Get-CustomAttribute -Server $vi -Name $attr -ErrorAction SilentlyContinue | Select-Object -First 1
                        if (-not $ca) { $ca = New-CustomAttribute -Server $vi -Name $attr -TargetType Cluster -ErrorAction Stop }
                        Set-Annotation -Entity $cl -CustomAttribute $ca -Value $value -ErrorAction Stop | Out-Null
                        Write-IcResult -Item "$attr on $clusterName" -Status Changed -Detail "'$current' -> '$value'" | Out-Null
                    } catch {
                        Write-IcLog "Could not update ${attr}: $($_.Exception.Message)" -Level ERROR
                        Write-IcResult -Item $attr -Status Fail -Detail $_.Exception.Message | Out-Null
                    } finally {
                        Disconnect-IcParentVmVCenter -Server $vi
                    }
                }
                Wait-IcKey
            }

            '0' { return }

            default { Write-IcLog "Not a valid selection: '$choice'" -Level WARN }
        }
    }
}
