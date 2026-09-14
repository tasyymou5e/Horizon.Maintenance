function Invoke-IcOrphanReport {
    <#
      Report-only cross-reference between vCenter and Horizon. Deletion is
      deliberately NOT done here: internal cp-* objects must go through
      iccleanup, and desktop VMs through the pool or horizondbchk.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'OrphanReport' -Body {
        $mod = Get-Module -ListAvailable -Name 'VMware.VimAutomation.Core','VCF.PowerCLI.VimAutomation.Core' -ErrorAction SilentlyContinue |
               Select-Object -First 1
        if (-not $mod) {
            Write-IcLog 'PowerCLI is not installed, so vCenter cannot be queried.' -Level ERROR
            Write-IcLog 'Install it with:  Install-Module VMware.PowerCLI -Scope CurrentUser' -Level INFO
            Write-IcLog 'Until then, use the iccleanup list (menu item 6) for the internal-object inventory.' -Level INFO
            Write-IcResult -Item 'orphan report' -Status Skipped -Detail 'PowerCLI not installed' | Out-Null
            return
        }

        try {
            Import-Module $mod.Name -ErrorAction Stop
            Write-IcLog "Loaded $($mod.Name) $($mod.Version)" -Level DEBUG
        } catch {
            Write-IcLog "Could not load PowerCLI: $($_.Exception.Message)" -Level ERROR
            return
        }

        $vc   = Read-IcLine -Prompt 'vCenter Server FQDN' -Default ([string]$script:Ctx.Config.VCenterServer)
        $cred = Get-IcCredential -Message "vCenter credential for $vc" -UserName ([string]$script:Ctx.Config.VCenterUser)
        if (-not $cred) { Write-IcLog 'No vCenter credential supplied.' -Level WARN; return }

        $script:Ctx.Config.VCenterServer = $vc
        $script:Ctx.Config.VCenterUser   = $cred.UserName

        $viServer = $null
        try {
            try {
                Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Confirm:$false -Scope Session -ErrorAction SilentlyContinue | Out-Null
            } catch { }

            Write-IcLog "Connecting to vCenter $vc ..." -Level INFO
            $viServer = Connect-VIServer -Server $vc -Credential $cred -ErrorAction Stop
            Write-IcLog "Connected to $($viServer.Name) (version $($viServer.Version))" -Level OK

            $ldapNames = @(Get-IcLdapMachineName)
            Write-IcLog "$($ldapNames.Count) machine name(s) read from ADAM for cross-reference" -Level INFO
            $ldapSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($n in $ldapNames) { [void]$ldapSet.Add($n) }

            Write-IcLog 'Enumerating VMs in vCenter (this can take a while on a large inventory)...' -Level INFO
            $allVms = @(Get-VM -ErrorAction Stop)
            Write-IcLog "$($allVms.Count) VM(s) in $vc" -Level INFO

            $ageDays = [int]$script:Ctx.Config.OrphanAgeDays
            $cutoff  = (Get-Date).AddDays(-$ageDays)

            $rows = foreach ($vm in $allVms) {
                $isInternal = $vm.Name -match (Get-IcPattern -Name 'InternalVmNameAnchored')
                $inLdap     = $ldapSet.Contains($vm.Name)
                if (-not $isInternal -and $inLdap) { continue }   # a normal, known desktop

                $created = $null
                try { $created = $vm.ExtensionData.Config.CreateDate } catch { }

                $folder = ''
                try { $folder = $vm.Folder.Name } catch { }

                $verdict =
                    if ($isInternal) {
                        'internal instant-clone object - compare against the iccleanup list; delete only via iccleanup'
                    } elseif ($created -and $created -gt $cutoff) {
                        "not in ADAM but created less than $ageDays day(s) ago - probably still provisioning"
                    } else {
                        'not in ADAM - candidate orphaned desktop, verify before removing'
                    }

                [pscustomobject]@{
                    VmName      = $vm.Name
                    PowerState  = $vm.PowerState
                    Folder      = $folder
                    Created     = if ($created) { $created.ToString('s') } else { '' }
                    IsInternal  = $isInternal
                    InAdam      = $inLdap
                    Verdict     = $verdict
                }
            }
            $rows = @($rows)

            if ($rows.Count -eq 0) {
                Write-IcLog 'Every VM in vCenter has a matching Horizon record, and no internal cp-* objects are present.' -Level OK
                Write-IcResult -Item 'orphan report' -Status Pass -Detail 'nothing to review' | Out-Null
                return
            }

            $csv = Join-Path $script:Ctx.Dirs.Results ('orphan-candidates_{0}.csv' -f $script:Ctx.Stamp)
            $rows | Sort-Object IsInternal, VmName | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding utf8

            $internal = @($rows | Where-Object { $_.IsInternal })
            $desktops = @($rows | Where-Object { -not $_.IsInternal })

            Write-Host ''
            Write-IcLog "$($internal.Count) internal cp-* object(s) and $($desktops.Count) unmatched desktop VM(s)" -Level WARN
            foreach ($r in ($rows | Select-Object -First 30)) {
                Write-IcLog ('  {0,-40} {1,-10} {2}' -f $r.VmName, $r.PowerState, $r.Verdict) -Level INFO
            }
            if ($rows.Count -gt 30) { Write-IcLog "  ... and $($rows.Count - 30) more (see the CSV)" -Level INFO }

            Write-IcLog "Report: $csv" -Level OK
            Write-IcResult -Item 'orphan candidates' -Status Warn `
                           -Detail "$($internal.Count) internal, $($desktops.Count) unmatched desktops -> $csv" | Out-Null

            Write-Host ''
            Write-IcLog 'This report never deletes anything. Next steps:' -Level INFO
            Write-IcLog '  cp-* internal objects  -> menu item 5/6 (iccleanup list, then delete the right index)' -Level INFO
            Write-IcLog '  unmatched desktop VMs  -> confirm the pool is really gone, then remove in vCenter' -Level INFO
            Write-IcLog '  stale Horizon records  -> menu item 10 (--scanMachines, then --removeMachine)' -Level INFO
        } catch {
            Write-IcLog "vCenter query failed: $($_.Exception.Message)" -Level ERROR
            Write-IcResult -Item 'orphan report' -Status Fail -Detail $_.Exception.Message | Out-Null
        } finally {
            if ($viServer) {
                try { Disconnect-VIServer -Server $viServer -Confirm:$false -ErrorAction SilentlyContinue } catch { }
                Write-IcLog 'Disconnected from vCenter.' -Level DEBUG
            }
        }
    }
}
