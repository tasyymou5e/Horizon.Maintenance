# Run-time discovery of the Horizon ADAM (AD LDS) layout.
#
# Nothing here assumes a partition name. The partition is the naming context
# that really holds OU=Servers and OU=Server Groups, whatever it is called
# (dc=vdi,dc=vmware,dc=int before 2503, dc=vdi,dc=horizon,dc=internal after).
# The schema check reads the live schema so a scan refuses to run, or runs
# report-only, when the classes and attributes it relies on are not there.

function Get-IcRootDse {
    [CmdletBinding()]
    param([string]$Server = 'localhost:389')

    $rootDse = $null
    try {
        $rootDse = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/RootDSE")
        $contexts = @($rootDse.Properties['namingContexts'] | ForEach-Object { [string]$_ })
        $schema   = [string](@($rootDse.Properties['schemaNamingContext']) | Select-Object -First 1)
        $config   = [string](@($rootDse.Properties['configurationNamingContext']) | Select-Object -First 1)
        return [pscustomobject]@{
            NamingContexts = $contexts
            Schema         = $schema
            Configuration  = $config
        }
    } catch {
        Write-IcLog "RootDSE lookup on $Server failed: $($_.Exception.Message)" -Level DEBUG
        return $null
    } finally {
        if ($rootDse) { $rootDse.Dispose() }
    }
}

function Test-IcLdapObject {
    # True when the DN exists. Errors other than "no such object" throw, so a
    # caller never mistakes an unreachable server for a missing object.
    [CmdletBinding()]
    param(
        [string]$Server = 'localhost:389',
        [Parameter(Mandatory)][string]$DistinguishedName
    )
    return [System.DirectoryServices.DirectoryEntry]::Exists("LDAP://$Server/$DistinguishedName")
}

function Resolve-IcHorizonNamingContext {
    [CmdletBinding()]
    param([string]$Server = 'localhost:389')

    $rootDse = Get-IcRootDse -Server $Server
    if (-not $rootDse) {
        Write-IcLog "Cannot read RootDSE on $Server. Run this on a Connection Server, elevated, with the Horizon ADAM instance running." -Level ERROR
        return $null
    }

    $skip = @($rootDse.Schema, $rootDse.Configuration | Where-Object { $_ })
    $candidates = @($rootDse.NamingContexts | Where-Object { $_ -and ($skip -notcontains $_) })

    $found = [System.Collections.Generic.List[string]]::new()
    try {
        foreach ($nc in $candidates) {
            if ((Test-IcLdapObject -Server $Server -DistinguishedName "OU=Servers,$nc") -and
                (Test-IcLdapObject -Server $Server -DistinguishedName "OU=Server Groups,$nc")) {
                $found.Add($nc)
            }
        }
    } catch {
        Write-IcLog "Checking the naming contexts on $Server failed: $($_.Exception.Message)" -Level ERROR
        return $null
    }

    if ($found.Count -eq 1) {
        Write-IcLog "Horizon partition (holds OU=Servers and OU=Server Groups): $($found[0])" -Level INFO
        return $found[0]
    }
    if ($found.Count -eq 0) {
        Write-IcLog ("No naming context on $Server holds both OU=Servers and OU=Server Groups. Contexts seen: {0}" -f ($candidates -join '; ')) -Level ERROR
        return $null
    }

    $vdi = @($found | Where-Object { $_ -match (Get-IcPattern -Name 'VdiNamingContext') })
    if ($vdi.Count -eq 1) {
        Write-IcLog "Horizon partition (holds OU=Servers and OU=Server Groups, named dc=vdi): $($vdi[0])" -Level INFO
        return $vdi[0]
    }
    Write-IcLog ("More than one naming context holds OU=Servers and OU=Server Groups; refusing to pick one: {0}" -f ($found -join '; ')) -Level ERROR
    return $null
}

function Get-IcAdamSchemaName {
    # Looks up lDAPDisplayNames in the schema partition. Returns a
    # case-insensitive hashtable of name -> 'class' | 'attribute' | 'other'
    # for the names that exist. Throws on any directory error.
    [CmdletBinding()]
    param(
        [string]$Server = 'localhost:389',
        [Parameter(Mandatory)][string]$SchemaNamingContext,
        [Parameter(Mandatory)][string[]]$Name
    )

    foreach ($n in $Name) {
        if ($n -notmatch '^[A-Za-z0-9-]+$') { throw "Invalid schema name '$n'." }
    }
    $filter = '(|' + (($Name | ForEach-Object { "(lDAPDisplayName=$_)" }) -join '') + ')'

    $map = [hashtable]::new([System.StringComparer]::OrdinalIgnoreCase)
    $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$SchemaNamingContext")
    $searcher = $null
    $results = $null
    try {
        $searcher = New-Object System.DirectoryServices.DirectorySearcher($entry)
        $searcher.Filter = $filter
        $searcher.SearchScope = [System.DirectoryServices.SearchScope]::OneLevel
        $searcher.PageSize = 1000
        [void]$searcher.PropertiesToLoad.Add('ldapdisplayname')
        [void]$searcher.PropertiesToLoad.Add('objectclass')
        $results = $searcher.FindAll()
        foreach ($r in $results) {
            $ldn = [string](@($r.Properties['ldapdisplayname']) | Select-Object -First 1)
            if (-not $ldn) { continue }
            $classes = @($r.Properties['objectclass'] | ForEach-Object { [string]$_ })
            $map[$ldn] = if ($classes -contains 'classSchema') { 'class' }
                         elseif ($classes -contains 'attributeSchema') { 'attribute' }
                         else { 'other' }
        }
    } finally {
        if ($null -ne $results) { $results.Dispose() }
        if ($searcher) { $searcher.Dispose() }
        $entry.Dispose()
    }
    return $map
}

function Get-IcAdamSchemaMaster {
    # fSMORoleOwner of the schema partition, for the log only. The cleanup
    # never changes the schema, so a missing value is not an error.
    [CmdletBinding()]
    param(
        [string]$Server = 'localhost:389',
        [Parameter(Mandatory)][string]$SchemaNamingContext
    )

    $entry = $null
    try {
        $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$SchemaNamingContext")
        return [string](@($entry.Properties['fSMORoleOwner']) | Select-Object -First 1)
    } catch {
        Write-IcLog "Reading fSMORoleOwner on $SchemaNamingContext failed: $($_.Exception.Message)" -Level DEBUG
        return $null
    } finally {
        if ($entry) { $entry.Dispose() }
    }
}

function Test-IcPaeVmSchema {
    # CanScan is false when pae-VM cannot be confirmed. Any other class or
    # attribute the scan reads that is missing becomes a reason, which makes
    # the report untrusted (removal refused).
    [CmdletBinding()]
    param([string]$Server = 'localhost:389')

    $classes    = @('pae-VM', 'pae-ServerPool')
    $attributes = @('cn', 'whenCreated', 'pae-DisplayName', 'ipHostNumber', 'pae-MOID', 'pae-VmPath', 'pae-MemberDN')

    $rootDse = Get-IcRootDse -Server $Server
    if (-not $rootDse) {
        Write-IcLog "Cannot read RootDSE on $Server, so the schema cannot be checked." -Level ERROR
        return @{ CanScan = $false; Reasons = @('RootDSE could not be read'); Missing = @() }
    }
    if (-not $rootDse.Schema) {
        Write-IcLog "RootDSE on $Server has no schemaNamingContext, so the schema cannot be checked." -Level ERROR
        return @{ CanScan = $false; Reasons = @('RootDSE has no schemaNamingContext'); Missing = @() }
    }

    try {
        $found = Get-IcAdamSchemaName -Server $Server -SchemaNamingContext $rootDse.Schema -Name ($classes + $attributes)
    } catch {
        Write-IcLog "Reading the schema at $($rootDse.Schema) failed: $($_.Exception.Message)" -Level ERROR
        return @{ CanScan = $false; Reasons = @('the schema could not be read'); Missing = @() }
    }

    $missing = [System.Collections.Generic.List[string]]::new()
    foreach ($c in $classes)    { if ($found[$c] -ne 'class')     { $missing.Add($c) } }
    foreach ($a in $attributes) { if ($found[$a] -ne 'attribute') { $missing.Add($a) } }

    $master = Get-IcAdamSchemaMaster -Server $Server -SchemaNamingContext $rootDse.Schema
    if ($master) { Write-IcLog "Schema master (fSMORoleOwner): $master" -Level INFO }
    else         { Write-IcLog 'Schema master (fSMORoleOwner) not readable; not needed for this cleanup.' -Level DEBUG }

    if ($missing -contains 'pae-VM') {
        Write-IcLog "The schema at $($rootDse.Schema) has no pae-VM class. This is not the layout this cleanup was written for; refusing to scan." -Level ERROR
        return @{ CanScan = $false; Reasons = @('the schema has no pae-VM class'); Missing = $missing.ToArray() }
    }

    $reasons = @()
    if ($missing.Count -gt 0) {
        Write-IcLog ("Schema is missing: {0}. The scan runs as a report only." -f ($missing -join ', ')) -Level WARN
        $reasons = @("the schema is missing $($missing -join ', ')")
    } else {
        Write-IcLog 'Schema check: pae-VM, pae-ServerPool and every attribute read are present.' -Level OK
    }
    return @{ CanScan = $true; Reasons = $reasons; Missing = $missing.ToArray() }
}

function ConvertFrom-IcLdapRange {
    # 'pae-memberdn;range=0-1499' -> Attribute, Low, High ('*' for the last chunk).
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    if ($Name -notmatch '^(?<attr>[^;]+);range=(?<low>\d+)-(?<high>\d+|\*)$') { return $null }
    return [pscustomobject]@{
        Attribute = $Matches['attr']
        Low       = [long]$Matches['low']
        High      = $Matches['high']
    }
}

function Read-IcLdapRangedValue {
    # AD LDS returns at most MaxValRange values of a multi-valued attribute in
    # one read and names the property 'attr;range=low-high'. This reads every
    # chunk until the server marks the last one with '*'.
    [CmdletBinding()]
    param(
        [string]$Server = 'localhost:389',
        [Parameter(Mandatory)][string]$DistinguishedName,
        [Parameter(Mandatory)][string]$Attribute
    )

    $values = [System.Collections.Generic.List[string]]::new()
    $low = 0
    for ($chunk = 0; $chunk -lt 10000; $chunk++) {
        $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$DistinguishedName")
        $searcher = $null
        try {
            $searcher = New-Object System.DirectoryServices.DirectorySearcher($entry)
            $searcher.Filter = '(objectClass=*)'
            $searcher.SearchScope = [System.DirectoryServices.SearchScope]::Base
            [void]$searcher.PropertiesToLoad.Add("$Attribute;range=$low-*")
            $r = $searcher.FindOne()
            if (-not $r) { throw "'$DistinguishedName' was not found." }

            $names = @($r.Properties.PropertyNames | ForEach-Object { [string]$_ })
            $ranged = $names | Where-Object { (ConvertFrom-IcLdapRange -Name $_).Attribute -eq $Attribute } | Select-Object -First 1
            if (-not $ranged) {
                $plain = $names | Where-Object { $_ -eq $Attribute } | Select-Object -First 1
                if ($plain) {
                    foreach ($v in $r.Properties[$plain]) { $values.Add([string]$v) }
                    return , $values.ToArray()
                }
                if ($chunk -eq 0) { return , $values.ToArray() }
                throw "Ranged read of $Attribute on '$DistinguishedName' stopped without a final chunk at value $low."
            }

            foreach ($v in $r.Properties[$ranged]) { $values.Add([string]$v) }
            $range = ConvertFrom-IcLdapRange -Name $ranged
            if ($range.High -eq '*') { return , $values.ToArray() }
            $low = [long]$range.High + 1
        } finally {
            if ($searcher) { $searcher.Dispose() }
            $entry.Dispose()
        }
    }
    throw "Ranged read of $Attribute on '$DistinguishedName' did not finish."
}

function Get-IcPaeVmPoolMemberValue {
    # pae-MemberDN values of one pool search result, following ranged
    # retrieval when the server split them.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Properties,
        [string]$Server = 'localhost:389',
        [Parameter(Mandatory)][string]$DistinguishedName
    )

    $names = if ($null -ne $Properties.PropertyNames) { @($Properties.PropertyNames) } else { @($Properties.Keys) }
    $names = @($names | ForEach-Object { [string]$_ })

    $plain = $names | Where-Object { $_ -eq 'pae-memberdn' } | Select-Object -First 1
    if ($plain) { return , @($Properties[$plain] | ForEach-Object { [string]$_ }) }

    $ranged = $names | Where-Object { (ConvertFrom-IcLdapRange -Name $_).Attribute -eq 'pae-memberdn' } | Select-Object -First 1
    if ($ranged) {
        $all = Read-IcLdapRangedValue -Server $Server -DistinguishedName $DistinguishedName -Attribute 'pae-memberdn'
        return , @($all)
    }
    return , @()
}
