<#
.SYNOPSIS
  Finds orphaned pae-VM objects in the Horizon ADAM (AD LDS) database and optionally deletes them.

.DESCRIPTION
  A pae-VM object is treated as an orphan only when it is BOTH:
    - not known to Horizon (REST: /inventory/v1/machines and /inventory/v1/rds-servers), AND
    - not present in vCenter (PowerCLI Get-VM, matched by name, DNS name or MoRef).

  Default = report only (writes a CSV). Use -Remove to delete. -Remove backs up the LDAP
  with vdmexport first and supports -WhatIf / -Confirm.

  Run ON a Connection Server, as an account with admin rights on the ADAM instance.
  Requires VMware PowerCLI (Install-Module VMware.PowerCLI).

.EXAMPLE
  .\Remove-HorizonOrphanPaeVM.ps1 -ConnectionServer cs01.corp.local -VCenter vc01.corp.local -Domain CORP
  .\Remove-HorizonOrphanPaeVM.ps1 -ConnectionServer cs01.corp.local -VCenter vc01.corp.local -Domain CORP -Remove -WhatIf
  .\Remove-HorizonOrphanPaeVM.ps1 -ConnectionServer cs01.corp.local -VCenter vc01.corp.local -Domain CORP -Remove
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)] [string]   $ConnectionServer,
    [Parameter(Mandatory)] [string[]] $VCenter,
    [Parameter(Mandatory)] [string]   $Domain,
    [string] $LdapServer = 'localhost:389',
    [string] $ReportPath = ".\pae-vm-orphans-$(Get-Date -f yyyyMMdd-HHmmss).csv",
    [switch] $Remove,
    [switch] $SkipCertificateCheck
)

$ErrorActionPreference = 'Stop'

# BetterCredentials shadows Get-Credential on some boxes - call the built-in explicitly.
$hvCred = Microsoft.PowerShell.Security\Get-Credential -Message "Horizon admin (user name only, no domain)"
$vcCred = Microsoft.PowerShell.Security\Get-Credential -Message "vCenter credentials"

function Get-Attr($entry, $name) {
    if ($entry.Properties.Contains($name) -and $entry.Properties[$name].Count) { [string]$entry.Properties[$name][0] } else { $null }
}
function Get-ShortName($s) { if ($s) { ($s -split '\.')[0].ToLowerInvariant() } }

# ---------------------------------------------------------------- 1. ADAM pae-VM objects
Write-Host "Reading pae-VM objects from LDAP://$LdapServer ..." -ForegroundColor Cyan
$root     = [ADSI]"LDAP://$LdapServer/OU=Servers,DC=vdi,DC=vmware,DC=int"
$searcher = New-Object System.DirectoryServices.DirectorySearcher($root, '(objectClass=pae-VM)')
$searcher.PageSize = 1000
$searcher.SearchScope = 'OneLevel'
$paeVMs = foreach ($r in $searcher.FindAll()) {
    $e = $r.GetDirectoryEntry()
    [pscustomobject]@{
        DN          = [string]$e.distinguishedName
        CN          = Get-Attr $e 'cn'
        DisplayName = Get-Attr $e 'pae-DisplayName'
        DnsName     = Get-Attr $e 'ipHostNumber'
        MOID        = Get-Attr $e 'pae-MOID'
        VmPath      = Get-Attr $e 'pae-VmPath'
        Entry       = $e
    }
}
Write-Host "  Found $(@($paeVMs).Count) pae-VM objects."
if (-not $paeVMs) { return }

# ---------------------------------------------------------------- 2. Horizon inventory (REST)
Write-Host "Querying Horizon REST API on $ConnectionServer ..." -ForegroundColor Cyan
$rest = @{ SkipCertificateCheck = $SkipCertificateCheck.IsPresent }
if ($PSVersionTable.PSVersion.Major -lt 6) { $rest = @{} }   # WinPS 5.1 has no -SkipCertificateCheck

$login = Invoke-RestMethod @rest -Method Post -Uri "https://$ConnectionServer/rest/login" -ContentType 'application/json' -Body (@{
    domain   = $Domain
    username = $hvCred.UserName
    password = $hvCred.GetNetworkCredential().Password
} | ConvertTo-Json)
$hdr = @{ Authorization = "Bearer $($login.access_token)" }

function Get-HvPaged($path) {
    $page = 1
    do {
        $batch = @(Invoke-RestMethod @rest -Headers $hdr -Uri "https://$ConnectionServer/rest/$path`?page=$page&size=1000")
        $batch
        $page++
    } while ($batch.Count -eq 1000)
}
$hvItems  = @(Get-HvPaged 'inventory/v1/machines') + @(Get-HvPaged 'inventory/v1/rds-servers')
$hvIds    = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$hvNames  = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($m in $hvItems) {
    if ($m.id)       { [void]$hvIds.Add($m.id) }
    if ($m.name)     { [void]$hvNames.Add((Get-ShortName $m.name)) }
    if ($m.dns_name) { [void]$hvNames.Add((Get-ShortName $m.dns_name)) }
}
Write-Host "  Horizon reports $($hvItems.Count) machines / RDS hosts."
try { Invoke-RestMethod @rest -Method Post -Headers $hdr -Uri "https://$ConnectionServer/rest/logout" -ContentType 'application/json' -Body (@{ refresh_token = $login.refresh_token } | ConvertTo-Json) | Out-Null } catch {}

# ---------------------------------------------------------------- 3. vCenter inventory
Write-Host "Querying vCenter ..." -ForegroundColor Cyan
Import-Module VMware.VimAutomation.Core
if ($SkipCertificateCheck) { Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Scope Session -Confirm:$false | Out-Null }
$vi = Connect-VIServer -Server $VCenter -Credential $vcCred
$vcNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$vcMoids = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
foreach ($vm in Get-VM -Server $vi) {
    [void]$vcNames.Add((Get-ShortName $vm.Name))
    if ($vm.Guest.HostName) { [void]$vcNames.Add((Get-ShortName $vm.Guest.HostName)) }
    [void]$vcMoids.Add($vm.ExtensionData.MoRef.Value)
}
Disconnect-VIServer -Server $vi -Confirm:$false
Write-Host "  vCenter reports $($vcMoids.Count) VMs."

# ---------------------------------------------------------------- 4. Compare
$results = foreach ($p in $paeVMs) {
    $names = @($p.DisplayName, $p.DnsName, ($p.VmPath -split '/')[-1]) | Where-Object { $_ } | ForEach-Object { Get-ShortName $_ }
    $inHorizon = $hvIds.Contains([string]$p.CN) -or [bool]($names | Where-Object { $hvNames.Contains($_) })
    $inVCenter = ($p.MOID -and $vcMoids.Contains($p.MOID)) -or [bool]($names | Where-Object { $vcNames.Contains($_) })
    $p | Add-Member -PassThru -NotePropertyMembers @{
        InHorizon = $inHorizon
        InVCenter = $inVCenter
        Orphan    = (-not $inHorizon -and -not $inVCenter -and $names.Count -gt 0)
        NoName    = ($names.Count -eq 0)
    }
}

$results | Select-Object DisplayName, DnsName, MOID, VmPath, InHorizon, InVCenter, Orphan, NoName, DN |
    Export-Csv -NoTypeInformation -Path $ReportPath
$orphans = @($results | Where-Object Orphan)
$results | Sort-Object Orphan -Descending | Format-Table DisplayName, DnsName, MOID, InHorizon, InVCenter, Orphan -AutoSize
Write-Host "Orphans: $($orphans.Count) of $(@($results).Count). Report: $ReportPath" -ForegroundColor Yellow
if (@($results | Where-Object NoName).Count) {
    Write-Warning "Some objects had no name/DNS/path attribute and were NOT marked orphan - review them manually (see NoName in CSV)."
}

# ---------------------------------------------------------------- 5. Delete
if (-not $Remove -or -not $orphans) { return }

if (-not $WhatIfPreference) {
    $vdmexport = Get-ChildItem 'C:\Program Files\Omnissa\Horizon\Server\tools\bin\vdmexport.exe',
                               'C:\Program Files\VMware\VMware View\Server\tools\bin\vdmexport.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $vdmexport) { throw "vdmexport.exe not found - refusing to delete without an LDAP backup." }
    $backup = ".\vdi-ldap-backup-$(Get-Date -f yyyyMMdd-HHmmss).ldf"
    & $vdmexport.FullName -f $backup
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path $backup)) { throw "vdmexport failed - aborting." }
    Write-Host "LDAP backed up to $backup" -ForegroundColor Green
}

foreach ($o in $orphans) {
    if ($PSCmdlet.ShouldProcess("$($o.DisplayName) [$($o.DN)]", 'Delete pae-VM object')) {
        $o.Entry.DeleteTree()
        Write-Host "Deleted $($o.DisplayName)" -ForegroundColor Green
    }
}
