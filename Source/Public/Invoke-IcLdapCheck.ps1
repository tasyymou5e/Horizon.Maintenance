function Invoke-IcLdapCheck {
    <#
      Read-only health look at the local ADAM (AD LDS) instance that holds the
      Horizon configuration: bind to RootDSE, count the interesting object
      classes, and export the machine (pae-VM) entries for cross-referencing
      against vCenter and the REST inventory.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'LdapCheck' -Body {
        $server = Read-IcLine -Prompt 'ADAM host:port' -Default 'localhost:389'
        $rootDseOk = $false
        $contexts  = @()

        try {
            $rootDse = [ADSI]"LDAP://$server/RootDSE"
            $contexts = @($rootDse.namingContexts)
            $rootDseOk = $true
            Write-IcLog "Bound to LDAP://$server/RootDSE" -Level OK
            Write-IcLog ("Naming contexts: " + ($contexts -join '; ')) -Level INFO
            Write-IcResult -Item 'ADAM bind' -Status Pass -Detail "$server; contexts: $($contexts -join '; ')" | Out-Null
        } catch {
            Write-IcLog "Cannot bind to LDAP://$server/RootDSE : $($_.Exception.Message)" -Level ERROR
            Write-IcLog 'The Horizon ADAM (AD LDS) instance service must be running, and you must run this on a Connection Server.' -Level INFO
            Write-IcResult -Item 'ADAM bind' -Status Fail -Detail $_.Exception.Message | Out-Null
            return
        }

        if (-not $rootDseOk) { return }

        # Exactly one DC=vdi context, or no counts and no export. Falling back
        # to "the first context" could count and export the wrong partition.
        $vdiMatches = @($contexts | Where-Object { $_ -match (Get-IcPattern -Name 'VdiNamingContext') })
        $vdiContext = if ($vdiMatches.Count -eq 1) { [string]$vdiMatches[0] } else { $null }
        if ($vdiContext) {
            Write-IcLog "Using naming context: $vdiContext" -Level INFO
        } else {
            Write-IcLog ("Expected one Horizon naming context (DC=vdi,DC=vmware,DC=int or DC=vdi,DC=horizon,DC=internal); found {0}. Skipping the object counts and the machine export." -f $vdiMatches.Count) -Level WARN
            Write-IcResult -Item 'ADAM naming context' -Status Warn -Detail ("{0} DC=vdi context(s) among: {1}" -f $vdiMatches.Count, ($contexts -join '; ')) | Out-Null
        }

        if ($vdiContext) {
            $classes = @(
                @{ Class = 'pae-VM';                 Meaning = 'machine / VM entries'            }
                @{ Class = 'pae-DesktopApplication'; Meaning = 'desktop pools and applications'  }
                @{ Class = 'pae-Farm';               Meaning = 'RDS farms'                       }
                @{ Class = 'pae-Server';             Meaning = 'server entries'                  }
                @{ Class = 'pae-ServerGroup';        Meaning = 'server groups / pods'            }
                @{ Class = 'pae-VDMProperties';      Meaning = 'global configuration objects'    }
            )

            $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$server/$vdiContext")
            foreach ($c in $classes) {
                $searcher = $null; $found = $null
                try {
                    $searcher = New-Object System.DirectoryServices.DirectorySearcher($entry)
                    $searcher.Filter    = "(objectClass=$($c.Class))"
                    $searcher.PageSize  = 1000
                    $searcher.SizeLimit = 0
                    $searcher.PropertiesToLoad.Add('cn') | Out-Null
                    $found = $searcher.FindAll()
                    $count = $found.Count
                    Write-IcLog ('{0,-24} {1,6}  ({2})' -f $c.Class, $count, $c.Meaning) -Level INFO
                    Write-IcResult -Item "ldap: $($c.Class)" -Status Info -Detail "$count ($($c.Meaning))" | Out-Null
                } catch {
                    Write-IcLog "Query for $($c.Class) failed: $($_.Exception.Message)" -Level WARN
                } finally {
                    if ($null -ne $found) { $found.Dispose() }
                    if ($searcher) { $searcher.Dispose() }
                }
            }

            # Export machine entries - the authoritative list to compare against vCenter.
            $searcher = $null; $results = $null
            try {
                $searcher = New-Object System.DirectoryServices.DirectorySearcher($entry)
                $searcher.Filter    = '(objectClass=pae-VM)'
                $searcher.PageSize  = 1000
                $searcher.SizeLimit = 0
                foreach ($p in 'cn','distinguishedname','whencreated','pae-displayname','pae-vmpath','pae-servername','pae-dirtyfornewsessions') {
                    $searcher.PropertiesToLoad.Add($p) | Out-Null
                }
                $results = $searcher.FindAll()
                $rows = foreach ($r in $results) {
                    $get = {
                        param($name)
                        if ($r.Properties.Contains($name) -and $r.Properties[$name].Count -gt 0) { [string]$r.Properties[$name][0] } else { '' }
                    }
                    [pscustomobject]@{
                        Cn          = & $get 'cn'
                        DisplayName = & $get 'pae-displayname'
                        VmPath      = & $get 'pae-vmpath'
                        ServerName  = & $get 'pae-servername'
                        WhenCreated = & $get 'whencreated'
                        Dn          = & $get 'distinguishedname'
                    }
                }

                $rows = @($rows)
                if ($rows.Count -gt 0) {
                    $csv = Join-Path $script:Ctx.Dirs.Results ('ldap-machines_{0}.csv' -f $script:Ctx.Stamp)
                    $rows | Sort-Object Cn | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding utf8
                    Write-IcLog "Exported $($rows.Count) machine entries to $csv" -Level OK
                    Write-IcResult -Item 'ldap machine export' -Status Pass -Detail "$($rows.Count) rows -> $csv" | Out-Null
                } else {
                    Write-IcLog 'No pae-VM entries found (an empty or app-only pod).' -Level INFO
                }
            } catch {
                Write-IcLog "Machine entry export failed: $($_.Exception.Message)" -Level WARN
            } finally {
                if ($null -ne $results) { $results.Dispose() }
                if ($searcher) { $searcher.Dispose() }
                $entry.Dispose()
            }
        }

        # Replication health across Connection Servers, if repadmin is available.
        $repadmin = Get-Command 'repadmin.exe' -ErrorAction SilentlyContinue
        if ($repadmin) {
            Write-IcLog 'Checking ADAM replication with repadmin...' -Level INFO
            $res = Invoke-IcTool -Label 'repadmin_showrepl' -FilePath $repadmin.Source -ArgumentList @('/showrepl', $server)
            if ($res.OutputText -match (Get-IcPattern -Name 'GeneralFailure')) {
                Write-IcLog 'repadmin reported errors - review the process log.' -Level WARN
                Write-IcResult -Item 'ADAM replication' -Status Warn -Detail $res.LogPath | Out-Null
            } elseif ($res.Succeeded) {
                Write-IcResult -Item 'ADAM replication' -Status Pass -Detail $res.LogPath | Out-Null
            } else {
                Write-IcResult -Item 'ADAM replication' -Status Info -Detail "repadmin exit $($res.ExitCode)" | Out-Null
            }
        } else {
            Write-IcLog 'repadmin.exe not present (RSAT AD DS tools) - skipping the replication check.' -Level DEBUG
        }
    }
}
