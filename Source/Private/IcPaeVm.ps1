<#
  Orphaned machine records (pae-VM objects in ADAM): read, cross-reference
  against Horizon and vCenter, report, and remove after a backup.

  Based on Remove-HorizonOrphanPaeVM.ps1, with these changes:
    * Horizon paging follows HAS_MORE_RECORDS and falls back across API
      versions (Invoke-IcApiGet), instead of stopping on a short page.
    * The partition is found at run time: the naming context that holds
      OU=Servers and OU=Server Groups (IcAdamSchema.ps1), so both
      DC=vdi,DC=vmware,DC=int and DC=vdi,DC=horizon,DC=internal work.
    * The live schema is checked first: no pae-VM class means no scan; any
      other class or attribute missing means a report only.
    * LDAP rows are read with PropertiesToLoad; no DirectoryEntry is bound
      per result. pae-MemberDN is read in ranges when a pool is large.
    * Any number of vCenters can be added to one scan.
    * A scan whose Horizon or vCenter half failed or came back empty, or
      whose full visibility the operator did not confirm, is untrusted, and
      removal refuses to run from it.
    * A record created inside the OrphanAgeDays grace period (whenCreated is
      UTC) is never an orphan (it may still be provisioning).
    * Removal needs a fresh report, provisioning confirmed disabled on the
      affected pools, a typed phrase and a vdmexport backup that succeeded.
      It deletes one leaf pae-VM at a time and changes nothing else in ADAM.
      Dry-run and unattended runs never delete.
#>

function Get-IcShortName {
    <# First DNS label, lower-cased: 'VDI-001.corp.local' -> 'vdi-001'. #>
    [OutputType([string])]
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return '' }
    return ($Name.Trim() -split '\.')[0].ToLowerInvariant()
}

function Get-IcLdapFirstValue {
    <#
      First value of an attribute from a DirectorySearcher result's Properties,
      or from a plain hashtable (tests). '' when absent.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Properties,
        [Parameter(Mandatory)][string]$Name
    )

    if (-not $Properties.Contains($Name)) { return '' }
    $value = $Properties[$Name]
    if ($null -eq $value) { return '' }
    if ($value -is [string] -or $value -is [datetime]) { return $value }
    $first = @($value) | Select-Object -First 1
    if ($null -eq $first) { return '' }
    return $first
}

function ConvertTo-IcPaeVmRow {
    <# One pae-VM search result -> a flat row. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Properties)

    # whenCreated is a GeneralizedTime (UTC). DirectorySearcher hands it back
    # with Kind Unspecified; mark it UTC so it is compared with a UTC cutoff.
    $created = Get-IcLdapFirstValue $Properties 'whencreated'
    [pscustomobject]@{
        DN           = [string](Get-IcLdapFirstValue $Properties 'distinguishedname')
        CN           = [string](Get-IcLdapFirstValue $Properties 'cn')
        DisplayName  = [string](Get-IcLdapFirstValue $Properties 'pae-displayname')
        IpHostNumber = [string](Get-IcLdapFirstValue $Properties 'iphostnumber')
        MOID         = [string](Get-IcLdapFirstValue $Properties 'pae-moid')
        VmPath       = [string](Get-IcLdapFirstValue $Properties 'pae-vmpath')
        WhenCreated  = if ($created -is [datetime]) { [datetime]::SpecifyKind($created, [System.DateTimeKind]::Utc) } else { $null }
    }
}

function Get-IcPaeVmCandidateName {
    <#
      The short names a record can be matched on: display name, ipHostNumber,
      VM path leaf. An ipHostNumber that parses as an IP address is not a
      name and is skipped, so an address alone never makes a record "named".
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Row)

    $leaf = ''
    if ($Row.VmPath) { $leaf = @($Row.VmPath -split '[/\\]' | Where-Object { $_ })[-1] }

    $hostNumber = ([string]$Row.IpHostNumber).Trim()
    $address = $null
    if ($hostNumber -and [System.Net.IPAddress]::TryParse($hostNumber, [ref]$address)) { $hostNumber = '' }

    $names = foreach ($n in @($Row.DisplayName, $hostNumber, $leaf)) {
        $s = Get-IcShortName $n
        if ($s) { $s }
    }
    return [string[]]@($names | Select-Object -Unique)
}

function Read-IcPaeVmEntry {
    <#
      Every pae-VM directly under OU=Servers of the Horizon naming context.
      Returns the rows, or $null when ADAM could not be read (which is not
      the same thing as "there are none").
    #>
    [CmdletBinding()]
    param(
        [string]$Server = 'localhost:389',
        [string]$NamingContext
    )

    $vdi = if ($NamingContext) { $NamingContext } else { Resolve-IcHorizonNamingContext -Server $Server }
    if (-not $vdi) {
        Write-IcLog "Cannot find the Horizon partition on $Server. Run this on a Connection Server, elevated." -Level ERROR
        return $null
    }

    $base = "OU=Servers,$vdi"
    Write-IcLog "Reading pae-VM objects from LDAP://$Server/$base ..." -Level INFO
    $entry = $null; $searcher = $null; $results = $null
    try {
        $entry    = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$base")
        $searcher = New-Object System.DirectoryServices.DirectorySearcher($entry)
        $searcher.Filter      = '(objectClass=pae-VM)'
        $searcher.SearchScope = [System.DirectoryServices.SearchScope]::OneLevel
        $searcher.PageSize    = 1000
        $searcher.SizeLimit   = 0
        foreach ($p in 'distinguishedname', 'cn', 'pae-displayname', 'iphostnumber', 'pae-moid', 'pae-vmpath', 'whencreated') {
            $searcher.PropertiesToLoad.Add($p) | Out-Null
        }

        $rows = [System.Collections.Generic.List[object]]::new()
        $results = $searcher.FindAll()
        foreach ($r in $results) { $rows.Add((ConvertTo-IcPaeVmRow -Properties $r.Properties)) }
        Write-IcLog "$($rows.Count) pae-VM object(s) found." -Level OK
        return , $rows.ToArray()
    } catch {
        Write-IcLog "LDAP read of $base failed: $($_.Exception.Message)" -Level ERROR
        return $null
    } finally {
        if ($null -ne $results) { $results.Dispose() }
        if ($searcher) { $searcher.Dispose() }
        if ($entry)    { $entry.Dispose() }
    }
}

function Get-IcPaeVmHorizonInventory {
    <#
      Machines and RDS hosts known to Horizon. Ok is false when login failed,
      when either query logged a failure, or when both came back empty.
    #>
    [CmdletBinding()]
    param()

    $result = @{ Ok = $false; Items = @(); Machines = 0; RdsServers = 0; Server = '' }
    if (-not (Connect-IcHorizonApi)) { return $result }

    try {
        $result.Server = $script:Ctx.Api.Server
        $warnBefore = $script:Ctx.WarnCount
        $machines = @(Invoke-IcApiGet -PathTemplate 'inventory/{v}/machines')
        $rds      = @(Invoke-IcApiGet -PathTemplate 'inventory/{v}/rds-servers')
        $result.Machines   = $machines.Count
        $result.RdsServers = $rds.Count
        $result.Items      = @($machines + $rds)
        Write-IcLog "Horizon reports $($machines.Count) machine(s) and $($rds.Count) RDS host(s)." -Level INFO

        if ($script:Ctx.WarnCount -gt $warnBefore) {
            Write-IcLog 'A Horizon inventory query failed (see the warnings above); this scan cannot be used to delete.' -Level ERROR
        } elseif ($result.Items.Count -eq 0) {
            Write-IcLog 'Horizon returned no machines and no RDS hosts. That usually means missing permissions, not an empty pod.' -Level ERROR
        } else {
            $result.Ok = $true
        }
    } catch {
        Write-IcLog "Horizon inventory failed: $($_.Exception.Message)" -Level ERROR
    } finally {
        Disconnect-IcHorizonApi
    }
    return $result
}

function Get-IcPaeVmVCenterInventory {
    <#
      VMs from one or more vCenters. Ok is false if no vCenter was queried,
      any connection or Get-VM failed, or a vCenter returned no VMs.
    #>
    [CmdletBinding()]
    param()

    $result = @{ Ok = $false; Vms = @(); VCenters = @() }
    $vms    = [System.Collections.Generic.List[object]]::new()
    $failed = $false

    do {
        $vi = Connect-IcParentVmVCenter -Purpose 'pae-VM scan: vCenter'
        if (-not $vi) {
            $failed = $true
        } else {
            try {
                Write-IcLog "Enumerating VMs in $($vi.Name) ..." -Level INFO
                $found = @(Get-VM -Server $vi -ErrorAction Stop)
                Write-IcLog "$($found.Count) VM(s) in $($vi.Name)." -Level INFO
                if ($found.Count -eq 0) {
                    Write-IcLog "$($vi.Name) returned no VMs - check the account's vCenter permissions." -Level ERROR
                    $failed = $true
                }
                # Copy the three values the index needs while still connected;
                # the PowerCLI objects are not touched after the disconnect.
                foreach ($vm in $found) {
                    $vms.Add([pscustomobject]@{
                        Name          = [string]$vm.Name
                        Guest         = [pscustomobject]@{ HostName = [string]$vm.Guest.HostName }
                        ExtensionData = [pscustomobject]@{ MoRef = [pscustomobject]@{ Value = [string]$vm.ExtensionData.MoRef.Value } }
                    })
                }
                $result.VCenters += [string]$vi.Name
            } catch {
                Write-IcLog "Get-VM on $($vi.Name) failed: $($_.Exception.Message)" -Level ERROR
                $failed = $true
            } finally {
                Disconnect-IcParentVmVCenter -Server $vi
            }
        }
    } while (Read-IcYesNo -Prompt 'Add another vCenter that hosts machines for this pod?' -Default $false)

    $result.Vms = $vms.ToArray()
    $result.Ok  = (-not $failed) -and $result.VCenters.Count -gt 0
    return $result
}

function New-IcPaeVmIndex {
    <#
      Lookup sets for the comparison. Horizon items need id/name/dns_name;
      vCenter VMs need Name, Guest.HostName and ExtensionData.MoRef.Value.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [object[]]$HorizonItem = @(),
        [object[]]$VCenterVm = @()
    )

    $cmp = [System.StringComparer]::OrdinalIgnoreCase
    $index = @{
        HvIds   = [System.Collections.Generic.HashSet[string]]::new($cmp)
        HvNames = [System.Collections.Generic.HashSet[string]]::new($cmp)
        VcNames = [System.Collections.Generic.HashSet[string]]::new($cmp)
        VcMoids = [System.Collections.Generic.HashSet[string]]::new($cmp)
    }

    foreach ($m in $HorizonItem) {
        $id = [string](Get-IcProp $m @('id'))
        if ($id) { [void]$index.HvIds.Add($id) }
        foreach ($n in @((Get-IcProp $m @('name')), (Get-IcProp $m @('dns_name')))) {
            $s = Get-IcShortName ([string]$n)
            if ($s) { [void]$index.HvNames.Add($s) }
        }
    }

    foreach ($vm in $VCenterVm) {
        $s = Get-IcShortName ([string]$vm.Name)
        if ($s) { [void]$index.VcNames.Add($s) }
        $h = $null; try { $h = $vm.Guest.HostName } catch { $h = $null }
        $s = Get-IcShortName ([string]$h)
        if ($s) { [void]$index.VcNames.Add($s) }
        $moid = $null; try { $moid = $vm.ExtensionData.MoRef.Value } catch { $moid = $null }
        # MoRef IDs repeat across vCenters. A collision can only make a record
        # look present, never absent, so it errs on the side of keeping it.
        if ($moid) { [void]$index.VcMoids.Add([string]$moid) }
    }
    return $index
}

function Test-IcPaeVmOrphan {
    <#
      Classify one row. Orphan only when it has at least one name, is in
      neither Horizon nor vCenter, and is older than the grace period.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Row,
        [Parameter(Mandatory)][hashtable]$Index,
        [datetime]$Cutoff = [datetime]::MaxValue
    )

    $names = @(Get-IcPaeVmCandidateName -Row $Row)
    $inHorizon = ($Row.CN -and $Index.HvIds.Contains([string]$Row.CN)) -or
                 [bool](@($names | Where-Object { $Index.HvNames.Contains($_) }).Count)
    $inVCenter = ($Row.MOID -and $Index.VcMoids.Contains([string]$Row.MOID)) -or
                 [bool](@($names | Where-Object { $Index.VcNames.Contains($_) }).Count)
    $noName = $names.Count -eq 0
    $young  = $Row.WhenCreated -is [datetime] -and $Row.WhenCreated -gt $Cutoff

    $verdict = if ($noName)        { 'no display name, host name or VM path - review by hand, never removed here' }
               elseif ($inHorizon) { 'known to Horizon' }
               elseif ($inVCenter) { 'VM exists in vCenter but not in Horizon - use horizondbchk (menu 10)' }
               elseif ($young)     { 'created inside the grace period - may still be provisioning' }
               else                { 'ORPHAN - in neither Horizon nor vCenter' }

    [pscustomobject]@{
        DisplayName  = $Row.DisplayName
        IpHostNumber = $Row.IpHostNumber
        MOID         = $Row.MOID
        VmPath       = $Row.VmPath
        WhenCreated  = if ($Row.WhenCreated) { ([datetime]$Row.WhenCreated).ToString('s') + 'Z' } else { '' }
        InHorizon    = [bool]$inHorizon
        InVCenter    = [bool]$inVCenter
        NoName       = $noName
        Orphan       = (-not $noName) -and (-not $inHorizon) -and (-not $inVCenter) -and (-not $young)
        Verdict      = $verdict
        CN           = $Row.CN
        DN           = $Row.DN
    }
}

function ConvertFrom-IcIndexSelection {
    <#
      '1,3,5-7' -> 1,3,5,6,7 (1-based, sorted, unique); 'A' or 'ALL' -> 1..Max.
      Returns $null for anything malformed or out of range.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Text,
        [Parameter(Mandatory)][int]$Max
    )

    if ([string]::IsNullOrWhiteSpace($Text) -or $Max -lt 1) { return $null }
    if ($Text.Trim() -match '^(?i)(a|all)$') { return [int[]](1..$Max) }

    $picked = [System.Collections.Generic.SortedSet[int]]::new()
    foreach ($part in ($Text -split ',')) {
        # At most 9 digits, so the [int] casts below cannot overflow and throw.
        $p = $part.Trim()
        if ($p -match '^(\d{1,9})$') {
            $a = [int]$Matches[1]; $b = $a
        } elseif ($p -match '^(\d{1,9})\s*-\s*(\d{1,9})$') {
            $a = [int]$Matches[1]; $b = [int]$Matches[2]
        } else {
            return $null
        }
        if ($a -lt 1 -or $b -gt $Max -or $a -gt $b) { return $null }
        foreach ($i in $a..$b) { [void]$picked.Add($i) }
    }
    return [int[]]@($picked)
}

function Select-IcPaeVmNumbered {
    <#
      Typed selection -> the rows whose No matches, in No order. 'A' or 'ALL'
      takes every row given. $null when the text is malformed or names a
      number that is not among the rows (for example one already removed).
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Text,
        [object[]]$Row = @()
    )

    if ([string]::IsNullOrWhiteSpace($Text) -or $Row.Count -eq 0) { return $null }
    if ($Text.Trim() -match '^(?i)(a|all)$') { return , @($Row) }

    $byNo = @{}
    foreach ($r in $Row) {
        $n = 0
        if ([int]::TryParse([string]$r.No, [ref]$n) -and $n -gt 0) { $byNo[$n] = $r }
    }
    if ($byNo.Count -eq 0) { return $null }

    $max = ($byNo.Keys | Measure-Object -Maximum).Maximum
    $picked = ConvertFrom-IcIndexSelection -Text $Text -Max ([int]$max)
    if ($null -eq $picked) { return $null }

    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($n in $picked) {
        if (-not $byNo.ContainsKey($n)) { return $null }
        $out.Add($byNo[$n])
    }
    return , $out.ToArray()
}

function Backup-IcAdamBeforeChange {
    <#
      vdmexport to Exports\, returning $true only when the file exists and is
      at least 1 KB. The caller must not change ADAM on $false.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param([string]$Reason = 'pre-change')

    if (-not $script:Ctx.Tools.ContainsKey('vdmexport.exe')) {
        Write-IcLog 'vdmexport.exe not found - refusing to change ADAM without a backup.' -Level ERROR
        Write-IcResult -Item "ADAM backup ($Reason)" -Status Fail -Detail 'vdmexport.exe missing' | Out-Null
        return $false
    }

    $file = Join-Path $script:Ctx.Dirs.Exports ('adam-backup_{0}_{1}_{2}.ldf' -f $env:COMPUTERNAME, $Reason, (Get-Date).ToString('yyyyMMdd-HHmmss'))
    Write-IcLog "Backing up ADAM to $file" -Level INFO
    $res = Invoke-IcTool -Label "vdmexport_$Reason" -FilePath $script:Ctx.Tools['vdmexport.exe'] -ArgumentList @('-f', $file)

    if ($res.Succeeded -and (Test-Path -LiteralPath $file) -and (Get-Item -LiteralPath $file).Length -ge 1KB) {
        $kb = [math]::Round((Get-Item -LiteralPath $file).Length / 1KB, 1)
        Write-IcLog "ADAM backup written ($kb KB). It is encrypted with the data recovery password." -Level OK
        Write-IcLog "Restore is a full LDAP restore (see RUNNING.md): vdmimport -d -p <data recovery password> -f `"$file`" > decrypted.LDF, then vdmimport -f decrypted.LDF" -Level INFO
        Write-IcResult -Item "ADAM backup ($Reason)" -Status Pass -Detail "$file ($kb KB)" | Out-Null
        return $true
    }

    Write-IcLog "ADAM backup failed or is too small (exit $($res.ExitCode)); see $($res.LogPath)." -Level ERROR
    Write-IcResult -Item "ADAM backup ($Reason)" -Status Fail -Detail "exit $($res.ExitCode); log $($res.LogPath)" | Out-Null
    return $false
}

function Remove-IcPaeVmEntry {
    <#
      Delete one pae-VM leaf by DN. Refuses a DN not directly under
      OU=Servers, an object that is not pae-VM, and an object with children
      (no tree delete). Throws on any failure.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DistinguishedName,
        [string]$Server = 'localhost:389'
    )

    if ($DistinguishedName -notmatch '^CN=[^,]+,OU=Servers,') {
        throw "Refusing to delete '$DistinguishedName': not a direct child of OU=Servers."
    }
    $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$DistinguishedName")
    $parent = $null
    try {
        if (@($entry.Properties['objectClass']) -notcontains 'pae-VM') {
            throw "Refusing to delete '$DistinguishedName': it is not a pae-VM object."
        }
        $hasChild = $false
        foreach ($child in $entry.Children) {
            $hasChild = $true
            $child.Dispose()
            break
        }
        if ($hasChild) {
            throw "Refusing to delete '$DistinguishedName': it has child objects."
        }
        $parent = $entry.Parent
        $parent.Children.Remove($entry)
    } finally {
        if ($parent) { $parent.Dispose() }
        $entry.Dispose()
    }
}

function Get-IcPaeVmRdnValue {
    <# 'CN=abc,OU=Servers,DC=...' -> 'abc'; '' for anything else. #>
    [OutputType([string])]
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$DistinguishedName)

    if ($DistinguishedName -match '^\s*CN=([^,]+),\s*OU=Servers,') { return $Matches[1].Trim().ToLowerInvariant() }
    return ''
}

function ConvertTo-IcPaeVmPoolMap {
    <#
      Pools (Id, Name, DN, Members = pae-MemberDN values) -> lookup by the
      member's CN. A machine listed in two pools keeps the first one.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param([object[]]$Pool = @())

    $map = @{ Pools = @(); ByCn = @{} }
    $list = [System.Collections.Generic.List[object]]::new()
    foreach ($p in $Pool) {
        $name = if ($p.Name) { [string]$p.Name } else { [string]$p.Id }
        $entry = [pscustomobject]@{ Id = [string]$p.Id; Name = $name; DN = [string]$p.DN }
        $list.Add($entry)
        foreach ($m in @($p.Members)) {
            $cn = Get-IcPaeVmRdnValue ([string]$m)
            if ($cn -and -not $map.ByCn.ContainsKey($cn)) { $map.ByCn[$cn] = $entry }
        }
    }
    $map.Pools = @($list | Sort-Object Name)
    return $map
}

function Read-IcPaeVmPool {
    <#
      Pools under OU=Server Groups with every pae-MemberDN value (read in
      ranges when the server splits them), as a pool map. $null when ADAM
      could not be read.
    #>
    [CmdletBinding()]
    param(
        [string]$Server = 'localhost:389',
        [string]$NamingContext
    )

    $vdi = if ($NamingContext) { $NamingContext } else { Resolve-IcHorizonNamingContext -Server $Server }
    if (-not $vdi) { return $null }

    $base = "OU=Server Groups,$vdi"
    $entry = $null; $searcher = $null; $results = $null
    try {
        $entry    = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$base")
        $searcher = New-Object System.DirectoryServices.DirectorySearcher($entry)
        $searcher.Filter      = '(objectClass=pae-ServerPool)'
        $searcher.SearchScope = [System.DirectoryServices.SearchScope]::OneLevel
        $searcher.PageSize    = 1000
        foreach ($p in 'distinguishedname', 'cn', 'pae-displayname', 'pae-memberdn') {
            $searcher.PropertiesToLoad.Add($p) | Out-Null
        }
        $results = $searcher.FindAll()
        $pools = foreach ($r in $results) {
            $dn = [string](Get-IcLdapFirstValue $r.Properties 'distinguishedname')
            [pscustomobject]@{
                Id      = [string](Get-IcLdapFirstValue $r.Properties 'cn')
                Name    = [string](Get-IcLdapFirstValue $r.Properties 'pae-displayname')
                DN      = $dn
                Members = (Get-IcPaeVmPoolMemberValue -Properties $r.Properties -Server $Server -DistinguishedName $dn)
            }
        }
        $map = ConvertTo-IcPaeVmPoolMap -Pool @($pools)
        Write-IcLog "$(@($map.Pools).Count) pool(s) found in $base." -Level INFO
        return $map
    } catch {
        Write-IcLog "LDAP read of $base failed: $($_.Exception.Message)" -Level ERROR
        return $null
    } finally {
        if ($null -ne $results) { $results.Dispose() }
        if ($searcher) { $searcher.Dispose() }
        if ($entry)    { $entry.Dispose() }
    }
}

function ConvertFrom-IcPaeVmPoolSelection {
    <#
      Pool menu answer -> @{ All; Indexes; Unassigned }, or $null if invalid.
      '' or 'A' = all; 'N' = not in any pool; numbers and ranges; e.g. '2,5-6,N'.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Text,
        [int]$Max = 0
    )

    if ([string]::IsNullOrWhiteSpace($Text) -or $Text.Trim() -match '^(?i)(a|all)$') {
        return @{ All = $true; Indexes = @(); Unassigned = $false }
    }
    $parts = @($Text -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $unassigned = [bool](@($parts | Where-Object { $_ -match '^(?i)n$' }).Count)
    $numbers = @($parts | Where-Object { $_ -notmatch '^(?i)n$' })

    $indexes = @()
    if ($numbers.Count) {
        if ($Max -lt 1) { return $null }
        $indexes = ConvertFrom-IcIndexSelection -Text ($numbers -join ',') -Max $Max
        if ($null -eq $indexes -or @($numbers | Where-Object { $_ -match '^(?i)(a|all)$' }).Count) { return $null }
    }
    if (-not $unassigned -and @($indexes).Count -eq 0) { return $null }
    return @{ All = $false; Indexes = @($indexes); Unassigned = $unassigned }
}

function Select-IcPaeVmPoolScope {
    <#
      Menu of pools (with how many pae-VM records each has); Enter = all.
      Returns @{ All; PoolIds (HashSet); Unassigned; Label }.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$PoolMap,
        [object[]]$Row = @()
    )

    $all = @{ All = $true; PoolIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase); Unassigned = $false; Label = 'all pools' }

    $counts = @{}; $unassignedCount = 0
    foreach ($r in $Row) {
        $p = $PoolMap.ByCn[(Get-IcPaeVmRdnValue $r.DN)]
        if ($p) { $counts[$p.Id] = 1 + [int]$counts[$p.Id] } else { $unassignedCount++ }
    }
    $pools = @($PoolMap.Pools)

    if (-not (Test-IcInteractive)) {
        Write-IcLog 'Non-interactive: scanning all pools.' -Level INFO
        return $all
    }

    Write-Host ''
    Write-Host '  Which pool?' -ForegroundColor White
    Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
    Write-Host '     A  All pools (default)'
    $i = 0
    foreach ($p in $pools) {
        $i++
        $idText = if ($p.Id -ne $p.Name) { "($($p.Id))" } else { '' }
        Write-Host ('  {0,4}  {1,-36} {2,-28} {3,5} record(s)' -f $i, $p.Name, $idText, [int]$counts[$p.Id])
    }
    Write-Host ('     N  {0,-65} {1,5} record(s)' -f 'Not in any pool (no pool lists it)', $unassignedCount)
    Write-Host ''

    $max = $pools.Count
    $answer = Read-IcLine -Prompt 'Pool (Enter = all; a number, several like 1,3, or N)' -AllowEmpty `
                          -Validate { param($t) $null -ne (ConvertFrom-IcPaeVmPoolSelection -Text $t -Max $max) } `
                          -ValidateHelp "Use A, N, or numbers between 1 and $max."
    $sel = ConvertFrom-IcPaeVmPoolSelection -Text $answer -Max $max
    if ($null -eq $sel -or $sel.All) {
        Write-IcLog 'Scope: all pools.' -Level INFO
        return $all
    }

    $scope = @{ All = $false; PoolIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase); Unassigned = $sel.Unassigned; Label = '' }
    $names = foreach ($n in $sel.Indexes) { $p = $pools[$n - 1]; [void]$scope.PoolIds.Add($p.Id); $p.Name }
    if ($sel.Unassigned) { $names = @($names) + 'not in any pool' }
    $scope.Label = @($names) -join ', '
    Write-IcLog "Scope: $($scope.Label)" -Level INFO
    return $scope
}

function Test-IcPaeVmInScope {
    <# Is a record with this pool id (or '' for none) inside the chosen scope? #>
    [OutputType([bool])]
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$PoolId,
        [Parameter(Mandatory)][hashtable]$Scope
    )

    if ($Scope.All) { return $true }
    if (-not $PoolId) { return [bool]$Scope.Unassigned }
    return $Scope.PoolIds.Contains($PoolId)
}

function Show-IcPaeVmNotes {
    [CmdletBinding()] param()

    $lines = @(
        'What this does'
        '  Finds the Horizon partition at run time: the naming context that holds'
        '  OU=Servers and OU=Server Groups (DC=vdi,DC=vmware,DC=int, or'
        '  DC=vdi,DC=horizon,DC=internal from 2503). Checks the schema has pae-VM,'
        '  pae-ServerPool and every attribute read. Then compares every pae-VM'
        '  record in OU=Servers with the Horizon REST inventory (machines and RDS'
        '  hosts) and with vCenter. A record is an orphan only when it has a name,'
        '  is in neither, and is older than OrphanAgeDays (Settings, UTC).'
        ''
        'Before you remove anything'
        '  1. Try the supported route first: menu 10, horizondbchk --scanMachines,'
        '     then --removeMachine (KB 2118050). The published manual pae-VM'
        '     cleanup was written for Composer linked clones.'
        '  2. The Horizon account needs MACHINE_VIEW on every pool''s access group,'
        '     MACHINE_VIEW or POOL_VIEW on every farm''s access group, and'
        '     GLOBAL_CONFIG_VIEW if there are unmanaged machines. The vCenter'
        '     accounts must see every VM. A scoped account hides machines, and'
        '     hidden machines look like orphans. The scan asks you to confirm.'
        '  3. Add every vCenter that hosts machines for this pod to the scan.'
        '  4. Disable provisioning on the affected pools. Removal asks.'
        '  5. Read the CSV. Removal only works from a trusted scan made in this'
        '     session in the last 60 minutes.'
        ''
        'Choosing a pool'
        '  After ADAM is read, the scan lists the pools. Enter scans all of them;'
        '  pick numbers (1,3) for some, or N for records not in any pool. Horizon'
        '  and vCenter are still checked in full, so a machine that moved pools'
        '  is not mistaken for an orphan. Removal offers only the scanned scope.'
        ''
        'What removal does'
        '  Pick records by the No column -> confirm provisioning is disabled ->'
        '  type DELETE -> vdmexport backup (aborts if it fails) -> delete one'
        '  record at a time. Only a pae-VM with no child objects is deleted;'
        '  nothing else in ADAM is changed. Each step is logged and recorded.'
        '  Dry-run and -Task runs never delete.'
        ''
        'Afterwards'
        '  Re-enable provisioning, run horizondbchk --scanMachines (menu 10), and'
        '  remove computer accounts for the deleted machines that are still in'
        '  Active Directory.'
        ''
        'Undoing a removal'
        '  The vdmexport file is encrypted with the data recovery password.'
        '  Restoring it is a full LDAP restore, not a per-record undo: decrypt with'
        '  vdmimport -d -p <data recovery password> -f <file> > decrypted.LDF, then'
        '  vdmimport -f decrypted.LDF, inside the Omnissa restore procedure'
        '  (uninstall the Connection Servers, install one, stop its service,'
        '  import, reinstall). See RUNNING.md.'
        ''
        'Records with no name, and records whose VM still exists in vCenter, are'
        'never offered for removal.'
    )
    Write-Host ''
    foreach ($l in $lines) { Write-Host "  $l" }
}

function Show-IcPaeVmReport {
    <# Print the last scan's summary and its orphans, numbered as in the CSV's No column. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Report)

    $rows    = @($Report.Rows)
    $orphans = @($rows | Where-Object { $_.Orphan })
    $noName  = @($rows | Where-Object { $_.NoName })

    Write-Host ''
    Write-IcLog ("Scan {0}: {1} record(s), {2} orphan(s), {3} with no name. Trusted: {4}" -f
        $Report.Created.ToString('HH:mm:ss'), $rows.Count, $orphans.Count, $noName.Count, $Report.Trusted) -Level INFO
    $scopeLabel = if ($Report.Scope) { $Report.Scope } else { 'all pools' }
    Write-IcLog "  Scope: $scopeLabel" -Level INFO
    if ($Report.NamingContext) { Write-IcLog "  Partition: $($Report.NamingContext) on $($Report.LdapServer)" -Level INFO }
    Write-IcLog "  Horizon $($Report.HorizonServer): $($Report.HorizonCount) item(s); vCenter $($Report.VCenters -join ', '): $($Report.VCenterCount) VM(s)" -Level INFO
    if (-not $Report.Trusted) { Write-IcLog "  Not trusted: $($Report.Reason)" -Level WARN }

    if ($orphans.Count) {
        Write-IcLog ('  {0,4}  {1,-30} {2,-30} {3,-24} {4}' -f 'No', 'Display name', 'ipHostNumber', 'Pool', 'Created (UTC)') -Level INFO
    }
    foreach ($o in ($orphans | Select-Object -First 50)) {
        $no   = if ($o.PSObject.Properties['No']) { $o.No } else { '' }
        $ip   = if ($o.PSObject.Properties['IpHostNumber']) { $o.IpHostNumber } else { '' }
        $pool = if ($o.PSObject.Properties['Pool'] -and $o.Pool) { $o.Pool } else { '-' }
        Write-IcLog ('  {0,4}  {1,-30} {2,-30} {3,-24} {4}' -f $no, $o.DisplayName, $ip, $pool, $o.WhenCreated) -Level INFO
    }
    if ($orphans.Count -gt 50) { Write-IcLog "  ... and $($orphans.Count - 50) more (see the No column in the CSV)" -Level INFO }
    if ($noName.Count) { Write-IcLog "$($noName.Count) record(s) have no name and were not marked orphan - review them in the CSV." -Level WARN }
    Write-IcLog "Report: $($Report.Csv)" -Level INFO
}
