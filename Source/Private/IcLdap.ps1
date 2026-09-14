<#
  Direct reads from the Horizon ADAM (AD LDS) instance: naming context,
  this pod's client UUID, and machine-name lookups.
#>

function Get-IcVdiNamingContext {
    <#
      The Horizon ADAM partition picked by name from RootDSE: the one naming
      context that matches the VdiNamingContext pattern (DC=vdi,DC=vmware,DC=int,
      or DC=vdi,DC=horizon,DC=internal from Horizon 2503). $null when none or
      more than one matches; it never falls back to some other context. Code
      that changes ADAM uses Resolve-IcHorizonNamingContext instead, which
      checks what the partition holds rather than what it is called.
    #>
    [CmdletBinding()]
    param([string]$Server = 'localhost:389')

    $rootDse = Get-IcRootDse -Server $Server
    if (-not $rootDse) { return $null }

    $vdi = @($rootDse.NamingContexts | Where-Object { $_ -match (Get-IcPattern -Name 'VdiNamingContext') })
    if ($vdi.Count -eq 1) { return $vdi[0] }
    if ($vdi.Count -eq 0) {
        Write-IcLog ("No Horizon naming context (DC=vdi,...) on {0}. Contexts: {1}" -f $Server, ($rootDse.NamingContexts -join '; ')) -Level DEBUG
    } else {
        Write-IcLog ("More than one DC=vdi naming context on {0}; not picking one: {1}" -f $Server, ($vdi -join '; ')) -Level WARN
    }
    return $null
}

function Get-IcClientUuid {
    <#
      The utilities' -clientId wants this pod's client UUID, which the Omnissa
      guide says to read with ADSI Edit from the pae-GUID attribute of
      CN=Common,OU=Global,OU=Properties,<vdi naming context>. Read it over LDAP
      instead so the operator does not have to go hunting in ADSI Edit.
    #>
    [CmdletBinding()]
    param([string]$Server = 'localhost:389')

    $vdi = Get-IcVdiNamingContext -Server $Server
    if (-not $vdi) {
        Write-IcLog 'No ADAM naming context available - cannot read the client UUID here.' -Level DEBUG
        return $null
    }

    $dn = "CN=Common,OU=Global,OU=Properties,$vdi"
    try {
        $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$dn")
        $guid  = $null
        if ($entry.Properties.Contains('pae-GUID') -and $entry.Properties['pae-GUID'].Count -gt 0) {
            $raw = $entry.Properties['pae-GUID'][0]
            if ($raw -is [byte[]]) { $guid = ([guid]::new($raw)).ToString() } else { $guid = ([string]$raw).Trim('{','}') }
        }
        $entry.Dispose()
        if ($guid) {
            Write-IcLog "Client UUID read from $dn" -Level DEBUG
            return $guid
        }
        Write-IcLog "$dn has no pae-GUID value." -Level DEBUG
    } catch {
        Write-IcLog "Could not read pae-GUID from $dn : $($_.Exception.Message)" -Level DEBUG
    }
    return $null
}

function Get-IcLdapMachineName {
    <# Machine (pae-VM) names straight out of the local ADAM instance. #>
    [CmdletBinding()]
    param([string]$Server = 'localhost:389')

    $names = [System.Collections.Generic.List[string]]::new()
    $ctx = Get-IcVdiNamingContext -Server $Server
    if (-not $ctx) {
        Write-IcLog "Could not read machine names from ADAM: no single Horizon naming context on $Server." -Level WARN
        return @()
    }

    $entry = $null; $searcher = $null; $results = $null
    try {
        $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$ctx")
        $searcher = New-Object System.DirectoryServices.DirectorySearcher($entry)
        $searcher.Filter    = '(objectClass=pae-VM)'
        $searcher.PageSize  = 1000
        $searcher.SizeLimit = 0
        $searcher.PropertiesToLoad.Add('cn') | Out-Null
        $searcher.PropertiesToLoad.Add('pae-displayname') | Out-Null

        $results = $searcher.FindAll()
        foreach ($r in $results) {
            foreach ($p in 'pae-displayname','cn') {
                if ($r.Properties.Contains($p) -and $r.Properties[$p].Count -gt 0) {
                    $names.Add([string]$r.Properties[$p][0])
                }
            }
        }
    } catch {
        Write-IcLog "Could not read machine names from ADAM: $($_.Exception.Message)" -Level WARN
    } finally {
        if ($null -ne $results) { $results.Dispose() }
        if ($searcher) { $searcher.Dispose() }
        if ($entry)    { $entry.Dispose() }
    }
    return $names.ToArray()
}
