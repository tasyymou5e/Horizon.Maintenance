#Requires -Version 5.1
<#
.SYNOPSIS
    Finds and removes orphaned VM, replica, parent and template objects from the Horizon ADAM (AD LDS) database,
    globally or pool-by-pool (instant clone aware).

.DESCRIPTION
    Scans DC=vdi,DC=vmware,DC=int for:
        VM        - any pae-VM object
        Template  - objects named cp-template-*   (instant clone)
        Replica   - objects named cp-replica-*    (instant clone) or replica-* (View Composer linked clone)
        Parent    - objects named cp-parent-*     (instant clone)
    and for pools (pae-ServerPool) with their member references (pae-MemberDN).

    Every VM object is cross-checked against:
        - Horizon REST API   (desktop pools, farms, machines, RDS servers)
        - vCenter            (PowerCLI Get-VM - name, guest hostname, MoRef)

    VM object status:
        Orphan   - not found in any source that was queried  -> eligible for delete
        InUse    - found in Horizon and/or vCenter           -> protected (manual override needs YES)
        Unknown  - no name/DNS/MoRef to match on             -> protected (manual override needs YES)

    Pool cleanup (Mode Pool, or [P] in the interactive menu):
        - Lists every pool from Horizon + ADAM with type/source (INSTANT_CLONE etc.), member counts,
          stale member counts and dangling member references. Instant-clone-only filter available.
        - Two pseudo pools: instant clone internals (cp-template/cp-replica/cp-parent) and pool-less orphan VMs.
        - For each selected pool, automatically:
              1. deletes stale (Orphan) member pae-VM objects
              2. removes dangling pae-MemberDN references from the pool object
              3. optionally deletes the pool object itself if Horizon no longer knows the pool and it has no live members

    Safety:
        - Pre-flight validation (admin, ADAM service, LDAP bind, schema, vdmexport, PowerCLI, REST, vCenter, repadmin)
        - Refuses to classify on partial Horizon / vCenter data
        - Full vdmexport LDAP backup before the first change (aborts if backup fails)
        - Per-object JSON attribute backup before every delete / modify
        - Post-change validation (object gone / reference gone)
        - OUs, containers and OU=Properties / OU=Groups / OU=Global are never touched
        - -WhatIf supported (and [W] in the menu)

    Output (in -LogDirectory):
        <run>.log, <run>.transcript.txt, <run>.inventory.csv, <run>.pools.csv, <run>.deletions.csv,
        <run>.errors.csv, <run>.validation.csv, <run>.ldap-backup.ldf, objects\*.json

.PARAMETER Mode
    Interactive (default) - menu driven
    Report                - discover, classify, export, no changes
    Auto                  - delete every Orphan pae-VM in -Category
    Pool                  - pool picker (or unattended with -PoolName)
    ClonePrep             - ClonePrep folder cleanup
    Farm                  - ghost RDS farm cleanup (or unattended with -FarmId)

.PARAMETER FarmId
    Mode Farm unattended: ADAM farm cn / display names to clean. '*' = every Ghost farm.
    A farm is Ghost when Horizon REST (farms, rds-servers, desktop + application pools) no longer knows it,
    it has no live RDS host members and nothing live references it. For a Ghost farm the script
    deletes orphan RDS host pae-VM records, strips references from stale objects, then deletes the farm object.
    References to farm DNs that no longer exist are listed as Kind=ReferenceOnly and are stripped.
    Naming a pae-ServerPool here also makes it a farm candidate when nothing else identifies it as one.

.PARAMETER PoolName
    Mode Pool unattended: pool IDs to clean. '*' = all pools, 'IC' = all instant clone pools.

.PARAMETER RemoveStalePoolObjects
    Unattended pool mode: also delete pool objects that Horizon no longer lists and that have no live members.

.PARAMETER AssumeEmptyPod
    Horizon and vCenter both skipped and you KNOW the pod is empty: every object is treated as Orphan.
    Aborts if Horizon is reachable and still reports pools or farms.

.EXAMPLE
    .\Invoke-HorizonAdamCleanup.ps1 -ConnectionServer cs01.corp.local -VCenter vc01.corp.local -Domain CORP -Verbose

.EXAMPLE
    .\Invoke-HorizonAdamCleanup.ps1 -ConnectionServer cs01.corp.local -VCenter vc01.corp.local -Domain CORP -Mode Pool -InstantCloneOnly

.EXAMPLE
    .\Invoke-HorizonAdamCleanup.ps1 -ConnectionServer cs01.corp.local -VCenter vc01.corp.local -Domain CORP -Mode Pool -PoolName IC -WhatIf

.EXAMPLE
    .\Invoke-HorizonAdamCleanup.ps1 -ConnectionServer cs01.corp.local -VCenter vc01.corp.local -Domain CORP -Mode Pool -PoolName IC-Win11,IC-Dev -Force

.EXAMPLE
    .\Invoke-HorizonAdamCleanup.ps1 -ConnectionServer cs01.corp.local -VCenter vc01.corp.local -Domain CORP -Mode Farm -FarmId * -WhatIf

.EXAMPLE
    .\Invoke-HorizonAdamCleanup.ps1 -SkipHorizon -SkipVCenter -AssumeEmptyPod -Verbose
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]   $ConnectionServer,
    [string[]] $VCenter,
    [string]   $Domain,

    [string]   $LdapServer   = 'localhost:389',
    [string]   $BaseDN       = 'DC=vdi,DC=vmware,DC=int',
    [string]   $LogDirectory = (Join-Path $PSScriptRoot 'HorizonAdamCleanup-Logs'),

    [ValidateSet('Interactive', 'Report', 'Auto', 'Pool', 'ClonePrep', 'Farm')]
    [string]   $Mode = 'Interactive',

    [string[]] $FarmId,

    [string[]] $ClonePrepFolder = @('ClonePrepInternalTemplateFolder', 'ClonePrepParentVmFolder', 'ClonePrepReplicaVmFolder', 'ClonePrepResyncVmFolder'),
    [switch]   $DeleteClonePrepVMs,

    [ValidateSet('VM', 'Template', 'Replica', 'Parent', 'Other')]
    [string[]] $Category = @('VM', 'Template', 'Replica', 'Parent'),

    [string[]] $PoolName,
    [switch]   $InstantCloneOnly,
    [switch]   $RemoveStalePoolObjects,

    [switch]   $SkipHorizon,
    [switch]   $SkipVCenter,
    [switch]   $AssumeEmptyPod,
    [switch]   $SkipCertificateCheck,
    [switch]   $SkipBackup,
    [switch]   $Force
)

Set-StrictMode -Version 1
$ErrorActionPreference = 'Stop'

#region ------------------------------------------------------------------ state
$script:RunId       = 'HzAdamCleanup-{0:yyyyMMdd-HHmmss}' -f (Get-Date)
$script:LogFile     = $null
$script:ErrorList   = New-Object System.Collections.Generic.List[object]
$script:Validation  = New-Object System.Collections.Generic.List[object]
$script:Deletions   = New-Object System.Collections.Generic.List[object]
$script:Records     = @()
$script:Pools       = @()
$script:ClonePrep   = @()
$script:Farms       = @()
$script:FarmDNs     = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
$script:FarmClasses = @()
$script:DnRefAttrs  = @()
$script:ExtraFarmIds = @()
$script:ProtectedVMs = New-Object System.Collections.Generic.List[object]
$script:Inventory   = $null
$script:Selection   = New-Object 'System.Collections.Generic.HashSet[int]'
$script:BackupDone  = $false
$script:HvSession   = $null
$script:ViSessions  = @()
$script:SchemaAttrs = @{}
$script:VdmExport   = $null

$ProtectedClasses = @('organizationalUnit', 'container', 'domainDNS', 'pae-ServerPool', 'pae-Properties')
$ProtectedDnParts = @('OU=Properties,', 'OU=Groups,', 'OU=Global,', 'CN=Configuration', 'CN=Schema')
#endregion

#region ------------------------------------------------------------------ logging / errors / validation
function Initialize-Logging {
    if (-not (Test-Path $LogDirectory)) { New-Item -ItemType Directory -Path $LogDirectory -Force -WhatIf:$false | Out-Null }
    New-Item -ItemType Directory -Path (Join-Path $LogDirectory 'objects') -Force -WhatIf:$false | Out-Null
    $script:LogFile = Join-Path $LogDirectory "$($script:RunId).log"
    try { Start-Transcript -Path (Join-Path $LogDirectory "$($script:RunId).transcript.txt") -Force -WhatIf:$false | Out-Null } catch {}
    Write-Log "==== $($script:RunId) started by $env:USERDOMAIN\$env:USERNAME on $env:COMPUTERNAME (Mode=$Mode, WhatIf=$WhatIfPreference) ===="
    Write-Log "Parameters: $((($PSBoundParameters.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join '; '))" VERBOSE
}

function Write-Log {
    param(
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Message,
        [ValidateSet('INFO', 'OK', 'WARN', 'ERROR', 'VERBOSE', 'WHATIF')] [string] $Level = 'INFO'
    )
    $line = '{0:yyyy-MM-dd HH:mm:ss.fff} [{1,-7}] {2}' -f (Get-Date), $Level, $Message
    if ($script:LogFile) { Add-Content -Path $script:LogFile -Value $line -Encoding UTF8 -WhatIf:$false }
    switch ($Level) {
        'VERBOSE' { Write-Verbose $Message }
        'OK'      { Write-Host $line -ForegroundColor Green }
        'WARN'    { Write-Host $line -ForegroundColor Yellow }
        'ERROR'   { Write-Host $line -ForegroundColor Red }
        'WHATIF'  { Write-Host $line -ForegroundColor Magenta }
        default   { Write-Host $line }
    }
}

function Add-ErrorRecord {
    param([string] $Stage, [string] $Target, $ErrorRecord)
    $isEr = $ErrorRecord -is [System.Management.Automation.ErrorRecord]
    $msg  = if ($isEr) { $ErrorRecord.Exception.Message } else { [string]$ErrorRecord }
    $script:ErrorList.Add([pscustomobject]@{
        Time      = Get-Date -Format 's'
        Stage     = $Stage
        Target    = $Target
        Message   = $msg
        Exception = if ($isEr) { $ErrorRecord.Exception.GetType().FullName } else { 'Message' }
        Line      = if ($isEr) { $ErrorRecord.InvocationInfo.ScriptLineNumber } else { $null }
    })
    Write-Log "[$Stage] $Target :: $msg" ERROR
}

function Invoke-Check {
    param([string] $Name, [scriptblock] $Test, [switch] $Critical)
    Write-Log "Checking: $Name" VERBOSE
    try {
        $detail = & $Test
        if ($detail -is [bool] -and -not $detail) { throw 'Check returned false.' }
        $script:Validation.Add([pscustomobject]@{ Check = $Name; Result = 'PASS'; Critical = [bool]$Critical; Detail = [string]$detail })
        Write-Log "PASS  $Name $(if ($detail -and $detail -isnot [bool]) { "- $detail" })" OK
        return $true
    }
    catch {
        $script:Validation.Add([pscustomobject]@{ Check = $Name; Result = 'FAIL'; Critical = [bool]$Critical; Detail = $_.Exception.Message })
        Add-ErrorRecord 'Validation' $Name $_
        if ($Critical) { throw "Critical pre-flight check failed: $Name - $($_.Exception.Message)" }
        return $false
    }
}
#endregion

#region ------------------------------------------------------------------ helpers
function Get-ShortName([string] $s) { if ($s) { ($s.Trim() -split '[\\/]')[-1].Split('.')[0].ToLowerInvariant() } }

function Get-AdsPath([string] $dn) { "LDAP://$LdapServer/" + ($dn -replace '/', '\/') }

function Get-Prop($result, [string] $name) {
    $key = $name.ToLowerInvariant()
    if ($result.Properties.Contains($key) -and $result.Properties[$key].Count -gt 0) { return $result.Properties[$key] }
    return $null
}
function Get-Prop1($result, [string] $name) { $v = Get-Prop $result $name; if ($v) { [string]$v[0] } }

function Get-Member1($obj, [string] $name) {
    if ($obj -and $obj.PSObject.Properties[$name]) { $obj.PSObject.Properties[$name].Value }
}

function ConvertTo-IndexList([string] $text, [int] $max) {
    $out = New-Object System.Collections.Generic.List[int]
    foreach ($part in ($text -split '[,\s]+' | Where-Object { $_ })) {
        if ($part -match '^(\d+)-(\d+)$') {
            $a = [int]$Matches[1]; $b = [int]$Matches[2]
            if ($a -gt $b) { $a, $b = $b, $a }
            $a..$b | ForEach-Object { $out.Add($_) }
        }
        elseif ($part -match '^\d+$') { $out.Add([int]$part) }
        else { Write-Log "Ignoring invalid index token '$part'" WARN }
    }
    $out | Where-Object { $_ -ge 1 -and $_ -le $max } | Select-Object -Unique
}

function Read-Choice([string] $prompt) { ([string](Read-Host $prompt)).Trim() }

function Enable-Tls {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    if ($SkipCertificateCheck -and $PSVersionTable.PSVersion.Major -lt 6) {
        if (-not ('TrustAllCertsPolicy' -as [type])) {
            Add-Type @'
using System.Net; using System.Security.Cryptography.X509Certificates;
public class TrustAllCertsPolicy : ICertificatePolicy {
    public bool CheckValidationResult(ServicePoint s, X509Certificate c, WebRequest r, int p) { return true; }
}
'@
        }
        [Net.ServicePointManager]::CertificatePolicy = New-Object TrustAllCertsPolicy
    }
}

function Invoke-HvRest {
    param([string] $Method = 'Get', [string] $Path, $Body, [switch] $NoAuth)
    $p = @{ Method = $Method; Uri = "https://$ConnectionServer/rest/$Path"; ContentType = 'application/json' }
    if ($Body)        { $p.Body = ($Body | ConvertTo-Json -Depth 5) }
    if (-not $NoAuth) { $p.Headers = @{ Authorization = "Bearer $($script:HvSession.access_token)" } }
    if ($SkipCertificateCheck -and $PSVersionTable.PSVersion.Major -ge 6) { $p.SkipCertificateCheck = $true }
    Write-Log "REST $Method $Path" VERBOSE
    Invoke-RestMethod @p
}

function Get-HvPaged([string] $Path) {
    $page = 1; $size = 500; $all = @()
    do {
        $batch = @(Invoke-HvRest -Path "$Path`?page=$page&size=$size")
        $all  += $batch
        $page++
    } while ($batch.Count -eq $size)
    Write-Log "  $Path -> $($all.Count) item(s)" VERBOSE
    $all
}
#endregion

#region ------------------------------------------------------------------ pre-flight
function Invoke-Preflight {
    Write-Log '---- Pre-flight validation ----'

    Invoke-Check 'Parameters are consistent' -Critical {
        if (-not $SkipHorizon -and (-not $ConnectionServer -or -not $Domain)) { throw '-ConnectionServer and -Domain are required unless -SkipHorizon.' }
        if (-not $SkipVCenter -and -not $VCenter)                          { throw '-VCenter is required unless -SkipVCenter.' }
        if ($SkipHorizon -and $SkipVCenter -and -not $AssumeEmptyPod)      { throw 'Both sources skipped: orphan status cannot be determined. Add -AssumeEmptyPod if the pod is truly empty.' }
        if ($PoolName -and $Mode -ne 'Pool')                               { throw '-PoolName is only valid with -Mode Pool.' }
        if ($FarmId -and $Mode -ne 'Farm')                                 { throw '-FarmId is only valid with -Mode Farm.' }
        if ($Mode -eq 'Farm' -and $SkipHorizon -and -not $AssumeEmptyPod)  { Write-Log 'Horizon skipped: farms cannot be proven ghost and will show as Unknown (not deletable).' WARN }
        if ($Mode -eq 'ClonePrep' -and $SkipVCenter)                     { throw '-Mode ClonePrep needs vCenter (ClonePrep folders live in vCenter).' }
        if ($Mode -eq 'ClonePrep' -and $SkipHorizon)                       { Write-Log 'Horizon skipped: every ClonePrep VM without disk dependents will be marked Review, not Orphan.' WARN }
        if ($SkipVCenter -and -not $SkipHorizon) { Write-Log 'vCenter skipped: instant-clone internals (cp-*) are not listed by Horizon and will look orphaned.' WARN }
        if ($SkipHorizon -and $InstantCloneOnly) { Write-Log 'Horizon skipped: pool source type is unknown, -InstantCloneOnly will match by member names only.' WARN }
        $true
    } | Out-Null

    Invoke-Check 'Running elevated' -Critical {
        ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } | Out-Null

    if ($LdapServer -match '^(localhost|127\.0\.0\.1|::1)(:\d+)?$') {
        Invoke-Check 'ADAM service ADAM_VMwareVDMDS running' -Critical {
            $svc = Get-Service -Name 'ADAM_VMwareVDMDS'
            if ($svc.Status -ne 'Running') { throw "Service state is $($svc.Status)" }
            "Status=$($svc.Status)"
        } | Out-Null
        Invoke-Check 'Connection Server service wsbroker present' {
            $svc = Get-Service -Name 'wsbroker'; "Status=$($svc.Status)"
        } | Out-Null
    }

    Invoke-Check "LDAP bind to $LdapServer / $BaseDN" -Critical {
        $rootDse = [ADSI]"LDAP://$LdapServer/RootDSE"
        $ncs = @($rootDse.Properties['namingContexts'])
        if (-not $ncs) { throw 'RootDSE returned no naming contexts (bind failed?).' }
        if ($ncs -notcontains $BaseDN) { throw "Naming context not found. Available: $($ncs -join ' | ')" }
        if (-not [ADSI]::Exists((Get-AdsPath $BaseDN))) { throw 'Base DN does not exist.' }
        'naming context OK'
    } | Out-Null

    Invoke-Check 'Schema classes/attributes available' -Critical {
        $rootDse  = [ADSI]"LDAP://$LdapServer/RootDSE"
        $schemaNc = [string]$rootDse.Properties['schemaNamingContext'][0]
        foreach ($a in 'pae-DisplayName', 'ipHostNumber', 'pae-MOID', 'pae-VmPath', 'pae-MemberDN') {
            $s = New-Object DirectoryServices.DirectorySearcher([ADSI]"LDAP://$LdapServer/$schemaNc", "(lDAPDisplayName=$a)")
            $script:SchemaAttrs[$a] = [bool]$s.FindOne()
            Write-Log "  schema attribute $a present=$($script:SchemaAttrs[$a])" VERBOSE
        }
        foreach ($c in 'pae-VM', 'pae-ServerPool') {
            $s = New-Object DirectoryServices.DirectorySearcher([ADSI]"LDAP://$LdapServer/$schemaNc", "(lDAPDisplayName=$c)")
            if (-not $s.FindOne()) { throw "objectClass $c not in schema - is this a Horizon ADAM instance?" }
        }
        $fs = New-Object DirectoryServices.DirectorySearcher([ADSI]"LDAP://$LdapServer/$schemaNc", '(&(objectClass=classSchema)(lDAPDisplayName=*farm*))')
        $script:FarmClasses = @($fs.FindAll() | ForEach-Object { [string]$_.Properties['ldapdisplayname'][0] })
        $ds = New-Object DirectoryServices.DirectorySearcher([ADSI]"LDAP://$LdapServer/$schemaNc", '(&(objectClass=attributeSchema)(attributeSyntax=2.5.5.1)(lDAPDisplayName=pae-*))')
        $ds.PageSize = 1000
        $script:DnRefAttrs = @($ds.FindAll() | ForEach-Object { [string]$_.Properties['ldapdisplayname'][0] })
        Write-Log "  farm classes in schema: $(if ($script:FarmClasses) { $script:FarmClasses -join ', ' } else { '(none - farms detected via pae-ServerPool + Horizon names)' })" VERBOSE
        Write-Log "  DN-syntax pae-* attributes used for reference checks: $($script:DnRefAttrs -join ', ')" VERBOSE
        if (-not $script:SchemaAttrs['pae-MemberDN']) { Write-Log 'pae-MemberDN not in schema: pool membership cannot be resolved, pool mode will only show pseudo pools.' WARN }
        ($script:SchemaAttrs.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ', '
    } | Out-Null

    $needBackup = ($Mode -ne 'Report') -and -not $SkipBackup -and -not $WhatIfPreference
    Invoke-Check 'vdmexport.exe located' -Critical:$needBackup {
        $script:VdmExport = @(
            "$env:ProgramFiles\Omnissa\Horizon\Server\tools\bin\vdmexport.exe",
            "$env:ProgramFiles\VMware\VMware View\Server\tools\bin\vdmexport.exe"
        ) | Where-Object { Test-Path $_ } | Select-Object -First 1
        if (-not $script:VdmExport) { throw 'vdmexport.exe not found (run on a Connection Server, or use -SkipBackup at your own risk).' }
        $script:VdmExport
    } | Out-Null

    Invoke-Check 'repadmin replication health (informational)' {
        if (-not (Get-Command repadmin.exe -ErrorAction SilentlyContinue)) { return 'repadmin not installed - skipped' }
        $out = & repadmin.exe /showrepl $LdapServer 2>&1 | Out-String
        Add-Content -Path $script:LogFile -Value $out -WhatIf:$false
        if ($out -match '(?m)^\s*Last error: (?!0 )') { throw 'repadmin reports replication errors - see log.' }
        'no replication errors reported'
    } | Out-Null

    Enable-Tls

    if (-not $SkipHorizon) {
        $hvCred = Microsoft.PowerShell.Security\Get-Credential -Message "Horizon administrator for $Domain (user name only)"
        if (-not $hvCred) { throw 'Horizon credential prompt cancelled.' }
        Invoke-Check "Horizon REST login to $ConnectionServer" -Critical {
            $user = ($hvCred.UserName -split '\\')[-1] -replace '@.*$', ''
            $script:HvSession = Invoke-HvRest -Method Post -Path 'login' -NoAuth -Body @{ domain = $Domain; username = $user; password = $hvCred.GetNetworkCredential().Password }
            if (-not (Get-Member1 $script:HvSession 'access_token')) { throw 'No access token returned.' }
            'token acquired'
        } | Out-Null
    }

    if (-not $SkipVCenter) {
        Invoke-Check 'PowerCLI module available' -Critical {
            Import-Module VMware.VimAutomation.Core -Verbose:$false
            (Get-Module VMware.VimAutomation.Core).Version.ToString()
        } | Out-Null
        Set-PowerCLIConfiguration -Scope Session -ParticipateInCEIP $false -Confirm:$false -WhatIf:$false -ErrorAction SilentlyContinue | Out-Null
        if ($SkipCertificateCheck) { Set-PowerCLIConfiguration -Scope Session -InvalidCertificateAction Ignore -Confirm:$false -WhatIf:$false | Out-Null }
        $vcCred = Microsoft.PowerShell.Security\Get-Credential -Message 'vCenter credentials'
        if (-not $vcCred) { throw 'vCenter credential prompt cancelled.' }
        foreach ($vc in $VCenter) {
            Invoke-Check "vCenter connect $vc" -Critical {
                $s = Connect-VIServer -Server $vc -Credential $vcCred
                $script:ViSessions += $s
                "version $($s.Version) build $($s.Build)"
            } | Out-Null
        }
    }

    Write-Log '---- Pre-flight validation complete ----' OK
}
#endregion

#region ------------------------------------------------------------------ inventory / discovery
function Get-SourceInventory {
    $inv = [pscustomobject]@{
        HvIds     = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        HvNames   = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        VcNames   = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        VcMoids   = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        Pools     = @()
        FarmCount = 0
        PoolMachineCount = @{}
        Farms       = @()
        RdsByFarm   = @{}
        HvPoolNames = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
        AppPoolsOk  = $false
    }

    if (-not $SkipHorizon) {
        Write-Log 'Collecting Horizon inventory ...'
        try {
            $inv.Pools     = @(Get-HvPaged 'inventory/v1/desktop-pools')
            $inv.Farms     = @(Get-HvPaged 'inventory/v1/farms')
            $inv.FarmCount = $inv.Farms.Count
            $rdsServers    = @(Get-HvPaged 'inventory/v1/rds-servers')
            foreach ($s in $rdsServers) {
                $f = [string](Get-Member1 $s 'farm_id')
                if ($f) { $inv.RdsByFarm[$f] = 1 + [int]$inv.RdsByFarm[$f] }
            }
            foreach ($p in $inv.Pools) {
                foreach ($k in 'name', 'display_name') { $v = Get-Member1 $p $k; if ($v) { [void]$inv.HvPoolNames.Add([string]$v) } }
            }
            try {
                foreach ($a in @(Get-HvPaged 'inventory/v1/application-pools')) {
                    foreach ($k in 'name', 'display_name') { $v = Get-Member1 $a $k; if ($v) { [void]$inv.HvPoolNames.Add([string]$v) } }
                }
                $inv.AppPoolsOk = $true
            }
            catch {
                Add-ErrorRecord 'Inventory' 'Horizon application-pools' $_
                Write-Log 'Application pools unavailable: every object referencing a farm will be treated as live (farm deletes blocked).' WARN
            }
            foreach ($m in @(Get-HvPaged 'inventory/v1/machines') + $rdsServers) {
                $id = Get-Member1 $m 'id'; $nm = Get-Member1 $m 'name'; $dns = Get-Member1 $m 'dns_name'
                $pid_ = [string](Get-Member1 $m 'desktop_pool_id')
                if ($pid_) { $inv.PoolMachineCount[$pid_] = 1 + [int]$inv.PoolMachineCount[$pid_] }
                if ($id)  { [void]$inv.HvIds.Add([string]$id) }
                if ($nm)  { [void]$inv.HvNames.Add((Get-ShortName $nm)) }
                if ($dns) { [void]$inv.HvNames.Add((Get-ShortName $dns)) }
            }
            Write-Log "Horizon: $($inv.Pools.Count) desktop pool(s), $($inv.FarmCount) farm(s), $($inv.HvNames.Count) machine name(s)" OK
        }
        catch {
            Add-ErrorRecord 'Inventory' 'Horizon REST' $_
            throw 'Horizon inventory incomplete - refusing to classify orphans on partial data.'
        }
        if ($AssumeEmptyPod -and ($inv.Pools.Count -gt 0 -or $inv.FarmCount -gt 0)) {
            throw "-AssumeEmptyPod specified but Horizon still reports $($inv.Pools.Count) pool(s) and $($inv.FarmCount) farm(s)."
        }
    }

    if (-not $SkipVCenter) {
        Write-Log 'Collecting vCenter inventory ...'
        try {
            foreach ($vm in Get-VM -Server $script:ViSessions) {
                [void]$inv.VcNames.Add((Get-ShortName $vm.Name))
                if ($vm.Guest -and $vm.Guest.HostName) { [void]$inv.VcNames.Add((Get-ShortName $vm.Guest.HostName)) }
                [void]$inv.VcMoids.Add($vm.ExtensionData.MoRef.Value)
            }
            Write-Log "vCenter: $($inv.VcMoids.Count) VM(s) across $(@($script:ViSessions).Count) vCenter(s)" OK
        }
        catch {
            Add-ErrorRecord 'Inventory' 'vCenter Get-VM' $_
            throw 'vCenter inventory incomplete - refusing to classify orphans on partial data.'
        }
    }
    $inv
}

function Get-AdamObjects {
    param($Inventory)
    Write-Log "Scanning LDAP://$LdapServer/$BaseDN for VM / replica / parent / template objects ..."

    $nameAttrs = @('cn') + @('pae-DisplayName', 'pae-VmPath' | Where-Object { $script:SchemaAttrs[$_] })
    $patterns  = 'cp-template-*', 'cp-replica-*', 'cp-parent-*', 'replica-*'
    $clauses   = @('(objectClass=pae-VM)') + @(foreach ($a in $nameAttrs) { foreach ($p in $patterns) { "($a=$p)" } })
    $filter    = "(|$($clauses -join ''))"
    Write-Log "LDAP filter: $filter" VERBOSE

    $searcher = New-Object DirectoryServices.DirectorySearcher([ADSI](Get-AdsPath $BaseDN), $filter)
    $searcher.PageSize    = 1000
    $searcher.SearchScope = 'Subtree'

    $idx = 0
    $records = foreach ($r in $searcher.FindAll()) {
        try {
            $dn      = Get-Prop1 $r 'distinguishedName'
            $classes = @(Get-Prop $r 'objectClass')
            $cn      = Get-Prop1 $r 'cn'
            $display = Get-Prop1 $r 'pae-DisplayName'
            $dns     = Get-Prop1 $r 'ipHostNumber'
            $moid    = Get-Prop1 $r 'pae-MOID'
            $vmPath  = Get-Prop1 $r 'pae-VmPath'

            if ($classes | Where-Object { $ProtectedClasses -contains $_ }) { Write-Log "Skip protected class: $dn" VERBOSE; continue }
            if ($ProtectedDnParts | Where-Object { $dn -like "*$_*" })       { Write-Log "Skip protected location: $dn" VERBOSE; continue }

            $names   = @(@($display, $dns, $vmPath, $(if ($cn -notmatch '^[0-9a-f-]{36}$') { $cn })) | Where-Object { $_ } | ForEach-Object { Get-ShortName $_ } | Select-Object -Unique)
            $allText = (@($cn, $display, $vmPath) | Where-Object { $_ }) -join '|'
            $category = 'Other'
            if     ($allText -match '(^|[|/\\])cp-template-') { $category = 'Template' }
            elseif ($allText -match '(^|[|/\\])cp-replica-')  { $category = 'Replica' }
            elseif ($allText -match '(^|[|/\\])cp-parent-')   { $category = 'Parent' }
            elseif ($allText -match '(^|[|/\\])replica-')     { $category = 'Replica' }
            elseif ($classes -contains 'pae-VM')              { $category = 'VM' }

            $inHv = $false; $inVc = $false; $reason = @()
            if (-not $SkipHorizon) {
                if ($cn -and $Inventory.HvIds.Contains($cn)) { $inHv = $true; $reason += 'Horizon:id' }
                foreach ($n in $names) { if ($Inventory.HvNames.Contains($n)) { $inHv = $true; $reason += "Horizon:$n"; break } }
            }
            if (-not $SkipVCenter) {
                if ($moid -and $Inventory.VcMoids.Contains($moid)) { $inVc = $true; $reason += "vCenter:$moid" }
                foreach ($n in $names) { if ($Inventory.VcNames.Contains($n)) { $inVc = $true; $reason += "vCenter:$n"; break } }
            }

            if     ($inHv -or $inVc)                    { $status = 'InUse' }
            elseif ($SkipHorizon -and $SkipVCenter)     { $status = 'Orphan';  $reason += 'AssumeEmptyPod' }
            elseif ($names.Count -eq 0 -and -not $moid) { $status = 'Unknown'; $reason += 'no name/DNS/MoRef to match' }
            else                                        { $status = 'Orphan';  $reason += 'not found in queried sources' }

            $child = New-Object DirectoryServices.DirectorySearcher($r.GetDirectoryEntry(), '(objectClass=*)')
            $child.SearchScope = 'OneLevel'
            $childCount = @($child.FindAll()).Count

            $idx++
            $rec = [pscustomobject]@{
                Index       = $idx
                Category    = $category
                Status      = $status
                Pool        = ''
                Name        = if ($display) { $display } elseif ($vmPath) { ($vmPath -split '/')[-1] } else { $cn }
                DnsName     = $dns
                MOID        = $moid
                VmPath      = $vmPath
                ObjectClass = ($classes | Select-Object -Last 1)
                IsPaeVM     = ($classes -contains 'pae-VM')
                Children    = $childCount
                InHorizon   = $inHv
                InVCenter   = $inVc
                Reason      = ($reason -join '; ')
                WhenCreated = Get-Prop1 $r 'whenCreated'
                WhenChanged = Get-Prop1 $r 'whenChanged'
                DN          = $dn
                AdsPath     = $r.Path
                Result      = ''
            }
            Write-Log ("  [{0}] {1,-8} {2,-8} {3}  ({4})" -f $idx, $category, $status, $rec.Name, $rec.Reason) VERBOSE
            $rec
        }
        catch { Add-ErrorRecord 'Discovery' ([string]$r.Path) $_ }
    }
    $searcher.Dispose()
    Write-Log "Discovered $(@($records).Count) VM-type object(s)." OK
    @($records)
}

function Get-PoolRecords {
    param($Inventory)
    Write-Log 'Resolving pools and pool membership ...'

    $recByDn = New-Object System.Collections.Hashtable ([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $script:Records) { $recByDn[$r.DN] = $r }

    $hvById   = New-Object System.Collections.Hashtable ([StringComparer]::OrdinalIgnoreCase)
    $hvByDisp = New-Object System.Collections.Hashtable ([StringComparer]::OrdinalIgnoreCase)
    foreach ($p in $Inventory.Pools) {
        $n = Get-Member1 $p 'name'; $d = Get-Member1 $p 'display_name'
        if ($n) { $hvById[[string]$n] = $p }
        if ($d) { $hvByDisp[[string]$d] = $p }
    }
    $matchedHv = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $inAnyPool = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)

    $pools = New-Object System.Collections.Generic.List[object]
    $searcher = New-Object DirectoryServices.DirectorySearcher([ADSI](Get-AdsPath $BaseDN), '(objectClass=pae-ServerPool)')
    $searcher.PageSize = 1000; $searcher.SearchScope = 'Subtree'

    foreach ($r in $searcher.FindAll()) {
        try {
            $cn      = Get-Prop1 $r 'cn'
            $display = Get-Prop1 $r 'pae-DisplayName'
            $dn      = Get-Prop1 $r 'distinguishedName'
            if ($script:FarmDNs.Contains($dn)) { Write-Log "  $cn is a farm - handled by farm cleanup" VERBOSE; continue }
            $rawMembers = if ($script:SchemaAttrs['pae-MemberDN']) { Get-Prop $r 'pae-MemberDN' } else { $null }
            $members    = @($rawMembers | Where-Object { $_ } | ForEach-Object { [string]$_ })

            $hv = $hvById[$cn]; if (-not $hv -and $display) { $hv = $hvByDisp[$display] }
            if ($hv) { [void]$matchedHv.Add([string](Get-Member1 $hv 'name')) }

            $stale = @(); $live = 0; $dangling = @()
            foreach ($m in $members) {
                [void]$inAnyPool.Add($m)
                $rec = $recByDn[$m]
                if ($rec) {
                    if (-not $rec.Pool) { $rec.Pool = $cn }
                    if ($rec.Status -eq 'Orphan') { $stale += $rec } elseif ($rec.Status -ne 'Deleted') { $live++ }
                }
                elseif (-not [ADSI]::Exists((Get-AdsPath $m))) { $dangling += $m }
                else { $live++ }   # member exists but is not a VM-type object we track - count as live
            }

            $source = if ($hv) { '{0}/{1}' -f (Get-Member1 $hv 'type'), (Get-Member1 $hv 'source') }
                      elseif ($SkipHorizon) { 'unknown (Horizon skipped)' } else { 'NOT IN HORIZON' }
            $isIc   = if ($hv) { [string](Get-Member1 $hv 'source') -match 'INSTANT' }
                      else { [bool]($stale | Where-Object { $_.Category -in 'Template', 'Replica', 'Parent' }) }

            $pools.Add([pscustomobject]@{
                Index        = 0
                PoolId       = $cn
                DisplayName  = $display
                Source       = $source
                InstantClone = $isIc
                InHorizon    = [bool]$hv
                Members      = $members.Count
                Live         = $live
                Stale        = $stale.Count
                Dangling     = $dangling.Count
                StaleRecords = $stale
                DanglingDNs  = $dangling
                DN           = $dn
                AdsPath      = $r.Path
                Pseudo       = $false
            })
            Write-Log "  pool $cn source=$source members=$($members.Count) live=$live stale=$($stale.Count) dangling=$($dangling.Count)" VERBOSE
        }
        catch { Add-ErrorRecord 'PoolDiscovery' ([string]$r.Path) $_ }
    }
    $searcher.Dispose()

    foreach ($p in $Inventory.Pools) {
        $n = [string](Get-Member1 $p 'name')
        if (-not $matchedHv.Contains($n)) {
            Write-Log "Horizon pool '$n' has no matching pae-ServerPool in ADAM (listed for visibility only)." WARN
            $pools.Add([pscustomobject]@{
                Index = 0; PoolId = $n; DisplayName = (Get-Member1 $p 'display_name'); Source = ('{0}/{1}' -f (Get-Member1 $p 'type'), (Get-Member1 $p 'source'))
                InstantClone = ([string](Get-Member1 $p 'source') -match 'INSTANT'); InHorizon = $true; Members = 0; Live = 0; Stale = 0; Dangling = 0
                StaleRecords = @(); DanglingDNs = @(); DN = ''; AdsPath = ''; Pseudo = $true
            })
        }
    }

    $icInternals = @($script:Records | Where-Object { $_.Status -eq 'Orphan' -and $_.Category -in 'Template', 'Replica', 'Parent' -and -not $inAnyPool.Contains($_.DN) })
    $pools.Add([pscustomobject]@{
        Index = 0; PoolId = '(instant clone internals)'; DisplayName = 'cp-template / cp-replica / cp-parent / replica-*'; Source = 'INTERNAL'
        InstantClone = $true; InHorizon = $false; Members = $icInternals.Count; Live = 0; Stale = $icInternals.Count; Dangling = 0
        StaleRecords = $icInternals; DanglingDNs = @(); DN = ''; AdsPath = ''; Pseudo = $true
    })

    $noPool = @($script:Records | Where-Object { $_.Status -eq 'Orphan' -and $_.Category -eq 'VM' -and -not $inAnyPool.Contains($_.DN) })
    $pools.Add([pscustomobject]@{
        Index = 0; PoolId = '(no pool)'; DisplayName = 'orphan pae-VM objects not referenced by any pool'; Source = 'NONE'
        InstantClone = $false; InHorizon = $false; Members = $noPool.Count; Live = 0; Stale = $noPool.Count; Dangling = 0
        StaleRecords = $noPool; DanglingDNs = @(); DN = ''; AdsPath = ''; Pseudo = $true
    })

    $i = 0
    $sorted = @($pools | Sort-Object @{ e = { $_.Pseudo } }, @{ e = { -not $_.InstantClone } }, PoolId)
    foreach ($p in $sorted) { $i++; $p.Index = $i }
    Write-Log "Pools: $(@($sorted | Where-Object { -not $_.Pseudo }).Count) in ADAM, $(@($sorted | Where-Object InstantClone).Count) instant clone (incl. internals)." OK
    $sorted
}
#endregion

#region ------------------------------------------------------------------ backup / change
function Invoke-FullBackup {
    if ($SkipBackup) { if (-not $script:BackupDone) { Write-Log 'Full LDAP backup SKIPPED by -SkipBackup.' WARN; $script:BackupDone = $true }; return }
    if ($script:BackupDone -or $WhatIfPreference) { return }
    $file = Join-Path $LogDirectory "$($script:RunId).ldap-backup.ldf"
    Write-Log "Running vdmexport -> $file"
    $out = & $script:VdmExport -f $file 2>&1 | Out-String
    Add-Content -Path $script:LogFile -Value $out -WhatIf:$false
    if ($LASTEXITCODE -ne 0) { throw "vdmexport exit code $LASTEXITCODE - aborting changes." }
    if (-not (Test-Path $file) -or (Get-Item $file).Length -lt 1024) { throw 'vdmexport output missing or too small - aborting changes.' }
    Write-Log "Full LDAP backup OK ($([math]::Round((Get-Item $file).Length / 1KB)) KB)" OK
    $script:BackupDone = $true
}

function Save-ObjectBackup([string] $Label, [string] $AdsPath, [string] $DN) {
    $entry = [ADSI]$AdsPath
    $h = [ordered]@{ distinguishedName = $DN; exportedAt = (Get-Date -Format 's') }
    foreach ($p in $entry.Properties.PropertyNames) {
        $h[$p] = @($entry.Properties[$p] | ForEach-Object { if ($_ -is [byte[]]) { 'base64:' + [Convert]::ToBase64String($_) } else { [string]$_ } })
    }
    $file = Join-Path (Join-Path $LogDirectory 'objects') ('{0:HHmmssfff}_{1}.json' -f (Get-Date), ($Label -replace '[^\w\.-]', '_'))
    $h | ConvertTo-Json -Depth 4 | Set-Content -Path $file -Encoding UTF8 -WhatIf:$false
    Write-Log "  object backup -> $file" VERBOSE
}

function Add-DeletionResult($Index, $Category, $Status, $Name, $DN, $Result, $Err, $Pool) {
    $script:Deletions.Add([pscustomobject]@{
        Time = (Get-Date -Format 's'); Pool = $Pool; Index = $Index; Category = $Category; Status = $Status
        Name = $Name; DN = $DN; Result = $Result; Error = $Err
    })
}

function Remove-AdamRecords {
    param([object[]] $Targets, [switch] $SkipConfirm)
    if (-not $Targets) { Write-Log 'Nothing selected.' WARN; return }

    $Targets | Format-Table Index, Category, Status, Pool, Name, DnsName, Children, DN -AutoSize | Out-String -Width 250 | Write-Host

    $risky = @($Targets | Where-Object { $_.Status -ne 'Orphan' -or -not $_.IsPaeVM })
    if ($risky) { Write-Log "$($risky.Count) selected object(s) are NOT clean pae-VM orphans (InUse/Unknown/other class)." WARN }

    if (-not $SkipConfirm -and -not $WhatIfPreference) {
        if ((Read-Choice "Type DELETE to remove $($Targets.Count) object(s) from ADAM") -cne 'DELETE') { Write-Log 'Delete cancelled by operator.' WARN; return }
    }

    try { Invoke-FullBackup } catch { Add-ErrorRecord 'Backup' 'vdmexport' $_; return }

    $yesToAllRisky = $false
    foreach ($rec in $Targets) {
        $res = 'Unknown'; $err = ''
        try {
            if ($rec.Status -eq 'Deleted') { $res = 'AlreadyDeleted'; continue }

            if (($rec.Status -ne 'Orphan' -or -not $rec.IsPaeVM) -and -not $SkipConfirm -and -not $WhatIfPreference -and -not $yesToAllRisky) {
                Write-Host "`n[$($rec.Index)] $($rec.Name) is $($rec.Status) / class $($rec.ObjectClass). Reason: $($rec.Reason)" -ForegroundColor Yellow
                $a = Read-Choice 'Delete anyway? [YES / no / ALL]'
                if ($a -ceq 'ALL') { $yesToAllRisky = $true }
                elseif ($a -cne 'YES') { $res = 'SkippedByOperator'; Write-Log "Skipped $($rec.DN)" WARN; continue }
            }

            # pre-change validation
            if ($ProtectedDnParts | Where-Object { $rec.DN -like "*$_*" }) { throw 'DN is in a protected location.' }
            if (-not [ADSI]::Exists($rec.AdsPath)) { $res = 'NotFound'; $rec.Status = 'Deleted'; Write-Log "Already gone: $($rec.DN)" WARN; continue }

            if ($WhatIfPreference) {
                $res = 'WhatIf'
                Write-Log "WHATIF would delete [$($rec.Category)] $($rec.Name) (+$($rec.Children) child object(s)) $($rec.DN)" WHATIF
                continue
            }

            Save-ObjectBackup "$($rec.Category)_$($rec.Name)" $rec.AdsPath $rec.DN
            ([ADSI]$rec.AdsPath).DeleteTree()

            # post-change validation
            Start-Sleep -Milliseconds 200
            if ([ADSI]::Exists($rec.AdsPath)) { throw 'Object still exists after DeleteTree().' }

            $rec.Status = 'Deleted'; $rec.Result = 'Deleted'; $res = 'Deleted'
            Write-Log "Deleted [$($rec.Category)] $($rec.Name) - $($rec.DN)" OK
        }
        catch {
            $res = 'Failed'; $err = $_.Exception.Message; $rec.Result = 'Failed'
            Add-ErrorRecord 'Delete' $rec.DN $_
        }
        finally {
            Add-DeletionResult $rec.Index $rec.Category $rec.Status $rec.Name $rec.DN $res $err $rec.Pool
            [void]$script:Selection.Remove($rec.Index)
        }
    }
}

function Remove-DanglingMemberRefs($Pool) {
    if ($Pool.Pseudo -or -not $Pool.AdsPath -or -not $script:SchemaAttrs['pae-MemberDN']) { return }
    try {
        $entry    = [ADSI]$Pool.AdsPath
        $dangling = @($entry.Properties['pae-MemberDN'] | ForEach-Object { [string]$_ } | Where-Object { -not [ADSI]::Exists((Get-AdsPath $_)) })
        if (-not $dangling) { Write-Log "  pool $($Pool.PoolId): no dangling member references" VERBOSE; return }

        if ($WhatIfPreference) {
            $dangling | ForEach-Object { Write-Log "WHATIF would remove pae-MemberDN '$_' from pool $($Pool.PoolId)" WHATIF }
            Add-DeletionResult '' 'PoolRef' '' $Pool.PoolId $Pool.DN 'WhatIf' "$($dangling.Count) ref(s)" $Pool.PoolId
            return
        }

        Invoke-FullBackup
        Save-ObjectBackup "pool_$($Pool.PoolId)" $Pool.AdsPath $Pool.DN
        foreach ($d in $dangling) { $entry.Properties['pae-MemberDN'].Remove($d) }
        $entry.CommitChanges()

        # post-change validation
        $check = [ADSI]$Pool.AdsPath
        $left  = @($check.Properties['pae-MemberDN'] | ForEach-Object { [string]$_ } | Where-Object { $dangling -contains $_ })
        if ($left) { throw "$($left.Count) dangling reference(s) still present after CommitChanges()." }

        Write-Log "Removed $($dangling.Count) dangling member reference(s) from pool $($Pool.PoolId)" OK
        Add-DeletionResult '' 'PoolRef' '' $Pool.PoolId $Pool.DN 'RefsRemoved' "$($dangling.Count) ref(s)" $Pool.PoolId
    }
    catch {
        Add-ErrorRecord 'PoolRefs' $Pool.PoolId $_
        Add-DeletionResult '' 'PoolRef' '' $Pool.PoolId $Pool.DN 'Failed' $_.Exception.Message $Pool.PoolId
    }
}

function Remove-StalePoolObject($Pool, [switch] $Unattended) {
    if ($Pool.Pseudo -or $Pool.InHorizon -or $SkipHorizon -or -not $Pool.AdsPath) { return }
    try {
        $poolEntry = [ADSI]$Pool.AdsPath
        $liveNow   = @($poolEntry.Properties['pae-MemberDN'] | ForEach-Object { [string]$_ } | Where-Object { [ADSI]::Exists((Get-AdsPath $_)) })
        if (@($liveNow).Count) { Write-Log "Pool object $($Pool.PoolId) not in Horizon but still has $(@($liveNow).Count) existing member(s) - left in place." WARN; return }

        if ($Unattended) { if (-not $RemoveStalePoolObjects) { Write-Log "Pool object $($Pool.PoolId) is stale (use -RemoveStalePoolObjects to delete)." WARN; return } }
        elseif (-not $WhatIfPreference) {
            if ((Read-Choice "Pool '$($Pool.PoolId)' is not in Horizon and has no members. Delete the pool object too? [YES/no]") -cne 'YES') { return }
        }

        if ($WhatIfPreference) { Write-Log "WHATIF would delete stale pool object $($Pool.DN)" WHATIF; Add-DeletionResult '' 'Pool' 'Stale' $Pool.PoolId $Pool.DN 'WhatIf' '' $Pool.PoolId; return }

        Invoke-FullBackup
        Save-ObjectBackup "poolobj_$($Pool.PoolId)" $Pool.AdsPath $Pool.DN
        ([ADSI]$Pool.AdsPath).DeleteTree()
        Start-Sleep -Milliseconds 200
        if ([ADSI]::Exists($Pool.AdsPath)) { throw 'Pool object still exists after DeleteTree().' }
        Write-Log "Deleted stale pool object $($Pool.PoolId)" OK
        Add-DeletionResult '' 'Pool' 'Stale' $Pool.PoolId $Pool.DN 'Deleted' '' $Pool.PoolId
    }
    catch {
        Add-ErrorRecord 'PoolObject' $Pool.PoolId $_
        Add-DeletionResult '' 'Pool' 'Stale' $Pool.PoolId $Pool.DN 'Failed' $_.Exception.Message $Pool.PoolId
    }
}
#endregion

#region ------------------------------------------------------------------ pool workflow
function Show-Pools($pools) {
    $pools | Format-Table Index,
        @{ n = 'IC'; e = { if ($_.InstantClone) { 'Y' } } },
        PoolId, DisplayName, Source, InHorizon, Members, Live,
        @{ n = 'Stale'; e = { $_.Stale } },
        Dangling -AutoSize | Out-String -Width 250 | Write-Host
}

function Invoke-PoolCleanup {
    param([switch] $Unattended)

    $script:Pools = @(Get-PoolRecords -Inventory $script:Inventory)
    $view = if ($InstantCloneOnly) { @($script:Pools | Where-Object InstantClone) } else { $script:Pools }

    Write-Host "`n================ Pools $(if ($InstantCloneOnly) { '(instant clone only)' }) ================" -ForegroundColor Cyan
    Show-Pools $view

    # ---- selection
    $selected = @()
    if ($Unattended) {
        foreach ($n in $PoolName) {
            switch ($n) {
                '*'     { $selected += $view }
                'IC'    { $selected += @($script:Pools | Where-Object InstantClone) }
                default {
                    $hit = @($script:Pools | Where-Object { $_.PoolId -eq $n -or $_.DisplayName -eq $n })
                    if (-not $hit) { Add-ErrorRecord 'PoolSelect' $n 'Pool not found.' }
                    $selected += $hit
                }
            }
        }
    }
    else {
        $hasGrid = [bool](Get-Command Out-GridView -ErrorAction SilentlyContinue)
        Write-Host ' Select pools: numbers (1,3,5-7) | A = all listed | I = all instant clone | S = all with stale/dangling | G = grid | Q = back'
        $ans = Read-Choice 'Pools'
        Write-Log "Pool selection input: $ans" VERBOSE
        switch -Regex ($ans) {
            '^[Qq]$' { return }
            '^[Aa]$' { $selected = $view }
            '^[Ii]$' { $selected = @($script:Pools | Where-Object InstantClone) }
            '^[Ss]$' { $selected = @($view | Where-Object { $_.Stale -gt 0 -or $_.Dangling -gt 0 }) }
            '^[Gg]$' {
                if (-not $hasGrid) { Write-Log 'Out-GridView not available.' WARN; return }
                $picked = $view | Select-Object Index, PoolId, DisplayName, Source, InstantClone, InHorizon, Members, Live, Stale, Dangling |
                    Out-GridView -Title 'Select pools to clean (Ctrl/Shift-click, then OK)' -PassThru
                $ids = @($picked | ForEach-Object { $_.Index })
                $selected = @($script:Pools | Where-Object { $ids -contains $_.Index })
            }
            default {
                $ids = @(ConvertTo-IndexList $ans $script:Pools.Count)
                $selected = @($script:Pools | Where-Object { $ids -contains $_.Index })
            }
        }
    }
    $selected = @($selected | Sort-Object Index -Unique)
    if (-not $selected) { Write-Log 'No pools selected.' WARN; return }

    # ---- plan
    $plan = foreach ($p in $selected) {
        [pscustomobject]@{
            Pool       = $p.PoolId
            Source     = $p.Source
            StaleVMs   = $p.Stale
            DanglingRf = $p.Dangling
            PoolObject = if (-not $p.Pseudo -and -not $p.InHorizon -and -not $SkipHorizon -and $p.Live -eq 0) { 'stale - offer delete' } else { 'keep' }
            LiveKept   = $p.Live
        }
    }
    Write-Host "`n---- Cleanup plan ----" -ForegroundColor Cyan
    $plan | Format-Table -AutoSize | Out-String -Width 250 | Write-Host
    $plan | ForEach-Object { Write-Log ("PLAN pool={0} staleVMs={1} danglingRefs={2} poolObject={3} liveKept={4}" -f $_.Pool, $_.StaleVMs, $_.DanglingRf, $_.PoolObject, $_.LiveKept) }

    $totalStale = ($selected | Measure-Object Stale -Sum).Sum
    $totalRefs  = ($selected | Measure-Object Dangling -Sum).Sum
    $anyPoolObj = [bool]($plan | Where-Object PoolObject -ne 'keep')
    if (-not $totalStale -and -not $totalRefs -and -not $anyPoolObj) { Write-Log 'Selected pools have nothing stale to clean.' OK; return }

    if (-not $WhatIfPreference -and -not ($Unattended -and $Force)) {
        if ((Read-Choice "Type DELETE to clean $totalStale stale object(s) and $totalRefs dangling ref(s) in $($selected.Count) pool(s)") -cne 'DELETE') {
            Write-Log 'Pool cleanup cancelled by operator.' WARN; return
        }
    }

    try { Invoke-FullBackup } catch { Add-ErrorRecord 'Backup' 'vdmexport' $_; return }

    # ---- execute per pool, automatically
    foreach ($p in $selected) {
        Write-Log "---- Cleaning pool $($p.PoolId) [$($p.Source)] ----"
        $targets = @($p.StaleRecords | Where-Object { $_.Status -eq 'Orphan' -and $Category -contains $_.Category })
        if ($targets) { Remove-AdamRecords -Targets $targets -SkipConfirm }
        else          { Write-Log "  no stale VM objects in $($p.PoolId)" VERBOSE }
        Remove-DanglingMemberRefs $p
        Remove-StalePoolObject $p -Unattended:$Unattended
    }
    Write-Log 'Pool cleanup finished. Re-scan ([R]) to verify.' OK
}
#endregion

#region ------------------------------------------------------------------ ClonePrep folders (instant clone internals)
function Get-DiskFolderKey([string] $FileName) {
    # "[ds01] cp-replica-1234/cp-replica-1234.vmdk" -> "ds01|cp-replica-1234"
    if ($FileName -match '^\[(?<ds>[^\]]+)\]\s*(?<path>.+)$') {
        $p = $Matches['path']; $i = $p.LastIndexOf('/')
        return ('{0}|{1}' -f $Matches['ds'], $(if ($i -ge 0) { $p.Substring(0, $i) } else { '' })).ToLowerInvariant()
    }
}

function Get-ClonePrepInventory {
    Write-Log "Scanning vCenter ClonePrep folders: $($ClonePrepFolder -join ', ')"

    $icPools = @($script:Inventory.Pools | Where-Object { [string](Get-Member1 $_ 'source') -match 'INSTANT' })
    $emptyIc = @($icPools | Where-Object { -not $script:Inventory.PoolMachineCount[[string](Get-Member1 $_ 'id')] })
    $busy    = @($icPools | Where-Object {
        ($_ | ConvertTo-Json -Depth 8 -Compress) -match '"instant_clone_(pending_image_state|operation|pending_image_progress)"\s*:\s*"(?!NONE|READY|COMPLETED)[A-Z_]+"'
    })
    Write-Log "Horizon instant clone pools: $($icPools.Count) (with 0 machines: $($emptyIc.Count), image operation in progress: $($busy.Count))"
    foreach ($b in $busy) { Write-Log "  pool $(Get-Member1 $b 'name') has an image operation in progress - Resync folder items will be marked Busy." WARN }

    $recsByName = New-Object System.Collections.Hashtable ([StringComparer]::OrdinalIgnoreCase)
    $recsByMoid = New-Object System.Collections.Hashtable ([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $script:Records) {
        foreach ($n in @($r.Name, $r.DnsName, $r.VmPath) | Where-Object { $_ } | ForEach-Object { Get-ShortName $_ } | Select-Object -Unique) {
            if (-not $recsByName[$n]) { $recsByName[$n] = New-Object System.Collections.Generic.List[object] }
            $recsByName[$n].Add($r)
        }
        if ($r.MOID) {
            if (-not $recsByMoid[$r.MOID]) { $recsByMoid[$r.MOID] = New-Object System.Collections.Generic.List[object] }
            $recsByMoid[$r.MOID].Add($r)
        }
    }

    $items = New-Object System.Collections.Generic.List[object]
    foreach ($vi in $script:ViSessions) {
        try {
            # disk-chain dependency map: folder key -> VMs whose disks chain back into that folder
            Write-Log "  [$($vi.Name)] building disk dependency map ..." VERBOSE
            $depMap = @{}
            foreach ($v in (Get-View -Server $vi -ViewType VirtualMachine -Property Name, Config.Files.VmPathName, Config.Hardware.Device)) {
                if (-not $v.Config) { continue }
                $own = Get-DiskFolderKey $v.Config.Files.VmPathName
                foreach ($d in @($v.Config.Hardware.Device | Where-Object { $_ -is [VMware.Vim.VirtualDisk] })) {
                    $b = if ($d.Backing.PSObject.Properties['Parent']) { $d.Backing.Parent } else { $null }
                    $guard = 0
                    while ($b -and $guard -lt 64) {
                        $key = Get-DiskFolderKey $b.FileName
                        if ($key -and $key -ne $own) {
                            if (-not $depMap[$key]) { $depMap[$key] = New-Object 'System.Collections.Generic.HashSet[string]' }
                            [void]$depMap[$key].Add($v.Name)
                        }
                        $b = if ($b.PSObject.Properties['Parent']) { $b.Parent } else { $null }
                        $guard++
                    }
                }
            }
            Write-Log "  [$($vi.Name)] dependency map has $($depMap.Count) parent disk folder(s)" VERBOSE

            foreach ($fname in $ClonePrepFolder) {
                $folders = @(Get-Folder -Server $vi -Type VM -Name $fname -ErrorAction SilentlyContinue)
                if (-not $folders) { Write-Log "  [$($vi.Name)] folder $fname not found" VERBOSE; continue }

                foreach ($vm in @(Get-VM -Server $vi -Location $folders -ErrorAction SilentlyContinue)) {
                    $moid = $vm.ExtensionData.MoRef.Value
                    $own  = Get-DiskFolderKey $vm.ExtensionData.Config.Files.VmPathName
                    $deps = if ($own -and $depMap[$own]) { @($depMap[$own]) } else { @() }

                    $cat = 'VM'
                    if     ($vm.Name -match '^cp-template-') { $cat = 'Template' }
                    elseif ($vm.Name -match '^cp-replica-')  { $cat = 'Replica' }
                    elseif ($vm.Name -match '^cp-parent-')   { $cat = 'Parent' }
                    elseif ($fname  -match 'Resync')         { $cat = 'Resync' }

                    $adam = New-Object System.Collections.Generic.List[object]
                    foreach ($x in @($recsByName[(Get-ShortName $vm.Name)]) + @($recsByMoid[$moid])) { if ($x -and -not $adam.Contains($x)) { $adam.Add($x) } }

                    if ($deps.Count) {
                        $status = 'Active'; $reason = "$($deps.Count) VM(s) use its disks: $(($deps | Select-Object -First 5) -join ', ')"
                    }
                    elseif ($fname -match 'Resync' -and $busy.Count) {
                        $status = 'Busy'; $reason = 'instant clone image operation in progress'
                    }
                    elseif ($SkipHorizon -and -not $AssumeEmptyPod) {
                        $status = 'Review'; $reason = 'no disk dependents; Horizon not queried'
                    }
                    elseif ($cat -eq 'Template' -and $icPools.Count) {
                        $status = 'Review'; $reason = "no disk dependents, but $($icPools.Count) instant clone pool(s) exist (templates are not disk-linked to replicas)"
                    }
                    elseif ($emptyIc.Count) {
                        $status = 'Review'; $reason = "no disk dependents, but $($emptyIc.Count) instant clone pool(s) have 0 machines and may still own it"
                    }
                    else {
                        $status = 'Orphan'; $reason = 'no VM uses its disks and no instant clone pool can own it'
                    }

                    $items.Add([pscustomobject]@{
                        Index       = 0
                        VCenter     = $vi.Name
                        Folder      = $fname
                        Category    = $cat
                        VMName      = $vm.Name
                        VMId        = $vm.Id
                        MOID        = $moid
                        PowerState  = [string]$vm.PowerState
                        Dependents  = $deps.Count
                        AdamRecords = $adam.Count
                        Status      = $status
                        Reason      = $reason
                        AdamRecs    = @($adam)
                        VmResult    = ''
                        AdamResult  = ''
                    })
                    Write-Log ("  [{0}] {1,-8} {2,-7} {3} deps={4} adam={5} ({6})" -f $fname, $cat, $status, $vm.Name, $deps.Count, $adam.Count, $reason) VERBOSE
                }
            }
        }
        catch {
            Add-ErrorRecord 'ClonePrepDiscovery' $vi.Name $_
            throw "ClonePrep discovery failed on $($vi.Name) - refusing to classify on partial data."
        }
    }

    # ADAM cp-* records whose VM no longer exists anywhere in the ClonePrep folders or vCenter
    $seen = New-Object 'System.Collections.Generic.HashSet[object]'
    foreach ($it in $items) { foreach ($r in $it.AdamRecs) { [void]$seen.Add($r) } }
    foreach ($r in $script:Records | Where-Object { $_.Category -in 'Template', 'Replica', 'Parent' -and $_.Status -eq 'Orphan' -and -not $seen.Contains($_) }) {
        $items.Add([pscustomobject]@{
            Index = 0; VCenter = ''; Folder = '(ADAM only - VM gone)'; Category = $r.Category; VMName = $r.Name; VMId = ''; MOID = $r.MOID
            PowerState = 'NotFound'; Dependents = 0; AdamRecords = 1; Status = 'Orphan'; Reason = 'pae record with no VM in vCenter'
            AdamRecs = @($r); VmResult = 'n/a'; AdamResult = ''
        })
    }

    $i = 0
    $sorted = @($items | Sort-Object Folder, @{ e = { switch ($_.Status) { 'Orphan' { 0 } 'Review' { 1 } 'Busy' { 2 } default { 3 } } } }, VMName)
    foreach ($it in $sorted) { $i++; $it.Index = $i }
    Write-Log ("ClonePrep: {0} item(s) - Orphan {1}, Review {2}, Active {3}, Busy {4}" -f $sorted.Count,
        @($sorted | Where-Object Status -eq 'Orphan').Count, @($sorted | Where-Object Status -eq 'Review').Count,
        @($sorted | Where-Object Status -eq 'Active').Count, @($sorted | Where-Object Status -eq 'Busy').Count) OK
    $sorted
}

function Show-ClonePrep($items) {
    if (-not $items) { Write-Host '(none)'; return }
    $items | Format-Table Index, Folder, Category, Status, VMName, PowerState, Dependents, AdamRecords, Reason -AutoSize |
        Out-String -Width 300 | Write-Host
}

function Get-IcCleanupPath {
    @("$env:ProgramFiles\Omnissa\Horizon\Server\tools\bin\iccleanup.cmd",
      "$env:ProgramFiles\VMware\VMware View\Server\tools\bin\iccleanup.cmd") | Where-Object { Test-Path $_ } | Select-Object -First 1
}

function Remove-ClonePrepItems {
    param([object[]] $Items, [switch] $Unattended)
    if (-not $Items) { Write-Log 'Nothing selected.' WARN; return }

    $blocked = @($Items | Where-Object { $_.Status -in 'Active', 'Busy' })
    foreach ($b in $blocked) { Write-Log "Refusing [$($b.Index)] $($b.VMName): $($b.Status) - $($b.Reason)" WARN }
    $Items = @($Items | Where-Object { $_.Status -notin 'Active', 'Busy' })
    if ($Unattended) {
        $rev = @($Items | Where-Object Status -eq 'Review')
        if ($rev) { Write-Log "Unattended: skipping $($rev.Count) Review item(s) - clean those interactively." WARN }
        $Items = @($Items | Where-Object Status -eq 'Orphan')
    }
    if (-not $Items) { Write-Log 'Nothing eligible to clean.' WARN; return }

    Show-ClonePrep $Items
    $deleteVMs = [bool]$DeleteClonePrepVMs
    if (-not $WhatIfPreference -and -not ($Unattended -and $Force)) {
        if ((Read-Choice "Type DELETE to remove ADAM pae records for $($Items.Count) ClonePrep item(s)") -cne 'DELETE') { Write-Log 'ClonePrep cleanup cancelled.' WARN; return }
        if (-not $Unattended -and -not $deleteVMs) {
            $deleteVMs = (Read-Choice 'Also delete the VMs from vCenter (protected VMs will be reported for iccleanup)? [YES/no]') -ceq 'YES'
        }
    }
    Write-Log "ClonePrep cleanup: $($Items.Count) item(s), deleteVMs=$deleteVMs, whatIf=$WhatIfPreference"

    try { Invoke-FullBackup } catch { Add-ErrorRecord 'Backup' 'vdmexport' $_; return }

    $reviewYesAll = $false
    foreach ($it in $Items) {
        try {
            if ($it.Status -eq 'Review' -and -not $Unattended -and -not $WhatIfPreference -and -not $reviewYesAll) {
                Write-Host "`n[$($it.Index)] $($it.VMName) is REVIEW: $($it.Reason)" -ForegroundColor Yellow
                $a = Read-Choice 'Clean it anyway? [YES / no / ALL]'
                if ($a -ceq 'ALL') { $reviewYesAll = $true }
                elseif ($a -cne 'YES') { $it.VmResult = 'Skipped'; $it.AdamResult = 'Skipped'; Write-Log "Skipped $($it.VMName)" WARN; continue }
            }

            # ---- vCenter VM
            if ($deleteVMs -and $it.VMId) {
                $srv = $script:ViSessions | Where-Object Name -eq $it.VCenter | Select-Object -First 1
                if ($WhatIfPreference) { $it.VmResult = 'WhatIf'; Write-Log "WHATIF would delete VM $($it.VMName) ($($it.MOID)) on $($it.VCenter)" WHATIF }
                else {
                    try {
                        $vm = Get-VM -Server $srv -Id $it.VMId
                        if ($vm.PowerState -ne 'PoweredOff') { Write-Log "  powering off $($it.VMName)" VERBOSE; Stop-VM -VM $vm -Kill -Confirm:$false -WhatIf:$false | Out-Null }
                        Remove-VM -VM $vm -DeletePermanently -Confirm:$false -WhatIf:$false
                        Start-Sleep -Seconds 1
                        if (Get-VM -Server $srv -Id $it.VMId -ErrorAction SilentlyContinue) { throw 'VM still exists after Remove-VM.' }
                        $it.VmResult = 'Deleted'; Write-Log "Deleted VM $($it.VMName) from $($it.VCenter)" OK
                    }
                    catch {
                        if ($_.Exception.Message -match 'disabled|not allowed|protect|permission') {
                            $it.VmResult = 'Protected'
                            $script:ProtectedVMs.Add($it)
                            Write-Log "VM $($it.VMName) is protected by Horizon - unprotect/delete it with iccleanup.cmd. ($($_.Exception.Message))" WARN
                        }
                        else { $it.VmResult = 'Failed'; Add-ErrorRecord 'ClonePrepVM' $it.VMName $_ }
                    }
                }
            }
            elseif (-not $it.VMId) { $it.VmResult = 'n/a' }
            else { $it.VmResult = 'Kept' }

            # ---- ADAM pae records
            if ($it.AdamRecs.Count) {
                foreach ($r in $it.AdamRecs) { if (-not $r.Pool) { $r.Pool = $it.Folder } }
                Remove-AdamRecords -Targets $it.AdamRecs -SkipConfirm
                $states = @($it.AdamRecs | ForEach-Object { if ($WhatIfPreference) { 'WhatIf' } elseif ($_.Status -eq 'Deleted') { 'Deleted' } else { 'Failed' } }) | Select-Object -Unique
                $it.AdamResult = $states -join '/'
            }
            else { $it.AdamResult = 'NoRecord'; Write-Log "  no ADAM pae record matched $($it.VMName)" VERBOSE }
        }
        catch { Add-ErrorRecord 'ClonePrep' $it.VMName $_ }
        finally {
            Add-DeletionResult $it.Index "ClonePrep-$($it.Category)" $it.Status $it.VMName $it.Folder "VM=$($it.VmResult); ADAM=$($it.AdamResult)" '' $it.Folder
        }
    }

    if ($script:ProtectedVMs.Count) {
        $ic = Get-IcCleanupPath
        Write-Log "$($script:ProtectedVMs.Count) VM(s) are Horizon-protected and still in vCenter:" WARN
        $script:ProtectedVMs | ForEach-Object { Write-Log "   $($_.VCenter)  $($_.Folder)  $($_.VMName)" WARN }
        Write-Log "Remove them with the supported tool: $(if ($ic) { $ic } else { 'iccleanup.cmd (Connection Server tools\bin)' }) -vc <vcenter> -uid <user@domain> [-skipCertVeri]  then 'list', 'unprotect', 'delete'." WARN
        if ($ic -and -not $Unattended -and -not $WhatIfPreference) {
            if ((Read-Choice 'Launch iccleanup.cmd now for the first vCenter? [YES/no]') -ceq 'YES') {
                $user = Read-Choice 'vCenter user for iccleanup (user@domain)'
                Write-Log "Launching $ic -vc $($script:ProtectedVMs[0].VCenter) -uid $user"
                & $ic -vc $script:ProtectedVMs[0].VCenter -uid $user $(if ($SkipCertificateCheck) { '-skipCertVeri' })
                Write-Log "iccleanup exited with code $LASTEXITCODE"
            }
        }
    }
    Write-Log 'ClonePrep cleanup finished. Re-scan to verify.' OK
}

function Invoke-ClonePrepCleanup {
    param([switch] $Unattended)
    $script:ClonePrep = @(Get-ClonePrepInventory)
    Write-Host "`n================ ClonePrep folders ================" -ForegroundColor Cyan
    Show-ClonePrep $script:ClonePrep
    if (-not $script:ClonePrep) { return }

    if ($Unattended) { Remove-ClonePrepItems -Items $script:ClonePrep -Unattended; return }

    $hasGrid = [bool](Get-Command Out-GridView -ErrorAction SilentlyContinue)
    Write-Host ' Select: numbers (1,3,5-7) | A = all Orphan | F = all Orphan in a folder | V = all Orphan+Review | G = grid | Q = back'
    $ans = Read-Choice 'ClonePrep'
    Write-Log "ClonePrep selection input: $ans" VERBOSE
    $sel = @()
    switch -Regex ($ans) {
        '^[Qq]$' { return }
        '^[Aa]$' { $sel = @($script:ClonePrep | Where-Object Status -eq 'Orphan') }
        '^[Vv]$' { $sel = @($script:ClonePrep | Where-Object { $_.Status -in 'Orphan', 'Review' }) }
        '^[Ff]$' {
            $f = Read-Choice "Folder name (or part of it: Template, Parent, Replica, Resync, ADAM)"
            $sel = @($script:ClonePrep | Where-Object { $_.Status -eq 'Orphan' -and $_.Folder -like "*$f*" })
        }
        '^[Gg]$' {
            if (-not $hasGrid) { Write-Log 'Out-GridView not available.' WARN; return }
            $ids = @($script:ClonePrep | Select-Object Index, Folder, Category, Status, VMName, PowerState, Dependents, AdamRecords, Reason |
                Out-GridView -Title 'Select ClonePrep items to clean' -PassThru | ForEach-Object { $_.Index })
            $sel = @($script:ClonePrep | Where-Object { $ids -contains $_.Index })
        }
        default {
            $ids = @(ConvertTo-IndexList $ans $script:ClonePrep.Count)
            $sel = @($script:ClonePrep | Where-Object { $ids -contains $_.Index })
        }
    }
    Remove-ClonePrepItems -Items $sel
}
#endregion

#region ------------------------------------------------------------------ ghost farms
function ConvertTo-LdapFilterValue([string] $Value) {
    $Value -replace '\\', '\5c' -replace '\*', '\2a' -replace '\(', '\28' -replace '\)', '\29' -replace "`0", '\00'
}

function Get-RdnValue([string] $DN) {
    if ($DN -match '^[^=]+=((?:\\.|[^,])*)') { $Matches[1] -replace '\\(.)', '$1' } else { $DN }
}

# Every object that references $DN through any DN-syntax pae-* attribute (own subtree excluded).
# Returns $null when references cannot be verified.
function Find-DnReferences([string] $DN) {
    $attrs = @($script:DnRefAttrs)
    if (-not $attrs) { return $null }
    $v      = ConvertTo-LdapFilterValue $DN
    $filter = '(|' + (($attrs | ForEach-Object { "($_=$v)" }) -join '') + ')'
    $s = New-Object DirectoryServices.DirectorySearcher([ADSI](Get-AdsPath $BaseDN), $filter)
    $s.PageSize = 1000; $s.SearchScope = 'Subtree'
    $refs = New-Object System.Collections.Generic.List[object]
    try {
        foreach ($r in $s.FindAll()) {
            $rdn = Get-Prop1 $r 'distinguishedName'
            if ($rdn -eq $DN -or $rdn.EndsWith(",$DN", [StringComparison]::OrdinalIgnoreCase)) { continue }
            $hit = @(foreach ($a in $attrs) { foreach ($val in @(Get-Prop $r $a)) { if ($val -and [string]$val -eq $DN) { [pscustomobject]@{ Attr = $a; Value = [string]$val } } } })
            if (-not $hit) { continue }
            $classes = @(Get-Prop $r 'objectClass')
            $refs.Add([pscustomobject]@{
                DN = $rdn; AdsPath = $r.Path; Cn = (Get-Prop1 $r 'cn'); Display = (Get-Prop1 $r 'pae-DisplayName')
                Class = ($classes | Select-Object -Last 1); IsPool = ($classes -contains 'pae-ServerPool'); Values = $hit
            })
        }
    }
    finally { $s.Dispose() }
    [pscustomobject]@{ Refs = $refs.ToArray() }
}

# '' = referrer is itself stale (reference may be stripped); otherwise the reason the farm must stay.
function Get-RefBlocker($Ref, $Inventory, $RecByDn) {
    if ($SkipHorizon -and -not $AssumeEmptyPod) { return "referenced by $($Ref.DN) (Horizon skipped)" }
    $rec = $RecByDn[$Ref.DN]
    if ($rec) {
        if ($rec.Status -in 'InUse', 'Unknown') { return "referenced by $($rec.Status) VM $($rec.Name)" }
        return ''
    }
    if ($Ref.IsPool -and -not $SkipHorizon) {
        if (-not $Inventory.AppPoolsOk) { return "referenced by pool $($Ref.Cn) (application pools not verifiable)" }
        foreach ($n in @($Ref.Cn, $Ref.Display)) { if ($n -and $Inventory.HvPoolNames.Contains([string]$n)) { return "used by Horizon pool/app '$n'" } }
    }
    ''
}

function Get-FarmRecords {
    param($Inventory)
    Write-Log 'Discovering RDS farm objects and farm references ...'
    $script:FarmDNs.Clear()

    $hvKeys = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    foreach ($f in $Inventory.Farms) { foreach ($k in 'id', 'name', 'display_name') { $v = Get-Member1 $f $k; if ($v) { [void]$hvKeys.Add([string]$v) } } }
    $explicitIds = @(@($FarmId) + @($script:ExtraFarmIds) | Where-Object { $_ -and $_ -ne '*' })

    $recByDn = New-Object System.Collections.Hashtable ([StringComparer]::OrdinalIgnoreCase)
    foreach ($r in $script:Records) { $recByDn[$r.DN] = $r }

    # 1. values of farm-named DN attributes = farms something still points at
    $refsOk     = $true
    $refTargets = New-Object System.Collections.Hashtable ([StringComparer]::OrdinalIgnoreCase)
    $farmAttrs  = @($script:DnRefAttrs | Where-Object { $_ -match 'farm' })
    if ($farmAttrs) {
        try {
            $s = New-Object DirectoryServices.DirectorySearcher([ADSI](Get-AdsPath $BaseDN), ('(|' + (($farmAttrs | ForEach-Object { "($_=*)" }) -join '') + ')'))
            $s.PageSize = 1000; $s.SearchScope = 'Subtree'
            foreach ($r in $s.FindAll()) { foreach ($a in $farmAttrs) { foreach ($v in @(Get-Prop $r $a)) { if ($v) { $refTargets[[string]$v] = $true } } } }
            $s.Dispose()
        }
        catch { $refsOk = $false; Add-ErrorRecord 'FarmDiscovery' 'farm reference search' $_ }
    }
    else { Write-Log '  no farm-named DN attributes in schema - farms found by class, Horizon match or -FarmId only' VERBOSE }
    if (-not $script:DnRefAttrs) { $refsOk = $false; Write-Log 'No DN-syntax pae-* attributes found: farm references cannot be verified, nothing will be marked Ghost.' WARN }

    # 2. farm objects
    $items = New-Object System.Collections.Generic.List[object]
    $seen  = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $classFilter = '(|(objectClass=pae-ServerPool)' + ((@($script:FarmClasses) | ForEach-Object { "(objectClass=$_)" }) -join '') + ')'
    $searcher = New-Object DirectoryServices.DirectorySearcher([ADSI](Get-AdsPath $BaseDN), $classFilter)
    $searcher.PageSize = 1000; $searcher.SearchScope = 'Subtree'
    foreach ($r in $searcher.FindAll()) {
        try {
            $dn = Get-Prop1 $r 'distinguishedName'; $cn = Get-Prop1 $r 'cn'; $display = Get-Prop1 $r 'pae-DisplayName'
            $classes = @(Get-Prop $r 'objectClass')
            $why = @()
            if ($classes | Where-Object { @($script:FarmClasses) -contains $_ })          { $why += 'farm class' }
            if ($hvKeys.Contains([string]$cn) -or ($display -and $hvKeys.Contains($display))) { $why += 'Horizon farm' }
            if ($refTargets.ContainsKey($dn))                                             { $why += 'referenced as farm' }
            if ($explicitIds -contains $cn -or ($display -and $explicitIds -contains $display)) { $why += 'named by operator' }
            if (-not $why) { continue }
            if ($ProtectedDnParts | Where-Object { $dn -like "*$_*" }) { Write-Log "  skip protected location: $dn" VERBOSE; continue }
            [void]$seen.Add($dn); [void]$script:FarmDNs.Add($dn)

            $members  = @(Get-Prop $r 'pae-MemberDN' | Where-Object { $_ } | ForEach-Object { [string]$_ })
            $stale    = @(); $blockers = @(); $liveHosts = 0
            foreach ($m in $members) {
                $rec = $recByDn[$m]
                if ($rec) {
                    if (-not $rec.Pool) { $rec.Pool = "farm:$cn" }
                    if ($rec.Status -eq 'Orphan') { $stale += $rec }
                    elseif ($rec.Status -ne 'Deleted') { $liveHosts++; $blockers += "RDS host $($rec.Name) is $($rec.Status)" }
                }
                elseif ([ADSI]::Exists((Get-AdsPath $m))) { $liveHosts++; $blockers += "member object still exists: $m" }
            }

            $ghostRefs = @()
            $refs = if ($refsOk) { Find-DnReferences $dn } else { $null }
            if (-not $refs) { $blockers += 'reference check unavailable' }
            else { foreach ($ref in $refs.Refs) { $b = Get-RefBlocker $ref $Inventory $recByDn; if ($b) { $blockers += $b } else { $ghostRefs += $ref } } }

            $hvHosts = 0; foreach ($k in @($cn, $display) | Where-Object { $_ }) { $hvHosts += [int]$Inventory.RdsByFarm[[string]$k] }
            if ($hvHosts) { $blockers += "Horizon lists $hvHosts RDS host(s) for it" }

            $child = New-Object DirectoryServices.DirectorySearcher($r.GetDirectoryEntry(), '(objectClass=*)')
            $child.SearchScope = 'OneLevel'
            $children = @($child.FindAll()).Count

            if     ($why -contains 'Horizon farm') { $status = 'Active' }
            elseif ($Inventory.HvPoolNames.Contains([string]$cn) -or ($display -and $Inventory.HvPoolNames.Contains($display))) { $status = 'Active'; $why += 'name matches a Horizon pool' }
            elseif ($SkipHorizon -and -not $AssumeEmptyPod) { $status = 'Unknown' }
            elseif ($blockers) { $status = 'Blocked' }
            else               { $status = 'Ghost' }

            $items.Add([pscustomobject]@{
                Index = 0; Kind = 'Object'; FarmId = $cn; DisplayName = $display; Status = $status; InHorizon = ($status -eq 'Active')
                Members = $members.Count; StaleHosts = $stale.Count; LiveHosts = $liveHosts; Children = $children; Refs = $ghostRefs.Count
                StaleRecords = $stale; GhostRefs = $ghostRefs; Reason = (@($why) + @($blockers)) -join '; '
                DN = $dn; AdsPath = $r.Path; Result = ''
            })
            Write-Log "  farm $cn status=$status members=$($members.Count) stale=$($stale.Count) refs=$($ghostRefs.Count) ($((@($why) + @($blockers)) -join '; '))" VERBOSE
        }
        catch { Add-ErrorRecord 'FarmDiscovery' ([string]$r.Path) $_ }
    }
    $searcher.Dispose()

    # 3. ghost farm IDs: references to farm DNs that no longer exist
    foreach ($target in @($refTargets.Keys)) {
        try {
            if ($seen.Contains($target)) { continue }
            if ([ADSI]::Exists((Get-AdsPath $target))) { Write-Log "  farm reference target exists but is not a farm-type object: $target" VERBOSE; continue }
            $refs = Find-DnReferences $target
            $ghostRefs = @(); $blockers = @()
            foreach ($ref in @($refs.Refs)) { $ghostRefs += $ref; $b = Get-RefBlocker $ref $Inventory $recByDn; if ($b) { $blockers += $b } }
            $status = if ($SkipHorizon -and -not $AssumeEmptyPod) { 'Unknown' } elseif ($blockers) { 'Review' } else { 'Ghost' }
            $items.Add([pscustomobject]@{
                Index = 0; Kind = 'ReferenceOnly'; FarmId = (Get-RdnValue $target); DisplayName = '(farm object missing)'; Status = $status; InHorizon = $false
                Members = 0; StaleHosts = 0; LiveHosts = 0; Children = 0; Refs = $ghostRefs.Count
                StaleRecords = @(); GhostRefs = $ghostRefs; Reason = (@('dangling farm reference') + @($blockers)) -join '; '
                DN = $target; AdsPath = (Get-AdsPath $target); Result = ''
            })
        }
        catch { Add-ErrorRecord 'FarmDiscovery' $target $_ }
    }

    # validation: if Horizon has farms but none matched, ID matching is not trustworthy here
    if (-not $SkipHorizon -and @($Inventory.Farms).Count -gt 0 -and -not @($items | Where-Object { $_.Status -eq 'Active' }).Count) {
        Write-Log "Horizon reports $(@($Inventory.Farms).Count) farm(s) but none matched an ADAM object - ghost farm objects downgraded to Review." WARN
        foreach ($i in $items) { if ($i.Status -eq 'Ghost' -and $i.Kind -eq 'Object') { $i.Status = 'Review'; $i.Reason += '; no Horizon farm matched any ADAM farm' } }
    }

    $order  = @{ Ghost = 0; Review = 1; Blocked = 2; Unknown = 3; Active = 4 }
    $sorted = @($items | Sort-Object @{ e = { $order[$_.Status] } }, FarmId)
    $n = 0; foreach ($i in $sorted) { $n++; $i.Index = $n }
    Write-Log ("Farms: {0} ghost, {1} review, {2} blocked, {3} unknown, {4} active" -f @($sorted | Where-Object Status -eq 'Ghost').Count, @($sorted | Where-Object Status -eq 'Review').Count,
        @($sorted | Where-Object Status -eq 'Blocked').Count, @($sorted | Where-Object Status -eq 'Unknown').Count, @($sorted | Where-Object Status -eq 'Active').Count) OK
    $sorted
}

function Show-Farms($farms) {
    if (-not $farms) { Write-Host '(no farm objects or farm references found in ADAM)'; return }
    $farms | Format-Table Index, Status, Kind, FarmId, DisplayName, Members, StaleHosts, LiveHosts, Children, Refs, Reason -AutoSize |
        Out-String -Width 300 | Write-Host
}

function Remove-DnReference($Ref, [string] $TargetDN, [string] $Label) {
    $attrList = ($Ref.Values | ForEach-Object Attr) -join ','
    try {
        if ($ProtectedDnParts | Where-Object { $Ref.DN -like "*$_*" }) { throw "referrer $($Ref.DN) is in a protected location - fix manually." }
        if ($WhatIfPreference) {
            Write-Log "WHATIF would remove $attrList='$TargetDN' from $($Ref.DN)" WHATIF
            Add-DeletionResult '' 'FarmRef' '' $Ref.Cn $Ref.DN 'WhatIf' $attrList $Label
            return
        }
        Save-ObjectBackup "farmref_$($Ref.Cn)" $Ref.AdsPath $Ref.DN
        $entry = [ADSI]$Ref.AdsPath
        foreach ($v in $Ref.Values) { $entry.Properties[$v.Attr].Remove($v.Value) }
        $entry.CommitChanges()

        $check = [ADSI]$Ref.AdsPath
        foreach ($v in $Ref.Values) {
            if (@($check.Properties[$v.Attr] | Where-Object { [string]$_ -eq $TargetDN }).Count) { throw "$($v.Attr) still references the farm after CommitChanges()." }
        }
        Write-Log "Removed farm reference ($attrList) from $($Ref.DN)" OK
        Add-DeletionResult '' 'FarmRef' '' $Ref.Cn $Ref.DN 'RefsRemoved' $attrList $Label
    }
    catch {
        Add-DeletionResult '' 'FarmRef' '' $Ref.Cn $Ref.DN 'Failed' $_.Exception.Message $Label
        throw
    }
}

function Remove-GhostFarms {
    param([object[]] $Items, [switch] $Unattended)
    $todo = New-Object System.Collections.Generic.List[object]
    foreach ($f in $Items) {
        switch ($f.Status) {
            'Ghost' { $todo.Add($f) }
            'Review' {
                if ($Unattended) { Write-Log "Farm $($f.FarmId) needs review - skipped unattended. $($f.Reason)" WARN }
                else {
                    Write-Host "`nFarm $($f.FarmId) is Review: $($f.Reason)" -ForegroundColor Yellow
                    if ((Read-Choice 'Clean it anyway? [YES/no]') -ceq 'YES') { $todo.Add($f) } else { Write-Log "Skipped review farm $($f.FarmId)" WARN }
                }
            }
            default { Write-Log "Farm $($f.FarmId) is $($f.Status) - not touched. $($f.Reason)" WARN }
        }
    }
    if (-not $todo.Count) { Write-Log 'No ghost farms to clean.' WARN; return }

    Write-Host "`nGhost farm cleanup plan:" -ForegroundColor Cyan
    $todo | Format-Table Index, Kind, FarmId, DisplayName,
        @{ n = 'DeleteHosts'; e = { $_.StaleHosts } }, @{ n = 'StripRefs'; e = { $_.Refs } }, @{ n = 'DeleteObject'; e = { $_.Kind -eq 'Object' } }, DN -AutoSize |
        Out-String -Width 300 | Write-Host

    if (-not $WhatIfPreference -and -not ($Unattended -and $Force)) {
        if ((Read-Choice "Type DELETE to clean $($todo.Count) ghost farm(s)") -cne 'DELETE') { Write-Log 'Farm cleanup cancelled by operator.' WARN; return }
    }
    try { Invoke-FullBackup } catch { Add-ErrorRecord 'Backup' 'vdmexport' $_; return }

    foreach ($f in $todo) {
        $label = "farm:$($f.FarmId)"
        Write-Log "---- ghost farm $($f.FarmId) [$($f.Kind)] ----"
        try {
            if ($ProtectedDnParts | Where-Object { $f.DN -like "*$_*" }) { throw 'Farm DN is in a protected location.' }

            # 1. orphan RDS host records
            if ($f.StaleRecords) {
                Remove-AdamRecords -Targets $f.StaleRecords -SkipConfirm
                $left = @($f.StaleRecords | Where-Object { $_.Status -ne 'Deleted' })
                if ($left.Count -and -not $WhatIfPreference) { throw "$($left.Count) RDS host record(s) not deleted - farm left in place." }
            }

            # 2. references from stale objects
            foreach ($ref in $f.GhostRefs) { Remove-DnReference $ref $f.DN $label }

            # 3. the farm object itself
            if ($f.Kind -eq 'Object') {
                if (-not [ADSI]::Exists($f.AdsPath)) { Write-Log "Farm object already gone: $($f.DN)" WARN }
                elseif ($WhatIfPreference) {
                    Write-Log "WHATIF would delete farm object $($f.FarmId) (+$($f.Children) child object(s)) $($f.DN)" WHATIF
                    Add-DeletionResult '' 'Farm' $f.Status $f.FarmId $f.DN 'WhatIf' '' $label
                }
                else {
                    $entry   = [ADSI]$f.AdsPath
                    $liveNow = @($entry.Properties['pae-MemberDN'] | ForEach-Object { [string]$_ } | Where-Object { [ADSI]::Exists((Get-AdsPath $_)) })
                    if ($liveNow.Count) { throw "Farm still has $($liveNow.Count) existing member(s) - left in place." }
                    Save-ObjectBackup "farm_$($f.FarmId)" $f.AdsPath $f.DN
                    $entry.DeleteTree()
                    Start-Sleep -Milliseconds 200
                    if ([ADSI]::Exists($f.AdsPath)) { throw 'Farm object still exists after DeleteTree().' }
                    Write-Log "Deleted ghost farm object $($f.FarmId)" OK
                    Add-DeletionResult '' 'Farm' $f.Status $f.FarmId $f.DN 'Deleted' '' $label
                }
            }

            # 4. post-change validation
            if ($WhatIfPreference) { $f.Result = 'WhatIf'; continue }
            $after = Find-DnReferences $f.DN
            if ($after -and @($after.Refs).Count) {
                Write-Log "  $(@($after.Refs).Count) object(s) still reference $($f.FarmId): $((@($after.Refs) | ForEach-Object DN) -join ' | ')" WARN
                $f.Result = 'CleanedWithRefsLeft'
            }
            else { Write-Log "  validation: no remaining references to $($f.FarmId)" OK; $f.Result = 'Cleaned' }
            $f.Status = 'Cleaned'
            [void]$script:FarmDNs.Remove($f.DN)
        }
        catch {
            $f.Result = 'Failed'
            Add-ErrorRecord 'Farm' $f.FarmId $_
            Add-DeletionResult '' 'Farm' $f.Status $f.FarmId $f.DN 'Failed' $_.Exception.Message $label
        }
    }
}

function Invoke-FarmCleanup {
    param([switch] $Unattended)
    $script:Farms = @(Get-FarmRecords -Inventory $script:Inventory)

    if ($Unattended) {
        foreach ($id in @($FarmId | Where-Object { $_ -ne '*' })) {
            if (-not @($script:Farms | Where-Object { $_.FarmId -eq $id -or $_.DisplayName -eq $id }).Count) { Write-Log "-FarmId '$id' not found in ADAM." WARN }
        }
        $wanted = @($script:Farms | Where-Object { $FarmId -contains '*' -or $FarmId -contains $_.FarmId -or ($_.DisplayName -and $FarmId -contains $_.DisplayName) })
        Show-Farms $wanted
        Remove-GhostFarms -Items $wanted -Unattended
        return
    }

    while ($true) {
        Show-Farms $script:Farms
        $c = Read-Choice 'Farms: numbers (1,3-5) | A = all Ghost | X = add ADAM pool id as farm | G = grid | Q = back'
        Write-Log "Farm menu choice: $c" VERBOSE
        $pick = @()
        switch ($c.ToUpperInvariant()) {
            'Q' { return }
            ''  { }
            'A' { $pick = @($script:Farms | Where-Object Status -eq 'Ghost') }
            'X' {
                $id = Read-Choice 'cn or display name of the ADAM pae-ServerPool that is a ghost farm'
                if ($id) { $script:ExtraFarmIds += $id; $script:Farms = @(Get-FarmRecords -Inventory $script:Inventory) }
            }
            'G' {
                if (Get-Command Out-GridView -ErrorAction SilentlyContinue) {
                    $sel  = $script:Farms | Select-Object Index, Status, Kind, FarmId, DisplayName, StaleHosts, LiveHosts, Refs, Reason, DN |
                        Out-GridView -Title 'Select farms to clean (Ctrl/Shift-click, then OK)' -PassThru
                    $pick = @(foreach ($s in $sel) { $script:Farms[$s.Index - 1] })
                }
                else { Write-Log 'Out-GridView not available on this host.' WARN }
            }
            default { $pick = @(foreach ($i in (ConvertTo-IndexList $c $script:Farms.Count)) { $script:Farms[$i - 1] }) }
        }
        if (-not $pick.Count) { continue }
        Remove-GhostFarms -Items $pick
        $script:Farms = @(Get-FarmRecords -Inventory $script:Inventory)
    }
}
#endregion

#region ------------------------------------------------------------------ interactive
function Show-Summary {
    $live = @($script:Records | Where-Object { $_.Status -ne 'Deleted' })
    Write-Host ''
    Write-Host '================ ADAM cleanup summary ================' -ForegroundColor Cyan
    if (-not $live) { Write-Host '(no VM-type objects remaining)' }
    $live | Group-Object Category | Sort-Object Name | ForEach-Object {
        $g = $_.Group
        '{0,-9} total {1,4} | Orphan {2,4} | InUse {3,4} | Unknown {4,4}' -f $_.Name, $g.Count,
            @($g | Where-Object Status -eq 'Orphan').Count, @($g | Where-Object Status -eq 'InUse').Count, @($g | Where-Object Status -eq 'Unknown').Count
    } | Write-Host
    if ($script:Farms) {
        Write-Host ('Farms     ghost {0,4} | review {1,4} | blocked {2,4} | active {3,4}' -f @($script:Farms | Where-Object Status -eq 'Ghost').Count,
            @($script:Farms | Where-Object Status -eq 'Review').Count, @($script:Farms | Where-Object Status -eq 'Blocked').Count, @($script:Farms | Where-Object Status -eq 'Active').Count)
    }
    Write-Host ('Deleted this session: {0}   Selected: {1}   Errors: {2}' -f @($script:Records | Where-Object Status -eq 'Deleted').Count, $script:Selection.Count, $script:ErrorList.Count)
    Write-Host '======================================================' -ForegroundColor Cyan
}

function Show-Records($recs) {
    if (-not $recs) { Write-Host '(none)'; return }
    $recs | Format-Table @{ n = 'Sel'; e = { if ($script:Selection.Contains($_.Index)) { '*' } } },
        Index, Category, Status, Pool, Name, DnsName, MOID, InHorizon, InVCenter, Children -AutoSize |
        Out-String -Width 250 | Write-Host
}

function Invoke-Rescan {
    $script:Selection.Clear()
    $script:Inventory = Get-SourceInventory
    $script:Records   = Get-AdamObjects -Inventory $script:Inventory
    $script:Farms     = @(Get-FarmRecords -Inventory $script:Inventory)
    $script:Pools     = @(Get-PoolRecords -Inventory $script:Inventory)
}

function Start-InteractiveMenu {
    $hasGrid = [bool](Get-Command Out-GridView -ErrorAction SilentlyContinue)
    while ($true) {
        Show-Summary
        Write-Host @"
 [C] CLEAN CLONEPREP FOLDERS (cp-template / cp-parent / cp-replica / resync)
 [P] CLEAN BY POOL (select pools, auto-clean stale records)   [I] Clean INSTANT CLONE pools only
 [F] CLEAN GHOST RDS FARMS (farm IDs Horizon no longer knows + their hosts / references)
 [1] List all objects           [6] Select by index (1,4,7-10)
 [2] List orphans               [7] Select in Out-GridView $(if (-not $hasGrid) { '(unavailable)' })
 [3] View object details        [8] Show selection
 [4] Select orphans by category [9] Clear selection
 [5] Select ALL orphans         [D] Delete selection   [W] Delete selection as WhatIf
 [L] List pools                 [E] Export reports     [R] Re-scan   [Q] Quit
"@
        $choice = Read-Choice 'Choice'
        Write-Log "Menu choice: $choice" VERBOSE
        try {
            switch ($choice.ToUpperInvariant()) {
                'C' {
                    if ($SkipVCenter) { Write-Log 'ClonePrep cleanup needs vCenter.' WARN }
                    else { Invoke-ClonePrepCleanup }
                }
                'P' { Invoke-PoolCleanup }
                'F' { Invoke-FarmCleanup }
                'I' {
                    $saved = $InstantCloneOnly; $InstantCloneOnly = [switch]$true
                    try { Invoke-PoolCleanup } finally { $InstantCloneOnly = $saved }
                }
                'L' { $script:Pools = @(Get-PoolRecords -Inventory $script:Inventory); Show-Pools $script:Pools }
                '1' { Show-Records ($script:Records | Where-Object Status -ne 'Deleted') }
                '2' { Show-Records ($script:Records | Where-Object Status -eq 'Orphan') }
                '3' {
                    $i = ConvertTo-IndexList (Read-Choice 'Index') $script:Records.Count | Select-Object -First 1
                    if ($i) { $script:Records[$i - 1] | Format-List * | Out-String -Width 250 | Write-Host }
                }
                '4' {
                    $cat = Read-Choice 'Category (VM, Template, Replica, Parent, Other)'
                    $hit = @($script:Records | Where-Object { $_.Category -eq $cat -and $_.Status -eq 'Orphan' })
                    $hit | ForEach-Object { [void]$script:Selection.Add($_.Index) }
                    Write-Log "Selected $($hit.Count) orphan(s) in category '$cat'."
                }
                '5' {
                    $hit = @($script:Records | Where-Object { $_.Status -eq 'Orphan' -and $Category -contains $_.Category })
                    $hit | ForEach-Object { [void]$script:Selection.Add($_.Index) }
                    Write-Log "Selected $($hit.Count) orphan(s) in categories: $($Category -join ',')."
                }
                '6' {
                    foreach ($i in (ConvertTo-IndexList (Read-Choice 'Indexes') $script:Records.Count)) {
                        $r = $script:Records[$i - 1]
                        if ($r.Status -eq 'Deleted') { continue }
                        if ($r.Status -ne 'Orphan') { Write-Log "[$i] $($r.Name) is $($r.Status) - you will be asked again at delete time." WARN }
                        [void]$script:Selection.Add($i)
                    }
                    Write-Log "Selection now $($script:Selection.Count) object(s)."
                }
                '7' {
                    if (-not $hasGrid) { Write-Log 'Out-GridView not available on this host.' WARN }
                    else {
                        $picked = $script:Records | Where-Object Status -ne 'Deleted' |
                            Select-Object Index, Category, Status, Pool, Name, DnsName, MOID, InHorizon, InVCenter, Children, Reason, DN |
                            Out-GridView -Title 'Select ADAM objects to delete (Ctrl/Shift-click, then OK)' -PassThru
                        $picked | ForEach-Object { [void]$script:Selection.Add($_.Index) }
                        Write-Log "Selected $(@($picked).Count) object(s) from grid."
                    }
                }
                '8' { Show-Records ($script:Records | Where-Object { $script:Selection.Contains($_.Index) }) }
                '9' { $script:Selection.Clear(); Write-Log 'Selection cleared.' }
                'D' { Remove-AdamRecords -Targets @($script:Records | Where-Object { $script:Selection.Contains($_.Index) }) }
                'W' {
                    $WhatIfPreference = $true
                    Remove-AdamRecords -Targets @($script:Records | Where-Object { $script:Selection.Contains($_.Index) })
                    Remove-Variable WhatIfPreference -Scope Local -ErrorAction SilentlyContinue
                }
                'E' { Export-Reports }
                'R' { Invoke-Rescan }
                'Q' { return }
                default { Write-Host 'Invalid choice.' -ForegroundColor Yellow }
            }
        }
        catch { Add-ErrorRecord 'Menu' $choice $_ }
    }
}
#endregion

#region ------------------------------------------------------------------ reports
function Export-Reports {
    $base = Join-Path $LogDirectory $script:RunId
    try {
        $script:Records | Select-Object Index, Category, Status, Result, Pool, Name, DnsName, MOID, VmPath, ObjectClass, IsPaeVM, Children, InHorizon, InVCenter, Reason, WhenCreated, WhenChanged, DN |
            Export-Csv "$base.inventory.csv" -NoTypeInformation -Encoding UTF8 -WhatIf:$false
        if ($script:Pools)            { $script:Pools | Select-Object Index, PoolId, DisplayName, Source, InstantClone, InHorizon, Members, Live, Stale, Dangling, Pseudo, DN | Export-Csv "$base.pools.csv" -NoTypeInformation -Encoding UTF8 -WhatIf:$false }
        if ($script:Farms)            { $script:Farms | Select-Object Index, Status, Result, Kind, FarmId, DisplayName, Members, StaleHosts, LiveHosts, Children, Refs, Reason, @{ n = 'RefDNs'; e = { ($_.GhostRefs | ForEach-Object DN) -join ' | ' } }, DN | Export-Csv "$base.farms.csv" -NoTypeInformation -Encoding UTF8 -WhatIf:$false }
        if ($script:ClonePrep)        { $script:ClonePrep | Select-Object Index, VCenter, Folder, Category, Status, VMName, MOID, PowerState, Dependents, AdamRecords, VmResult, AdamResult, Reason, @{ n = 'AdamDNs'; e = { ($_.AdamRecs | ForEach-Object DN) -join ' | ' } } | Export-Csv "$base.cloneprep.csv" -NoTypeInformation -Encoding UTF8 -WhatIf:$false }
        if ($script:Validation.Count) { $script:Validation | Export-Csv "$base.validation.csv" -NoTypeInformation -Encoding UTF8 -WhatIf:$false }
        if ($script:Deletions.Count)  { $script:Deletions  | Export-Csv "$base.deletions.csv"  -NoTypeInformation -Encoding UTF8 -WhatIf:$false }
        if ($script:ErrorList.Count)  { $script:ErrorList  | Export-Csv "$base.errors.csv"     -NoTypeInformation -Encoding UTF8 -WhatIf:$false }
        Write-Log "Reports written to $LogDirectory" OK
    }
    catch { Write-Host "Failed to write reports: $($_.Exception.Message)" -ForegroundColor Red }
}
#endregion

#region ------------------------------------------------------------------ main
$exitCode = 0
try {
    Initialize-Logging
    Invoke-Preflight

    $script:Inventory = Get-SourceInventory
    $script:Records   = Get-AdamObjects -Inventory $script:Inventory
    $script:Farms     = @(Get-FarmRecords -Inventory $script:Inventory)   # before pools: farm DNs are excluded from pool cleanup
    $script:Pools     = @(Get-PoolRecords -Inventory $script:Inventory)
    Show-Summary

    switch ($Mode) {
        'Report' {
            Show-Records $script:Records
            Show-Pools $(if ($InstantCloneOnly) { @($script:Pools | Where-Object InstantClone) } else { $script:Pools })
            Show-Farms $script:Farms
            if (-not $SkipVCenter) { $script:ClonePrep = @(Get-ClonePrepInventory); Show-ClonePrep $script:ClonePrep }
            Write-Log 'Report mode - no changes made.'
        }
        'Auto' {
            $targets = @($script:Records | Where-Object { $_.Status -eq 'Orphan' -and $_.IsPaeVM -and $Category -contains $_.Category })
            Write-Log "Auto mode: $($targets.Count) orphan pae-VM object(s) in categories $($Category -join ',')."
            if ($targets) {
                if (-not $Force -and -not $WhatIfPreference) {
                    Show-Records $targets
                    if ((Read-Choice "Type DELETE to remove $($targets.Count) object(s)") -cne 'DELETE') { Write-Log 'Auto delete cancelled.' WARN; $targets = @() }
                }
                if ($targets) { Remove-AdamRecords -Targets $targets -SkipConfirm }
            }
        }
        'Pool' {
            if ($PoolName) { Invoke-PoolCleanup -Unattended } else { Invoke-PoolCleanup }
        }
        'ClonePrep' {
            if ($Force) { Invoke-ClonePrepCleanup -Unattended } else { Invoke-ClonePrepCleanup }
        }
        'Farm' {
            if ($FarmId) { Invoke-FarmCleanup -Unattended } else { Invoke-FarmCleanup }
        }
        'Interactive' { Start-InteractiveMenu }
    }
}
catch {
    Add-ErrorRecord 'Fatal' 'Script' $_
    $exitCode = 2
}
finally {
    if ($script:HvSession) {
        try { Invoke-HvRest -Method Post -Path 'logout' -Body @{ refresh_token = $script:HvSession.refresh_token } | Out-Null; Write-Log 'Horizon REST logout' VERBOSE } catch {}
    }
    foreach ($s in $script:ViSessions) { try { Disconnect-VIServer -Server $s -Confirm:$false; Write-Log "Disconnected $($s.Name)" VERBOSE } catch {} }

    if ($script:LogFile) {
        Export-Reports
        $del  = @($script:Deletions | Where-Object { $_.Result -in 'Deleted', 'RefsRemoved' }).Count
        $fail = @($script:Deletions | Where-Object Result -eq 'Failed').Count
        if ($exitCode -eq 0 -and ($fail -or $script:ErrorList.Count)) { $exitCode = 1 }
        Write-Log ('==== Finished: changes={0} failed={1} errors={2} exit={3} ====' -f $del, $fail, $script:ErrorList.Count, $exitCode) $(if ($exitCode) { 'WARN' } else { 'OK' })
        if ($script:ErrorList.Count) { $script:ErrorList | Format-Table Time, Stage, Target, Message -AutoSize -Wrap | Out-String -Width 250 | Write-Host }
        Write-Host "Log: $($script:LogFile)" -ForegroundColor Cyan
    }
    try { Stop-Transcript | Out-Null } catch {}
}
exit $exitCode
#endregion
