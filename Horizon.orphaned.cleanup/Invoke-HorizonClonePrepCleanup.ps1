#Requires -Version 7.0
<#
.SYNOPSIS
    Reports and cleans up stale instant-clone objects for one Omnissa Horizon 2603 pod.

.DESCRIPTION
    Two kinds of stale object are handled, each only through a mechanism that Omnissa ships
    or that the HorizonMaintenance project already tests:

      A. Internal instant-clone VMs in the vCenter folders
             ClonePrepInternalTemplateFolder   ClonePrepParentVmFolder
             ClonePrepReplicaVmFolder          ClonePrepResyncVmFolder
         vCenter protects these VMs. This script inventories them read-only with PowerCLI,
         including the cloneprep.client.uuid, cloneprep.replica.uuid and
         cloneprep.internal.template.uuid extraConfig keys. They are removed only by
         Omnissa's iccleanup utility, which is started console-attached with -clientId set to
         this pod. iccleanup itself decides which groups are unused ("list -D") and asks for
         its own case-sensitive confirmation before it deletes anything.

      B. Stale pae-VM records under OU=Servers in the Horizon ADAM database, for the pools
         you pick from a menu. A record is stale only when all of these are true:
           - it has a display name
           - it is missing from Horizon (REST machines and RDS servers)
           - it is missing from every vCenter you connect
           - it is older than the grace period
         Stale records are deleted one leaf at a time over LDAP, after a vdmexport backup.

    Report mode (the default) changes nothing. It writes the CSV reports and logs what
    Cleanup mode would do. Cleanup mode needs a typed phrase before each destructive stage
    and refuses to run without an interactive console.

    Each run gets a time-stamped folder under -LogRoot holding a session log, a PowerShell
    transcript, the CSV reports and, when something fails, an errors CSV.

.PARAMETER Mode
    Report (default) or Cleanup.

.PARAMETER Target
    All (default), ClonePrepFolders (A only) or AdamRecords (B only).

.PARAMETER LogRoot
    Parent folder for the run folder. Default: ClonePrepCleanupLogs next to this script.

.PARAMETER ToolsPath
    Horizon tools\bin folder. Default: the Omnissa path, then the legacy VMware path.

.PARAMETER LdapServer
    ADAM instance to read, as host:port. Default localhost:389 (run it on a Connection Server).

.PARAMETER GraceDays
    pae-VM records created within this many days are never treated as stale. Default 2.

.PARAMETER MaxReportAgeMinutes
    Cleanup refuses to delete pae-VM records from a scan older than this. Default 60.

.EXAMPLE
    .\Invoke-HorizonClonePrepCleanup.ps1
    Report only, both targets.

.EXAMPLE
    .\Invoke-HorizonClonePrepCleanup.ps1 -Mode Cleanup -Target ClonePrepFolders

.NOTES
    Exit codes: 0 = finished with no errors, 1 = pre-flight failed, 2 = finished with
    errors (see the errors CSV), 3 = stopped by the operator.
    Needs PowerShell 7, an elevated session on a Connection Server, and VMware/VCF PowerCLI
    already installed. The script installs nothing.
    Passwords are only ever read at interactive prompts. They never appear on a command
    line or in any log.
#>
# These parameters are read through script scope inside the functions, which the analyzer cannot see.
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'ToolsPath', Justification = 'Read in Invoke-CpPreflight through script scope.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'LdapServer', Justification = 'Read in the ADAM functions through script scope.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'GraceDays', Justification = 'Read in Invoke-CpPaeVmScan through script scope.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'MaxReportAgeMinutes', Justification = 'Read in Invoke-CpPaeVmRemoval through script scope.')]
[CmdletBinding()]
param(
    [ValidateSet('Report', 'Cleanup')]
    [string]$Mode = 'Report',

    [ValidateSet('All', 'ClonePrepFolders', 'AdamRecords')]
    [string]$Target = 'All',

    [string]$LogRoot,

    [string]$ToolsPath,

    [ValidatePattern('^[A-Za-z0-9\.\-_]+(:\d{1,5})?$')]
    [string]$LdapServer = 'localhost:389',

    [ValidateRange(1, 365)]
    [int]$GraceDays = 2,

    [ValidateRange(5, 240)]
    [int]$MaxReportAgeMinutes = 60
)

$ErrorActionPreference = 'Stop'

#region Constants (evidence: Omnissa cloneprep-support jar, Horizon 2603 build)

# Folder names exactly as the IcCleanup class declares them (NGVC_FOLDER_NAMES).
$script:ClonePrepFolderNames = @(
    'ClonePrepInternalTemplateFolder'
    'ClonePrepParentVmFolder'
    'ClonePrepReplicaVmFolder'
    'ClonePrepResyncVmFolder'
)

# extraConfig keys the IcCleanup class reads from internal VMs.
$script:ClonePrepKeys = [ordered]@{
    ClientUuid           = 'cloneprep.client.uuid'
    ReplicaUuid          = 'cloneprep.replica.uuid'
    InternalTemplateUuid = 'cloneprep.internal.template.uuid'
}

$script:ToolFolderCandidates = @(
    'C:\Program Files\Omnissa\Horizon\Server\tools\bin'
    'C:\Program Files\VMware\VMware View\Server\tools\bin'
)

$script:PowerCliModuleNames = @('VCF.PowerCLI.VimAutomation.Core', 'VMware.VimAutomation.Core')

#endregion

#region Run state, logging, error collection

$script:Run = [ordered]@{
    Started       = Get-Date
    Stamp         = Get-Date -Format 'yyyyMMdd-HHmmss'
    Mode          = $Mode
    Target        = $Target
    Interactive   = ([Environment]::UserInteractive -and -not [Console]::IsInputRedirected)
    LogDir        = $null
    LogFile       = $null
    ErrorCsv      = $null
    Transcript    = $null
    TranscriptOn  = $false
    Errors        = [System.Collections.Generic.List[object]]::new()
    WarningCount  = 0
    Aborted       = $false
    Outputs       = [System.Collections.Generic.List[string]]::new()
    Gaps          = [System.Collections.Generic.List[string]]::new()
    Summary       = [System.Collections.Generic.List[string]]::new()
}

function Write-CpLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateSet('INFO', 'STEP', 'OK', 'WARN', 'ERROR', 'DETAIL', 'PROMPT', 'EVIDENCE')]
        [string]$Level,

        [Parameter(Mandatory, Position = 1)]
        [AllowEmptyString()]
        [string]$Message
    )
    $line = '{0} [{1,-8}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $Message
    if ($Level -eq 'WARN') { $script:Run.WarningCount++ }
    if ($script:Run.LogFile) {
        try {
            [System.IO.File]::AppendAllText($script:Run.LogFile, $line + [Environment]::NewLine)
        }
        catch {
            Write-Warning "Could not write to the session log: $($_.Exception.Message)"
        }
    }
    $color = switch ($Level) {
        'STEP' { 'Cyan' }
        'OK' { 'Green' }
        'WARN' { 'Yellow' }
        'ERROR' { 'Red' }
        'DETAIL' { 'DarkGray' }
        'PROMPT' { 'Magenta' }
        'EVIDENCE' { 'DarkCyan' }
        default { 'Gray' }
    }
    Write-Host $line -ForegroundColor $color
}

function Write-CpSection {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Title)
    $bar = '=' * 78
    Write-CpLog STEP $bar
    Write-CpLog STEP $Title
    Write-CpLog STEP $bar
}

function Add-CpError {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Stage,
        [Parameter(Mandatory)][string]$Action,
        [System.Management.Automation.ErrorRecord]$ErrorRecord,
        [string]$Message,
        [string]$Target = '',
        [string]$Correction = ''
    )
    $text = if ($ErrorRecord) { $ErrorRecord.Exception.Message } else { $Message }
    $where = if ($ErrorRecord -and $ErrorRecord.InvocationInfo) { $ErrorRecord.InvocationInfo.ScriptLineNumber } else { '' }
    $row = [pscustomobject]@{
        Time       = (Get-Date).ToString('o')
        Stage      = $Stage
        Action     = $Action
        Target     = $Target
        Message    = $text
        Exception  = if ($ErrorRecord) { $ErrorRecord.Exception.GetType().FullName } else { '' }
        ScriptLine = $where
        Correction = $Correction
    }
    $script:Run.Errors.Add($row)
    Write-CpLog ERROR "[$Stage] $Action failed$(if ($Target) { " ($Target)" }): $text"
    if ($where) { Write-CpLog DETAIL "  script line $where" }
    if ($Correction) { Write-CpLog WARN "  What to do: $Correction" }
    if ($script:Run.ErrorCsv) {
        try {
            $row | Export-Csv -LiteralPath $script:Run.ErrorCsv -Append -NoTypeInformation -Encoding utf8
        }
        catch {
            Write-Warning "Could not write to the errors CSV: $($_.Exception.Message)"
        }
    }
}

function Initialize-CpRun {
    [CmdletBinding()]
    param([string]$Root)

    $roots = [System.Collections.Generic.List[string]]::new()
    if ($Root) { $roots.Add($Root) }
    elseif ($PSScriptRoot) { $roots.Add((Join-Path $PSScriptRoot 'ClonePrepCleanupLogs')) }
    $roots.Add((Join-Path $env:ProgramData 'ClonePrepCleanupLogs'))

    foreach ($candidate in $roots) {
        $dir = Join-Path $candidate "run-$($script:Run.Stamp)"
        try {
            $null = New-Item -ItemType Directory -Path $dir -Force -ErrorAction Stop
            $probe = Join-Path $dir 'write.probe'
            [System.IO.File]::WriteAllText($probe, 'ok')
            Remove-Item -LiteralPath $probe -Force -ErrorAction Stop
            $script:Run.LogDir = $dir
            break
        }
        catch {
            Write-Warning "Log folder '$dir' is not writable: $($_.Exception.Message)"
        }
    }
    if (-not $script:Run.LogDir) { throw 'No writable log folder. Pass -LogRoot with a folder you can write to.' }

    $script:Run.LogFile = Join-Path $script:Run.LogDir 'session.log'
    $script:Run.ErrorCsv = Join-Path $script:Run.LogDir 'errors.csv'
    $script:Run.Transcript = Join-Path $script:Run.LogDir 'transcript.txt'
    try {
        $null = Start-Transcript -LiteralPath $script:Run.Transcript -Force -ErrorAction Stop
        $script:Run.TranscriptOn = $true
    }
    catch {
        Write-Warning "Transcript not started: $($_.Exception.Message)"
    }

    Write-CpSection 'Horizon ClonePrep cleanup - run start'
    Write-CpLog INFO "Mode            : $($script:Run.Mode)$(if ($script:Run.Mode -eq 'Report') { ' (nothing will be changed)' })"
    Write-CpLog INFO "Target          : $($script:Run.Target)"
    Write-CpLog INFO "Log folder      : $($script:Run.LogDir)"
    Write-CpLog INFO "Session log     : $($script:Run.LogFile)"
    Write-CpLog INFO "Transcript      : $(if ($script:Run.TranscriptOn) { $script:Run.Transcript } else { 'not running' })"
    Write-CpLog INFO "Computer / user : $env:COMPUTERNAME / $([Security.Principal.WindowsIdentity]::GetCurrent().Name)"
    Write-CpLog INFO "PowerShell      : $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition))"
    Write-CpLog INFO "Interactive     : $($script:Run.Interactive)"
    Write-CpLog INFO "LDAP server     : $LdapServer"
    Write-CpLog INFO "Grace period    : $GraceDays day(s); scan age limit $MaxReportAgeMinutes minute(s)"
}

function Save-CpCsv {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Rows,
        [Parameter(Mandatory)][string]$Name
    )
    $path = Join-Path $script:Run.LogDir $Name
    try {
        if ($Rows.Count -gt 0) {
            $Rows | Export-Csv -LiteralPath $path -NoTypeInformation -Encoding utf8 -ErrorAction Stop
        }
        else {
            [System.IO.File]::WriteAllText($path, "no rows`r`n")
        }
        $script:Run.Outputs.Add($path)
        Write-CpLog OK "Wrote $($Rows.Count) row(s) to $path"
        return $path
    }
    catch {
        Add-CpError -Stage 'Output' -Action "Write $Name" -ErrorRecord $_ -Correction 'Check free space and permissions on the log folder.'
        return $null
    }
}

#endregion

#region Prompts

function Read-CpYesNo {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Question,
        [bool]$Default = $false
    )
    if (-not $script:Run.Interactive) {
        Write-CpLog DETAIL "No console - '$Question' answered with the default ($Default)."
        return $Default
    }
    $suffix = if ($Default) { '[Y/n]' } else { '[y/N]' }
    for ($try = 1; $try -le 5; $try++) {
        $answer = ([string](Read-Host "$Question $suffix")).Trim()
        Write-CpLog PROMPT "$Question -> '$answer'"
        if ($answer -eq '') { return $Default }
        if ($answer -match '^(?i)(y|yes)$') { return $true }
        if ($answer -match '^(?i)(n|no)$') { return $false }
        Write-CpLog WARN 'Please answer y or n.'
    }
    Write-CpLog WARN "No valid answer after 5 tries - using the default ($Default)."
    return $Default
}

function Read-CpText {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$Question,
        [string]$Default = '',
        [string]$Pattern = '.+',
        [string]$Hint = ''
    )
    if (-not $script:Run.Interactive) {
        if ($Default -ne '' -and $Default -match $Pattern) {
            Write-CpLog DETAIL "No console - '$Question' answered with the default '$Default'."
            return $Default
        }
        throw "No console to answer '$Question' and there is no valid default."
    }
    $shown = if ($Default -ne '') { "$Question [$Default]" } else { $Question }
    for ($try = 1; $try -le 5; $try++) {
        $answer = ([string](Read-Host $shown)).Trim()
        if ($answer -eq '' -and $Default -ne '') { $answer = $Default }
        Write-CpLog PROMPT "$Question -> '$answer'"
        if ($answer -match $Pattern) { return $answer }
        Write-CpLog WARN "'$answer' is not valid.$(if ($Hint) { " $Hint" })"
    }
    throw "No valid answer to '$Question' after 5 tries."
}

function Confirm-CpPhrase {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)][string]$Phrase,
        [Parameter(Mandatory)][string]$What
    )
    if (-not $script:Run.Interactive) {
        Write-CpLog WARN "Refused: '$What' needs an interactive console for the typed confirmation."
        return $false
    }
    Write-CpLog PROMPT "About to: $What"
    $typed = [string](Read-Host "Type $Phrase (case-sensitive) to continue, anything else cancels")
    $ok = $typed -ceq $Phrase
    Write-CpLog PROMPT "Typed confirmation for '$What': $(if ($ok) { 'accepted' } else { 'not given - cancelled' })"
    return $ok
}

#endregion

#region Stage 0 - pre-flight

function Test-CpElevated {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    return ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Resolve-CpToolsPath {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Preferred)
    $candidates = @()
    if ($Preferred) { $candidates += $Preferred }
    $candidates += $script:ToolFolderCandidates
    foreach ($folder in $candidates) {
        $ic = Join-Path $folder 'iccleanup.cmd'
        Write-CpLog DETAIL "Looking for $ic"
        if (Test-Path -LiteralPath $ic -PathType Leaf) {
            Write-CpLog OK "Horizon tools folder: $folder"
            return $folder
        }
    }
    return $null
}

function Get-CpLdapFirst {
    [CmdletBinding()]
    param($Properties, [Parameter(Mandatory)][string]$Name)
    if ($null -eq $Properties) { return $null }
    if ($Properties.Contains($Name) -and $Properties[$Name].Count -gt 0) { return $Properties[$Name][0] }
    return $null
}

function Get-CpRootDse {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Server)
    $entry = [System.DirectoryServices.DirectoryEntry]::new("LDAP://$Server/RootDSE")
    try {
        return [pscustomobject]@{
            NamingContexts = @($entry.Properties['namingContexts'] | ForEach-Object { [string]$_ })
            Schema         = [string]$entry.Properties['schemaNamingContext'].Value
            Configuration  = [string]$entry.Properties['configurationNamingContext'].Value
        }
    }
    finally {
        $entry.Dispose()
    }
}

function Test-CpLdapObject {
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Server, [Parameter(Mandatory)][string]$DistinguishedName)
    # Exists returns $false only for "no such object"; bind or permission failures throw.
    return [System.DirectoryServices.DirectoryEntry]::Exists("LDAP://$Server/$DistinguishedName")
}

function Resolve-CpNamingContext {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Server, [Parameter(Mandatory)]$RootDse)
    $candidates = [System.Collections.Generic.List[string]]::new()
    foreach ($nc in $RootDse.NamingContexts) {
        if ($nc -ieq $RootDse.Schema -or $nc -ieq $RootDse.Configuration) {
            Write-CpLog DETAIL "Naming context $nc skipped (schema/configuration)"
            continue
        }
        $hasServers = Test-CpLdapObject -Server $Server -DistinguishedName "OU=Servers,$nc"
        $hasGroups = Test-CpLdapObject -Server $Server -DistinguishedName "OU=Server Groups,$nc"
        Write-CpLog DETAIL "Naming context $nc : OU=Servers=$hasServers, OU=Server Groups=$hasGroups"
        if ($hasServers -and $hasGroups) { $candidates.Add($nc) }
    }
    if ($candidates.Count -eq 1) { return $candidates[0] }
    if ($candidates.Count -gt 1) {
        $vdi = @($candidates | Where-Object { $_ -match '(?i)^DC=vdi,' })
        if ($vdi.Count -eq 1) {
            Write-CpLog DETAIL "Several naming contexts qualify; using the DC=vdi one: $($vdi[0])"
            return $vdi[0]
        }
        throw "More than one naming context holds OU=Servers and OU=Server Groups: $($candidates -join '; ')"
    }
    throw "No naming context on $Server holds both OU=Servers and OU=Server Groups. Is this a Connection Server?"
}

function Test-CpAdamSchema {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Server, [Parameter(Mandatory)][string]$SchemaNc)

    $required = @{
        'pae-VM'          = 'classSchema'
        'pae-ServerPool'  = 'classSchema'
        'cn'              = 'attributeSchema'
        'whenCreated'     = 'attributeSchema'
        'pae-DisplayName' = 'attributeSchema'
        'ipHostNumber'    = 'attributeSchema'
        'pae-MOID'        = 'attributeSchema'
        'pae-VmPath'      = 'attributeSchema'
        'pae-MemberDN'    = 'attributeSchema'
        'pae-GUID'        = 'attributeSchema'
    }
    $filter = '(|' + (($required.Keys | ForEach-Object { "(lDAPDisplayName=$_)" }) -join '') + ')'
    $found = @{}
    $root = [System.DirectoryServices.DirectoryEntry]::new("LDAP://$Server/$SchemaNc")
    $searcher = [System.DirectoryServices.DirectorySearcher]::new($root, $filter, [string[]]@('lDAPDisplayName', 'objectClass'), [System.DirectoryServices.SearchScope]::OneLevel)
    $searcher.PageSize = 1000
    $results = $null
    try {
        $results = $searcher.FindAll()
        foreach ($r in $results) {
            $name = [string](Get-CpLdapFirst $r.Properties 'ldapdisplayname')
            $classes = @($r.Properties['objectclass'] | ForEach-Object { [string]$_ })
            $kind = if ($classes -contains 'classSchema') { 'classSchema' } elseif ($classes -contains 'attributeSchema') { 'attributeSchema' } else { 'other' }
            if ($name) { $found[$name.ToLowerInvariant()] = $kind }
        }
    }
    finally {
        if ($null -ne $results) { $results.Dispose() }
        $searcher.Dispose()
        $root.Dispose()
    }

    $missing = [System.Collections.Generic.List[string]]::new()
    foreach ($name in ($required.Keys | Sort-Object)) {
        $kind = $found[$name.ToLowerInvariant()]
        if ($kind -eq $required[$name]) {
            Write-CpLog EVIDENCE "Schema: $name is present as $kind"
        }
        else {
            Write-CpLog WARN "Schema: $name expected as $($required[$name]), found '$(if ($kind) { $kind } else { 'nothing' })'"
            $missing.Add($name)
        }
    }
    return [pscustomobject]@{
        CanScan = ($found['pae-vm'] -eq 'classSchema')
        Missing = $missing.ToArray()
    }
}

function Get-CpPodClientId {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Server, [Parameter(Mandatory)][string]$NamingContext)
    $dn = "CN=Common,OU=Global,OU=Properties,$NamingContext"
    $entry = [System.DirectoryServices.DirectoryEntry]::new("LDAP://$Server/$dn")
    try {
        if ($entry.Properties.Contains('pae-GUID') -and $entry.Properties['pae-GUID'].Count -gt 0) {
            $raw = $entry.Properties['pae-GUID'][0]
            if ($raw -is [byte[]]) { $id = ([guid]::new($raw)).ToString() }
            else { $id = ([string]$raw).Trim().Trim('{', '}') }
            Write-CpLog EVIDENCE "Pod client id (pae-GUID on $dn): $id"
            return $id.ToLowerInvariant()
        }
        Write-CpLog WARN "pae-GUID is not set on $dn"
        return $null
    }
    finally {
        $entry.Dispose()
    }
}

function Import-CpPowerCli {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    foreach ($name in $script:PowerCliModuleNames) {
        $module = Get-Module -ListAvailable -Name $name | Sort-Object Version -Descending | Select-Object -First 1
        if ($module) {
            Write-CpLog DETAIL "Importing $name $($module.Version) from $($module.ModuleBase)"
            Import-Module $module -ErrorAction Stop -WarningAction SilentlyContinue
            Write-CpLog OK "PowerCLI loaded: $name $($module.Version)"
            return $true
        }
        Write-CpLog DETAIL "Module $name is not installed"
    }
    return $false
}

function Invoke-CpPreflight {
    [CmdletBinding()]
    param()
    Write-CpSection 'Stage 0 - pre-flight checks'
    $ctx = [ordered]@{
        ToolsPath     = $null
        IcCleanup     = $null
        VdmExport     = $null
        NamingContext = $null
        SchemaNc      = $null
        SchemaOk      = $false
        SchemaMissing = @()
        PodClientId   = $null
        PowerCli      = $false
    }
    $fatal = [System.Collections.Generic.List[string]]::new()

    if ($PSVersionTable.PSVersion.Major -lt 7) { $fatal.Add("PowerShell 7 or later is required (found $($PSVersionTable.PSVersion)).") }
    else { Write-CpLog OK "PowerShell $($PSVersionTable.PSVersion)" }

    if (-not $IsWindows) { $fatal.Add('This script runs only on Windows (a Horizon Connection Server).') }

    if (Test-CpElevated) { Write-CpLog OK 'Session is elevated (Administrator).' }
    else { $fatal.Add('Run PowerShell 7 as Administrator (vdmexport and iccleanup need it).') }

    if ($script:Run.Mode -eq 'Cleanup' -and -not $script:Run.Interactive) {
        $fatal.Add('Cleanup mode needs an interactive console (typed confirmations, iccleanup password prompt).')
    }

    $ctx.ToolsPath = Resolve-CpToolsPath -Preferred $ToolsPath
    if (-not $ctx.ToolsPath) {
        $fatal.Add("iccleanup.cmd not found in: $((@($ToolsPath) + $script:ToolFolderCandidates | Where-Object { $_ }) -join '; '). Pass -ToolsPath.")
    }
    else {
        $ctx.IcCleanup = Join-Path $ctx.ToolsPath 'iccleanup.cmd'
        $vdm = Join-Path $ctx.ToolsPath 'vdmexport.exe'
        if (Test-Path -LiteralPath $vdm -PathType Leaf) {
            $ctx.VdmExport = $vdm
            Write-CpLog OK "vdmexport.exe found: $vdm"
        }
        elseif ($script:Run.Target -ne 'ClonePrepFolders') {
            $fatal.Add("vdmexport.exe not found in $($ctx.ToolsPath); an ADAM backup is required before any pae-VM change.")
        }
    }

    try {
        $dse = Get-CpRootDse -Server $LdapServer
        Write-CpLog OK "LDAP RootDSE read from $LdapServer ($($dse.NamingContexts.Count) naming context(s))"
        $ctx.SchemaNc = $dse.Schema
        $ctx.NamingContext = Resolve-CpNamingContext -Server $LdapServer -RootDse $dse
        Write-CpLog OK "Horizon naming context: $($ctx.NamingContext)"
        $schema = Test-CpAdamSchema -Server $LdapServer -SchemaNc $dse.Schema
        $ctx.SchemaOk = $schema.CanScan
        $ctx.SchemaMissing = $schema.Missing
        if (-not $schema.CanScan -and $script:Run.Target -ne 'ClonePrepFolders') {
            $fatal.Add('The ADAM schema has no pae-VM class, so pae-VM records cannot be scanned.')
        }
        $ctx.PodClientId = Get-CpPodClientId -Server $LdapServer -NamingContext $ctx.NamingContext
        if (-not $ctx.PodClientId -and $script:Run.Target -ne 'AdamRecords') {
            $fatal.Add('The pod client id (pae-GUID) could not be read, so iccleanup could not be limited to this pod with -clientId.')
        }
    }
    catch {
        Add-CpError -Stage 'Pre-flight' -Action 'Read Horizon ADAM' -ErrorRecord $_ -Target $LdapServer -Correction 'Run this on a Connection Server with the ADAM_VMwareVDMDS instance running, as a Horizon administrator.'
        $fatal.Add('The Horizon ADAM database could not be read.')
    }

    try {
        $ctx.PowerCli = Import-CpPowerCli
        if (-not $ctx.PowerCli) {
            $fatal.Add("PowerCLI is not installed ($($script:PowerCliModuleNames -join ' or ')). This script does not install it.")
        }
    }
    catch {
        Add-CpError -Stage 'Pre-flight' -Action 'Import PowerCLI' -ErrorRecord $_ -Correction 'Repair the PowerCLI installation, then run again.'
        $fatal.Add('PowerCLI could not be loaded.')
    }

    foreach ($reason in $fatal) { Write-CpLog ERROR "Pre-flight: $reason" }
    if ($fatal.Count -gt 0) { return $null }
    Write-CpLog OK 'Pre-flight passed.'
    return [pscustomobject]$ctx
}

#endregion

#region Stage 1 - Horizon REST inventory

$script:Api = $null

function Get-CpProp {
    [CmdletBinding()]
    param($Object, [Parameter(Mandatory)][string[]]$Name, $Default = '')
    if ($null -eq $Object) { return $Default }
    foreach ($n in $Name) {
        $p = $Object.PSObject.Properties[$n]
        if ($p -and $null -ne $p.Value -and "$($p.Value)" -ne '') { return $p.Value }
    }
    return $Default
}

function Connect-CpHorizonApi {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    $defaultServer = ''
    try { $defaultServer = [System.Net.Dns]::GetHostEntry([string]::Empty).HostName } catch { $defaultServer = $env:COMPUTERNAME }
    $server = Read-CpText -Question 'Connection Server FQDN for the Horizon REST API' -Default $defaultServer -Pattern '^[A-Za-z0-9\.\-_]+$' -Hint 'Host name only, no https:// and no path.'
    $domain = Read-CpText -Question 'Active Directory domain of the Horizon administrator account' -Pattern '^[A-Za-z0-9\.\-_]+$'
    $cred = Microsoft.PowerShell.Security\Get-Credential -Message "Horizon administrator for $server (user name only - no DOMAIN\ and no @domain)"
    if ($null -eq $cred) { throw 'No Horizon credential was entered.' }
    if ($cred.UserName -match '[\\@]') { throw "The user name '$($cred.UserName)' contains \ or @. Enter the user name only; the domain is asked separately." }
    $skipCert = Read-CpYesNo -Question "Skip TLS certificate validation for https://$server (answer yes only for an untrusted/self-signed certificate)?" -Default $false

    $body = $null
    $request = $null
    try {
        $body = @{ domain = $domain; username = $cred.UserName; password = $cred.GetNetworkCredential().Password } | ConvertTo-Json -Compress
        $request = @{ Uri = "https://$server/rest/login"; Method = 'Post'; Body = $body; ContentType = 'application/json'; ErrorAction = 'Stop' }
        if ($skipCert) { $request.SkipCertificateCheck = $true }
        Write-CpLog DETAIL "POST https://$server/rest/login as $domain\$($cred.UserName) (password not logged)"
        $response = Invoke-RestMethod @request
    }
    finally {
        $body = $null
        $request = $null
        $cred = $null
    }
    $token = Get-CpProp $response 'access_token' $null
    if (-not $token) { throw 'The login response had no access_token.' }
    $script:Api = @{
        Server   = $server
        SkipCert = $skipCert
        Headers  = @{ Authorization = "Bearer $token"; Accept = 'application/json' }
        Refresh  = Get-CpProp $response 'refresh_token' $null
    }
    $token = $null
    $response = $null
    Write-CpLog OK "Logged in to the Horizon REST API on $server"
    return $true
}

function Disconnect-CpHorizonApi {
    [CmdletBinding()]
    param()
    if ($null -eq $script:Api) { return }
    try {
        if ($script:Api.Refresh) {
            $request = @{
                Uri         = "https://$($script:Api.Server)/rest/logout"
                Method      = 'Post'
                Body        = (@{ refresh_token = $script:Api.Refresh } | ConvertTo-Json -Compress)
                ContentType = 'application/json'
                Headers     = $script:Api.Headers
                ErrorAction = 'Stop'
            }
            if ($script:Api.SkipCert) { $request.SkipCertificateCheck = $true }
            $null = Invoke-RestMethod @request
            Write-CpLog OK "Logged out of the Horizon REST API on $($script:Api.Server)"
        }
    }
    catch {
        Write-CpLog WARN "REST logout failed (the session will expire on its own): $($_.Exception.Message)"
    }
    finally {
        $script:Api = $null
    }
}

function Invoke-CpApiGet {
    <# Returns the full item list for a Horizon inventory resource, or $null on any failure. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Resource,
        [ValidateRange(1, 1000)][int]$PageSize = 500,
        [ValidateRange(1, 1000)][int]$MaxPages = 200
    )
    if ($null -eq $script:Api) { throw 'Not logged in to the Horizon REST API.' }
    foreach ($version in (1..8 | ForEach-Object { "v$_" })) {
        $items = [System.Collections.Generic.List[object]]::new()
        $tryNextVersion = $false
        for ($page = 1; $page -le $MaxPages; $page++) {
            $uri = "https://$($script:Api.Server)/rest/inventory/$version/${Resource}?page=$page&size=$PageSize"
            $headers = $null
            $request = @{ Uri = $uri; Method = 'Get'; Headers = $script:Api.Headers; ErrorAction = 'Stop'; ResponseHeadersVariable = 'headers' }
            if ($script:Api.SkipCert) { $request.SkipCertificateCheck = $true }
            try {
                $data = Invoke-RestMethod @request
            }
            catch {
                $code = 0
                $resp = $_.Exception.PSObject.Properties['Response']
                if ($resp -and $resp.Value) { $code = [int]$resp.Value.StatusCode }
                if ($page -eq 1 -and $code -in 400, 404, 405) {
                    Write-CpLog DETAIL "GET inventory/$version/$Resource -> HTTP $code; trying the next API version"
                    $tryNextVersion = $true
                    break
                }
                Add-CpError -Stage 'Horizon REST' -Action "GET inventory/$version/$Resource page $page" -ErrorRecord $_ -Target "HTTP $code" -Correction 'Check the account has view rights on every access group, then run again.'
                return $null
            }
            foreach ($item in @($data)) { if ($null -ne $item) { $items.Add($item) } }
            $more = $false
            if ($headers) {
                foreach ($key in $headers.Keys) {
                    if ($key -ieq 'HAS_MORE_RECORDS') { $more = ([string](@($headers[$key])[0])) -ieq 'true' }
                }
            }
            Write-CpLog DETAIL "GET inventory/$version/$Resource page $page -> $(@($data).Count) item(s), more=$more"
            if (-not $more) {
                Write-CpLog OK "Horizon $Resource : $($items.Count) item(s) (API $version)"
                return , $items.ToArray()
            }
        }
        if (-not $tryNextVersion) {
            Add-CpError -Stage 'Horizon REST' -Action "GET inventory/$version/$Resource" -Message "Stopped after $MaxPages pages; the list is incomplete." -Correction 'The inventory is larger than expected; do not trust a partial list.'
            return $null
        }
    }
    Add-CpError -Stage 'Horizon REST' -Action "GET inventory/*/$Resource" -Message 'No API version from v1 to v8 accepted the request.' -Correction 'Confirm the Connection Server version and that /rest is reachable.'
    return $null
}

function Get-CpHorizonInventory {
    [CmdletBinding()]
    param()
    Write-CpSection 'Stage 1 - Horizon REST inventory (desktop pools, machines, RDS servers)'
    $inv = [ordered]@{ Ok = $false; Pools = @(); Machines = @(); RdsServers = @() }
    try {
        $null = Connect-CpHorizonApi
        $pools = Invoke-CpApiGet -Resource 'desktop-pools'
        $machines = Invoke-CpApiGet -Resource 'machines'
        $rds = Invoke-CpApiGet -Resource 'rds-servers'
        $inv.Pools = if ($null -ne $pools) { @($pools) } else { @() }
        $inv.Machines = if ($null -ne $machines) { @($machines) } else { @() }
        $inv.RdsServers = if ($null -ne $rds) { @($rds) } else { @() }
        $inv.Ok = ($null -ne $pools -and $null -ne $machines -and $null -ne $rds -and ($inv.Machines.Count + $inv.RdsServers.Count) -gt 0)
        if (-not $inv.Ok) { Write-CpLog WARN 'The Horizon inventory is incomplete or empty; no pae-VM record will be deleted from this run.' }
    }
    catch {
        Add-CpError -Stage 'Horizon REST' -Action 'Log in and read the inventory' -ErrorRecord $_ -Correction 'Check the server name, domain, account and certificate answer, then run again.'
    }
    finally {
        Disconnect-CpHorizonApi
    }
    foreach ($p in $inv.Pools) {
        $count = @($inv.Machines | Where-Object { (Get-CpProp $_ 'desktop_pool_id') -eq (Get-CpProp $p 'id') }).Count
        Write-CpLog DETAIL ("REST pool {0,-30} type={1,-10} source={2,-16} enabled={3,-5} machines={4}" -f (Get-CpProp $p 'name'), (Get-CpProp $p 'type'), (Get-CpProp $p 'source'), (Get-CpProp $p 'enabled'), $count)
    }
    return [pscustomobject]$inv
}

#endregion

#region Stage 2 - ADAM pae-VM records and pool selection

function Get-CpShortName {
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Name)
    if ([string]::IsNullOrWhiteSpace($Name)) { return '' }
    return ($Name.Trim().Split('.')[0]).ToLowerInvariant()
}

function Get-CpServerRdn {
    <# CN value of a DN directly under OU=Servers, lower-case; '' when the DN has another shape. #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$DistinguishedName)
    $m = [regex]::Match([string]$DistinguishedName, '^\s*CN=([^,]+),\s*OU=Servers,', 'IgnoreCase')
    if ($m.Success) { return $m.Groups[1].Value.ToLowerInvariant() }
    return ''
}

function Read-CpLdapRangedValue {
    <# Reads every value of a multi-valued attribute, following ADAM range retrieval. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Server,
        [Parameter(Mandatory)][string]$DistinguishedName,
        [Parameter(Mandatory)][string]$Attribute
    )
    $values = [System.Collections.Generic.List[string]]::new()
    $low = 0
    for ($round = 1; $round -le 10000; $round++) {
        $root = [System.DirectoryServices.DirectoryEntry]::new("LDAP://$Server/$DistinguishedName")
        $searcher = [System.DirectoryServices.DirectorySearcher]::new($root, '(objectClass=*)', [string[]]@("$Attribute;range=$low-*"), [System.DirectoryServices.SearchScope]::Base)
        try {
            $result = $searcher.FindOne()
            if ($null -eq $result) { break }
            $rangeName = $null
            foreach ($propName in $result.Properties.PropertyNames) {
                if ([string]$propName -like "$Attribute;range=*") { $rangeName = [string]$propName }
            }
            if (-not $rangeName) {
                if ($result.Properties.Contains($Attribute)) {
                    foreach ($v in $result.Properties[$Attribute]) { $values.Add([string]$v) }
                }
                break
            }
            foreach ($v in $result.Properties[$rangeName]) { $values.Add([string]$v) }
            $m = [regex]::Match($rangeName, ';range=(\d+)-(\d+|\*)$')
            if (-not $m.Success) { throw "Unexpected range attribute name '$rangeName' on $DistinguishedName" }
            if ($m.Groups[2].Value -eq '*') { break }
            $low = [int]$m.Groups[2].Value + 1
        }
        finally {
            $searcher.Dispose()
            $root.Dispose()
        }
    }
    return , $values.ToArray()
}

function Read-CpPaeVmEntry {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Server, [Parameter(Mandatory)][string]$NamingContext)
    $base = "OU=Servers,$NamingContext"
    $load = [string[]]@('distinguishedname', 'cn', 'pae-displayname', 'iphostnumber', 'pae-moid', 'pae-vmpath', 'whencreated')
    $rows = [System.Collections.Generic.List[object]]::new()
    $root = [System.DirectoryServices.DirectoryEntry]::new("LDAP://$Server/$base")
    $searcher = [System.DirectoryServices.DirectorySearcher]::new($root, '(objectClass=pae-VM)', $load, [System.DirectoryServices.SearchScope]::OneLevel)
    $searcher.PageSize = 1000
    $searcher.SizeLimit = 0
    $results = $null
    try {
        Write-CpLog DETAIL "LDAP search $base (objectClass=pae-VM), one level"
        $results = $searcher.FindAll()
        foreach ($r in $results) {
            $created = Get-CpLdapFirst $r.Properties 'whencreated'
            if ($created -is [datetime]) { $created = [datetime]::SpecifyKind($created, [DateTimeKind]::Utc) } else { $created = $null }
            $rows.Add([pscustomobject]@{
                    DN           = [string](Get-CpLdapFirst $r.Properties 'distinguishedname')
                    CN           = [string](Get-CpLdapFirst $r.Properties 'cn')
                    DisplayName  = [string](Get-CpLdapFirst $r.Properties 'pae-displayname')
                    IpHostNumber = [string](Get-CpLdapFirst $r.Properties 'iphostnumber')
                    MOID         = [string](Get-CpLdapFirst $r.Properties 'pae-moid')
                    VmPath       = [string](Get-CpLdapFirst $r.Properties 'pae-vmpath')
                    WhenCreated  = $created
                })
        }
    }
    finally {
        if ($null -ne $results) { $results.Dispose() }
        $searcher.Dispose()
        $root.Dispose()
    }
    Write-CpLog OK "ADAM: $($rows.Count) pae-VM record(s) under $base"
    return , $rows.ToArray()
}

function Read-CpPaeServerPool {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Server, [Parameter(Mandatory)][string]$NamingContext)
    $base = "OU=Server Groups,$NamingContext"
    $pools = [System.Collections.Generic.List[object]]::new()
    $root = [System.DirectoryServices.DirectoryEntry]::new("LDAP://$Server/$base")
    $searcher = [System.DirectoryServices.DirectorySearcher]::new($root, '(objectClass=pae-ServerPool)', [string[]]@('distinguishedname', 'cn', 'pae-displayname'), [System.DirectoryServices.SearchScope]::OneLevel)
    $searcher.PageSize = 1000
    $searcher.SizeLimit = 0
    $results = $null
    $found = [System.Collections.Generic.List[object]]::new()
    try {
        Write-CpLog DETAIL "LDAP search $base (objectClass=pae-ServerPool), one level"
        $results = $searcher.FindAll()
        foreach ($r in $results) {
            $found.Add([pscustomobject]@{
                    DN          = [string](Get-CpLdapFirst $r.Properties 'distinguishedname')
                    Cn          = [string](Get-CpLdapFirst $r.Properties 'cn')
                    DisplayName = [string](Get-CpLdapFirst $r.Properties 'pae-displayname')
                })
        }
    }
    finally {
        if ($null -ne $results) { $results.Dispose() }
        $searcher.Dispose()
        $root.Dispose()
    }
    foreach ($p in ($found | Sort-Object Cn)) {
        $members = Read-CpLdapRangedValue -Server $Server -DistinguishedName $p.DN -Attribute 'pae-MemberDN'
        $cns = @($members | ForEach-Object { Get-CpServerRdn $_ } | Where-Object { $_ })
        $pools.Add([pscustomobject]@{ DN = $p.DN; Cn = $p.Cn; DisplayName = $p.DisplayName; MemberCns = $cns })
        Write-CpLog DETAIL "ADAM pool $($p.Cn): $($members.Count) pae-MemberDN value(s), $($cns.Count) under OU=Servers"
    }
    Write-CpLog OK "ADAM: $($pools.Count) pae-ServerPool object(s) under $base"
    return , $pools.ToArray()
}

function ConvertFrom-CpSelection {
    <# '' or A = all; N = records in no pool; numbers like 1,3,5-7. Returns $null when invalid. #>
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text, [Parameter(Mandatory)][int]$Max)
    $t = ([string]$Text).Trim()
    if ($t -eq '' -or $t -match '^(?i)(a|all)$') { return [pscustomobject]@{ All = $true; Numbers = @(); Unassigned = $true } }
    $numbers = [System.Collections.Generic.SortedSet[int]]::new()
    $unassigned = $false
    foreach ($part in ($t -split ',')) {
        $p = $part.Trim()
        if ($p -match '^(?i)n$') { $unassigned = $true; continue }
        $range = [regex]::Match($p, '^(\d{1,9})\s*-\s*(\d{1,9})$')
        if ($range.Success) {
            $a = [int]$range.Groups[1].Value; $b = [int]$range.Groups[2].Value
            if ($a -lt 1 -or $b -gt $Max -or $a -gt $b) { return $null }
            for ($i = $a; $i -le $b; $i++) { $null = $numbers.Add($i) }
            continue
        }
        if ($p -match '^\d{1,9}$' -and [int]$p -ge 1 -and [int]$p -le $Max) { $null = $numbers.Add([int]$p); continue }
        return $null
    }
    if ($numbers.Count -eq 0 -and -not $unassigned) { return $null }
    return [pscustomobject]@{ All = $false; Numbers = @($numbers); Unassigned = $unassigned }
}

function Select-CpPoolScope {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Pools,
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Entries,
        [AllowEmptyCollection()][object[]]$RestPools = @()
    )
    $poolByCn = @{}
    foreach ($p in $Pools) { foreach ($cn in $p.MemberCns) { if (-not $poolByCn.ContainsKey($cn)) { $poolByCn[$cn] = $p } } }
    $unassignedCount = @($Entries | Where-Object { -not $poolByCn.ContainsKey($_.CN.ToLowerInvariant()) }).Count

    Write-CpLog INFO ''
    Write-CpLog INFO ('{0,4}  {1,-28} {2,-26} {3,-10} {4,-16} {5,8}' -f 'No', 'Pool ID (ADAM cn)', 'Display name', 'REST type', 'REST source', 'pae-VM')
    for ($i = 0; $i -lt $Pools.Count; $i++) {
        $p = $Pools[$i]
        $rest = $RestPools | Where-Object { (Get-CpProp $_ 'name') -ieq $p.Cn } | Select-Object -First 1
        $records = @($Entries | Where-Object { $hit = $poolByCn[$_.CN.ToLowerInvariant()]; $null -ne $hit -and $hit.DN -eq $p.DN }).Count
        Write-CpLog INFO ('{0,4}  {1,-28} {2,-26} {3,-10} {4,-16} {5,8}' -f ($i + 1), $p.Cn, $p.DisplayName, (Get-CpProp $rest 'type' '-'), (Get-CpProp $rest 'source' '-'), $records)
    }
    Write-CpLog INFO ('{0,4}  {1,-28} {2,-26} {3,-10} {4,-16} {5,8}' -f 'N', '(records in no pool)', '', '', '', $unassignedCount)
    Write-CpLog DETAIL 'REST type/source are shown when the REST pool name equals the ADAM cn; "-" means no match (display only).'

    if (-not $script:Run.Interactive) {
        Write-CpLog DETAIL 'No console - all pools selected.'
        $choice = ConvertFrom-CpSelection -Text 'A' -Max $Pools.Count
    }
    else {
        $choice = $null
        for ($try = 1; $try -le 5 -and $null -eq $choice; $try++) {
            $text = Read-Host 'Pools to scan: Enter or A = all, numbers like 1,3,5-7, N = records in no pool'
            Write-CpLog PROMPT "Pool selection -> '$text'"
            $choice = ConvertFrom-CpSelection -Text $text -Max $Pools.Count
            if ($null -eq $choice) { Write-CpLog WARN "Invalid selection. Use numbers 1-$($Pools.Count), ranges, N or A." }
        }
        if ($null -eq $choice) { throw 'No valid pool selection after 5 tries.' }
    }

    $selectedPools = if ($choice.All) { @($Pools) } else { @($choice.Numbers | ForEach-Object { $Pools[$_ - 1] }) }
    $label = if ($choice.All) { 'all pools and records in no pool' } else { ((@($selectedPools | ForEach-Object Cn) + @(if ($choice.Unassigned) { '(no pool)' })) -join ', ') }
    Write-CpLog OK "Scope: $label"
    return [pscustomobject]@{
        All        = $choice.All
        Pools      = $selectedPools
        Unassigned = $choice.Unassigned
        PoolByCn   = $poolByCn
        Label      = $label
    }
}

#endregion

#region Stage 3 - vCenter connections, VM inventory, ClonePrep folders, pae-VM classification

$script:VcSessions = [System.Collections.Generic.List[object]]::new()

function Connect-CpVCenter {
    [CmdletBinding()]
    [OutputType([bool])]
    param()
    Write-CpSection 'Stage 3a - connect to vCenter Server (PowerCLI)'
    Write-CpLog INFO 'Connect every vCenter Server this pod uses. Internal VMs and pae-VM checks are only as complete as this list.'
    $asked = 0
    while ($true) {
        if ($asked -gt 0 -and -not (Read-CpYesNo -Question 'Does this pod use another vCenter Server that is not connected yet?' -Default $false)) { break }
        $asked++
        $vc = Read-CpText -Question 'vCenter Server FQDN' -Pattern '^[A-Za-z0-9\.\-_]+$' -Hint 'Host name only.'
        if ($script:VcSessions | Where-Object { $_.Name -ieq $vc }) {
            Write-CpLog WARN "$vc is already connected."
            continue
        }
        $user = Read-CpText -Question "vCenter user for $vc as a UPN (for example administrator@vsphere.local)" -Pattern '^[^\s\\@]+@[A-Za-z0-9\.\-_]+$' -Hint 'Use name@domain; iccleanup takes the same -uid value.'
        $skip = Read-CpYesNo -Question "Skip certificate validation for $vc (yes only for an untrusted certificate; iccleanup will then get -skipCertVeri)?" -Default $false
        $cred = $null
        for ($attempt = 1; $attempt -le 3; $attempt++) {
            try {
                $cred = Microsoft.PowerShell.Security\Get-Credential -UserName $user -Message "vCenter password for $user on $vc"
                if ($null -eq $cred) { throw 'No vCenter credential was entered.' }
                if ($skip) {
                    $null = Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Scope Session -Confirm:$false -ErrorAction Stop
                    Write-CpLog DETAIL 'PowerCLI InvalidCertificateAction=Ignore for this PowerShell session only.'
                }
                Write-CpLog DETAIL "Connect-VIServer -Server $vc as $user (password not logged), attempt $attempt"
                $vi = Connect-VIServer -Server $vc -Credential $cred -ErrorAction Stop
                $script:VcSessions.Add([pscustomobject]@{ Name = $vc; User = $user; SkipCert = $skip; Server = $vi })
                Write-CpLog OK "Connected to $vc (vCenter $($vi.Version) build $($vi.Build))"
                break
            }
            catch {
                Add-CpError -Stage 'vCenter' -Action 'Connect-VIServer' -ErrorRecord $_ -Target $vc -Correction 'Check the FQDN, the UPN, the password and the certificate answer.'
                if ($attempt -eq 3 -or -not (Read-CpYesNo -Question "Try $vc again?" -Default $true)) { break }
            }
            finally {
                $cred = $null
            }
        }
    }
    Write-CpLog INFO "vCenter sessions: $($script:VcSessions.Count) ($((@($script:VcSessions | ForEach-Object Name)) -join ', '))"
    return ($script:VcSessions.Count -gt 0)
}

function Disconnect-CpVCenter {
    [CmdletBinding()]
    param()
    foreach ($s in $script:VcSessions) {
        try {
            Disconnect-VIServer -Server $s.Server -Confirm:$false -ErrorAction Stop
            Write-CpLog OK "Disconnected from $($s.Name)"
        }
        catch {
            Write-CpLog WARN "Disconnect from $($s.Name) failed: $($_.Exception.Message)"
        }
    }
    $script:VcSessions.Clear()
}

function Get-CpVCenterVmIndex {
    [CmdletBinding()]
    param()
    Write-CpSection 'Stage 3b - vCenter VM inventory (for the pae-VM check)'
    $names = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $moids = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $ok = $true
    $total = 0
    foreach ($s in $script:VcSessions) {
        try {
            $vms = @(Get-VM -Server $s.Server -ErrorAction Stop)
            if ($vms.Count -eq 0) {
                Add-CpError -Stage 'vCenter' -Action 'Get-VM' -Message 'vCenter returned 0 VMs.' -Target $s.Name -Correction 'The account probably lacks view rights; an empty list would make every record look stale.'
                $ok = $false
                continue
            }
            foreach ($vm in $vms) {
                $null = $names.Add((Get-CpShortName $vm.Name))
                $guestHost = $vm.ExtensionData.Guest.HostName
                if ($guestHost) { $null = $names.Add((Get-CpShortName $guestHost)) }
                $moref = $vm.ExtensionData.MoRef.Value
                if ($moref) { $null = $moids.Add($moref) }
            }
            $total += $vms.Count
            Write-CpLog OK "$($s.Name): $($vms.Count) VM(s)"
        }
        catch {
            Add-CpError -Stage 'vCenter' -Action 'Get-VM' -ErrorRecord $_ -Target $s.Name -Correction 'Fix the vCenter session or permissions and run again.'
            $ok = $false
        }
    }
    return [pscustomobject]@{ Ok = $ok; Names = $names; Moids = $moids; Count = $total }
}

function Get-CpClonePrepInventory {
    <# Read-only inventory of the four ClonePrep folders on every connected vCenter. #>
    [CmdletBinding()]
    param([string]$PodClientId, [Parameter(Mandatory)][string]$Label)
    Write-CpSection "ClonePrep folder inventory ($Label) - read-only"
    $rows = [System.Collections.Generic.List[object]]::new()
    $ok = $true
    foreach ($s in $script:VcSessions) {
        try {
            $vmFolders = @(Get-Folder -Server $s.Server -Type VM -ErrorAction Stop)
            Write-CpLog DETAIL "$($s.Name): $($vmFolders.Count) VM folder(s) in total"
        }
        catch {
            Add-CpError -Stage 'ClonePrep inventory' -Action 'Get-Folder -Type VM' -ErrorRecord $_ -Target $s.Name
            $ok = $false
            continue
        }
        foreach ($folderName in $script:ClonePrepFolderNames) {
            $hits = @($vmFolders | Where-Object { $_.Name -ieq $folderName })
            if ($hits.Count -eq 0) {
                Write-CpLog DETAIL "$($s.Name): folder $folderName not present"
                continue
            }
            foreach ($folder in $hits) {
                if ($folder.Name -cne $folderName) { Write-CpLog WARN "$($s.Name): folder '$($folder.Name)' differs in case from '$folderName'" }
                $folderMoref = $folder.ExtensionData.MoRef.Value
                try {
                    $vms = @(Get-VM -Server $s.Server -Location $folder -ErrorAction Stop)
                }
                catch {
                    Add-CpError -Stage 'ClonePrep inventory' -Action 'Get-VM -Location' -ErrorRecord $_ -Target "$($s.Name)/$folderName"
                    $ok = $false
                    continue
                }
                Write-CpLog EVIDENCE "$($s.Name): $folderName ($folderMoref) holds $($vms.Count) VM(s)"
                foreach ($vm in $vms) {
                    try {
                        $cfg = $vm.ExtensionData.Config
                        $extra = @{}
                        if ($cfg -and $cfg.ExtraConfig) {
                            foreach ($option in $cfg.ExtraConfig) {
                                if ([string]$option.Key -like 'cloneprep.*') { $extra[[string]$option.Key] = [string]$option.Value }
                            }
                        }
                        $client = ([string]$extra[$script:ClonePrepKeys.ClientUuid]).Trim().Trim('{', '}').ToLowerInvariant()
                        $owner = if (-not $client) { 'unknown - no cloneprep.client.uuid' }
                        elseif ($PodClientId -and $client -eq $PodClientId) { 'this pod' }
                        else { 'other client id' }
                        $kind = [regex]::Match($vm.Name, '^(?i)cp-(template|replica|parent)-')
                        $row = [pscustomobject]@{
                            Inventory            = $Label
                            VCenter              = $s.Name
                            ClonePrepFolder      = $folderName
                            FolderMoRef          = $folderMoref
                            ParentFolder         = [string]$vm.Folder.Name
                            VmName               = $vm.Name
                            MoRef                = $vm.ExtensionData.MoRef.Value
                            PowerState           = [string]$vm.PowerState
                            VMHost               = [string]$vm.VMHost.Name
                            Datastores           = if ($cfg) { (@($cfg.DatastoreUrl | ForEach-Object Name) -join ';') } else { '' }
                            CreateDate           = if ($cfg -and $cfg.CreateDate) { ([datetime]$cfg.CreateDate).ToUniversalTime().ToString('o') } else { '' }
                            NamePrefix           = if ($kind.Success) { "cp-$($kind.Groups[1].Value.ToLowerInvariant())" } else { '' }
                            ClientUuid           = $client
                            ReplicaUuid          = [string]$extra[$script:ClonePrepKeys.ReplicaUuid]
                            InternalTemplateUuid = [string]$extra[$script:ClonePrepKeys.InternalTemplateUuid]
                            Owner                = $owner
                            CloneprepKeyNames    = (@($extra.Keys | Sort-Object) -join ';')
                        }
                        $rows.Add($row)
                        Write-CpLog DETAIL ("  {0,-40} {1,-10} {2,-11} owner={3}; host={4}; created={5}" -f $row.VmName, $row.MoRef, $row.PowerState, $row.Owner, $row.VMHost, $row.CreateDate)
                    }
                    catch {
                        Add-CpError -Stage 'ClonePrep inventory' -Action 'Read VM details' -ErrorRecord $_ -Target "$($s.Name)/$($vm.Name)"
                        $ok = $false
                    }
                }
            }
        }
    }
    $byFolder = $rows | Group-Object ClonePrepFolder | ForEach-Object { "$($_.Name)=$($_.Count)" }
    Write-CpLog OK "ClonePrep VMs ($Label): $($rows.Count) [$($byFolder -join ', ')]"
    return [pscustomobject]@{ Ok = $ok; Rows = $rows.ToArray() }
}

function Invoke-CpPaeVmClassification {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Entries,
        [Parameter(Mandatory)]$Scope,
        [Parameter(Mandatory)]$Horizon,
        [Parameter(Mandatory)]$VCenter,
        [Parameter(Mandatory)][datetime]$CutoffUtc
    )
    $hvIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    $hvNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($item in @($Horizon.Machines) + @($Horizon.RdsServers)) {
        $id = [string](Get-CpProp $item 'id')
        if ($id) { $null = $hvIds.Add($id) }
        foreach ($n in @((Get-CpProp $item 'name'), (Get-CpProp $item 'dns_name'))) {
            $short = Get-CpShortName ([string]$n)
            if ($short) { $null = $hvNames.Add($short) }
        }
    }
    Write-CpLog DETAIL "Horizon index: $($hvIds.Count) id(s), $($hvNames.Count) name(s); vCenter index: $($VCenter.Moids.Count) MoRef(s), $($VCenter.Names.Count) name(s)"

    $rows = [System.Collections.Generic.List[object]]::new()
    $selectedDns = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($p in @($Scope.Pools)) { if ($p.DN) { $null = $selectedDns.Add([string]$p.DN) } }
    foreach ($e in $Entries) {
        $cnKey = $e.CN.ToLowerInvariant()
        $pool = if ($Scope.PoolByCn.ContainsKey($cnKey)) { $Scope.PoolByCn[$cnKey] } else { $null }
        $inScope = $Scope.All -or ($null -eq $pool -and $Scope.Unassigned) -or ($null -ne $pool -and $selectedDns.Contains([string]$pool.DN))
        if (-not $inScope) { continue }

        $candidates = [System.Collections.Generic.List[string]]::new()
        foreach ($n in @($e.DisplayName, $e.IpHostNumber, (([string]$e.VmPath) -split '/')[-1])) {
            $parsed = $null
            if ([string]::IsNullOrWhiteSpace($n) -or [System.Net.IPAddress]::TryParse($n, [ref]$parsed)) { continue }
            $short = Get-CpShortName $n
            if ($short -and -not $candidates.Contains($short)) { $candidates.Add($short) }
        }
        # A record is only judged when it has a display name and at least one non-IP name to match on.
        $noName = [string]::IsNullOrWhiteSpace($e.DisplayName) -or $candidates.Count -eq 0
        $inHorizon = $hvIds.Contains($e.CN) -or @($candidates | Where-Object { $hvNames.Contains($_) }).Count -gt 0
        $inVCenter = ($e.MOID -and $VCenter.Moids.Contains($e.MOID)) -or @($candidates | Where-Object { $VCenter.Names.Contains($_) }).Count -gt 0
        $young = ($null -eq $e.WhenCreated) -or ($e.WhenCreated -gt $CutoffUtc)
        $orphan = -not $noName -and -not $inHorizon -and -not $inVCenter -and -not $young
        $verdict = if ($noName) { 'no usable name (blank or IP only) - never removed here' }
        elseif ($inHorizon) { 'known to Horizon' }
        elseif ($inVCenter) { 'VM exists in vCenter but not in Horizon - use horizondbchk, not this script' }
        elseif ($young) { 'created inside the grace period (or no creation time) - kept' }
        else { 'STALE - in neither Horizon nor vCenter' }
        $rows.Add([pscustomobject]@{
                No           = 0
                DisplayName  = $e.DisplayName
                IpHostNumber = $e.IpHostNumber
                Pool         = if ($pool) { $pool.Cn } else { '(no pool)' }
                WhenCreated  = if ($e.WhenCreated) { $e.WhenCreated.ToString('o') } else { '' }
                Stale        = $orphan
                Verdict      = $verdict
                InHorizon    = $inHorizon
                InVCenter    = $inVCenter
                NoName       = $noName
                MOID         = $e.MOID
                VmPath       = $e.VmPath
                CN           = $e.CN
                DN           = $e.DN
                PoolDN       = if ($pool) { $pool.DN } else { '' }
            })
    }
    $sorted = @($rows | Sort-Object @{ Expression = { -not $_.Stale } }, Pool, DisplayName)
    $n = 0
    foreach ($r in $sorted) { if ($r.Stale) { $n++; $r.No = $n } }
    return , $sorted
}

#endregion

#region Stage 2/4 - stale pae-VM records: scan, backup, removal

function Invoke-CpPaeVmScan {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Pre, [Parameter(Mandatory)]$Horizon, [Parameter(Mandatory)]$VcIndex)
    Write-CpSection 'Stage 2 - stale pae-VM records in ADAM (pool selection)'
    $reasons = [System.Collections.Generic.List[string]]::new()
    foreach ($m in $Pre.SchemaMissing) { $reasons.Add("schema object '$m' not confirmed") }

    $entries = Read-CpPaeVmEntry -Server $LdapServer -NamingContext $Pre.NamingContext
    $pools = @()
    try {
        $pools = Read-CpPaeServerPool -Server $LdapServer -NamingContext $Pre.NamingContext
    }
    catch {
        Add-CpError -Stage 'ADAM' -Action 'Read pae-ServerPool membership' -ErrorRecord $_ -Correction 'Pool names in the report will be missing; nothing is deleted from an untrusted scan.'
        $reasons.Add('pool membership could not be read')
    }
    $scope = Select-CpPoolScope -Pools $pools -Entries $entries -RestPools $Horizon.Pools

    $visible = Read-CpYesNo -Question 'Can the Horizon REST account see every machine (MACHINE_VIEW on every pool access group, MACHINE_VIEW or POOL_VIEW on every farm access group, GLOBAL_CONFIG_VIEW if there are unmanaged machines) and can every vCenter account see every VM?' -Default $false
    if (-not $visible) { $reasons.Add('operator did not confirm full Horizon and vCenter visibility') }
    if (-not $Horizon.Ok) { $reasons.Add('Horizon REST inventory incomplete') }
    if (-not $VcIndex.Ok) { $reasons.Add('vCenter inventory incomplete') }

    $cutoff = (Get-Date).ToUniversalTime().AddDays(-$GraceDays)
    Write-CpLog DETAIL "Grace cutoff (UTC): $($cutoff.ToString('o'))"
    $rows = Invoke-CpPaeVmClassification -Entries $entries -Scope $scope -Horizon $Horizon -VCenter $VcIndex -CutoffUtc $cutoff

    foreach ($group in ($rows | Group-Object Verdict)) { Write-CpLog INFO ("  {0,6}  {1}" -f $group.Count, $group.Name) }
    foreach ($r in ($rows | Where-Object Stale)) {
        Write-CpLog DETAIL ("  [{0,3}] {1,-30} pool={2,-24} created={3} DN={4}" -f $r.No, $r.DisplayName, $r.Pool, $r.WhenCreated, $r.DN)
    }
    $csv = Save-CpCsv -Rows $rows -Name 'pae-vm-report.csv'

    $trusted = ($reasons.Count -eq 0)
    if ($trusted) { Write-CpLog OK "Scan trusted: $(@($rows | Where-Object Stale).Count) stale of $($rows.Count) record(s) in scope ($($scope.Label))." }
    else { foreach ($reason in $reasons) { Write-CpLog WARN "Scan not trusted for deletion: $reason" } }
    return [pscustomobject]@{ Created = Get-Date; Rows = $rows; Trusted = $trusted; Reasons = $reasons.ToArray(); Scope = $scope; Csv = $csv }
}

function Invoke-CpAdamBackup {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$VdmExport, [Parameter(Mandatory)][string]$Reason)
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $file = Join-Path $script:Run.LogDir ('adam-backup_{0}_{1}_{2}.ldf' -f $env:COMPUTERNAME, $Reason, $stamp)
    $toolLog = Join-Path $script:Run.LogDir "vdmexport_$stamp.log"
    Write-CpLog STEP "ADAM backup: `"$VdmExport`" -f `"$file`""
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $started = Get-Date
        $output = & $VdmExport -f $file 2>&1
        $code = $LASTEXITCODE
    }
    finally {
        $ErrorActionPreference = $previous
    }
    $lines = @($output | ForEach-Object { [string]$_ })
    foreach ($l in $lines) { Write-CpLog DETAIL "  vdmexport: $l" }
    try {
        $header = @("Command : `"$VdmExport`" -f `"$file`"", "Started : $($started.ToString('o'))", "Exit    : $code", '')
        [System.IO.File]::WriteAllLines($toolLog, [string[]]($header + $lines))
        $script:Run.Outputs.Add($toolLog)
    }
    catch {
        Write-CpLog WARN "Could not write $toolLog : $($_.Exception.Message)"
    }
    $size = if (Test-Path -LiteralPath $file) { (Get-Item -LiteralPath $file).Length } else { 0 }
    if ($code -ne 0 -or $size -lt 1024) {
        Add-CpError -Stage 'ADAM backup' -Action 'vdmexport' -Message "Exit code $code, file size $size bytes." -Target $file -Correction 'Nothing was deleted. Fix vdmexport (elevation, disk space) and run again.'
        return $null
    }
    $script:Run.Outputs.Add($file)
    Write-CpLog OK "ADAM backup written: $file ($size bytes, exit $code)"
    Write-CpLog INFO 'Restore, if ever needed (Horizon documentation): vdmimport -d -p <data recovery password> -f <backup.ldf> > decrypted.LDF'
    Write-CpLog INFO '                                                 then: vdmimport -f decrypted.LDF'
    return $file
}

function Remove-CpPaeVmRecord {
    <# Deletes one pae-VM leaf under OU=Servers after re-checking it. Returns a result row. #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    param([Parameter(Mandatory)]$Row)
    $result = [ordered]@{ Time = (Get-Date).ToString('o'); No = $Row.No; DisplayName = $Row.DisplayName; Pool = $Row.Pool; DN = $Row.DN; Outcome = ''; Detail = '' }
    if ($Row.DN -notmatch '^\s*CN=[^,]+,\s*OU=Servers,') {
        $result.Outcome = 'Skipped'; $result.Detail = 'DN is not directly under OU=Servers'
        return [pscustomobject]$result
    }
    if (-not (Test-CpLdapObject -Server $LdapServer -DistinguishedName $Row.DN)) {
        $result.Outcome = 'Skipped'; $result.Detail = 'record no longer exists'
        return [pscustomobject]$result
    }
    $entry = [System.DirectoryServices.DirectoryEntry]::new("LDAP://$LdapServer/$($Row.DN)")
    $parent = $null
    try {
        $classes = @($entry.Properties['objectClass'] | ForEach-Object { [string]$_ })
        if ($classes -notcontains 'pae-VM') { $result.Outcome = 'Skipped'; $result.Detail = "objectClass is $($classes -join ',')"; return [pscustomobject]$result }
        $currentName = [string](Get-CpLdapFirst $entry.Properties 'pae-DisplayName')
        if ($currentName -cne [string]$Row.DisplayName) { $result.Outcome = 'Skipped'; $result.Detail = "pae-DisplayName changed to '$currentName' since the scan"; return [pscustomobject]$result }
        $childCount = @($entry.Children | ForEach-Object { $_ }).Count
        if ($childCount -gt 0) { $result.Outcome = 'Skipped'; $result.Detail = "object has $childCount child object(s)"; return [pscustomobject]$result }
        if (-not $PSCmdlet.ShouldProcess($Row.DN, 'Delete pae-VM leaf object')) { $result.Outcome = 'Skipped'; $result.Detail = 'ShouldProcess declined'; return [pscustomobject]$result }
        $parent = $entry.Parent
        $parent.Children.Remove($entry)
        if (Test-CpLdapObject -Server $LdapServer -DistinguishedName $Row.DN) {
            $result.Outcome = 'Failed'; $result.Detail = 'object still exists after delete'
        }
        else {
            $result.Outcome = 'Removed'; $result.Detail = 'deleted and verified absent'
        }
        return [pscustomobject]$result
    }
    finally {
        if ($null -ne $parent) { $parent.Dispose() }
        $entry.Dispose()
    }
}

function Invoke-CpPaeVmRemoval {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Report, [Parameter(Mandatory)]$Pre)
    Write-CpSection 'Stage 4 - remove stale pae-VM records from ADAM'
    $stale = @($Report.Rows | Where-Object { $_.Stale -and -not $_.NoName })
    if ($stale.Count -eq 0) { Write-CpLog OK 'No stale pae-VM records in the selected scope - nothing to remove.'; return }

    if ($script:Run.Mode -ne 'Cleanup') {
        foreach ($r in $stale) { Write-CpLog INFO "Report mode - Cleanup would offer: [$($r.No)] $($r.DisplayName) ($($r.Pool)) $($r.DN)" }
        $script:Run.Summary.Add("pae-VM: $($stale.Count) stale record(s) reported, none deleted (Report mode).")
        return
    }
    if (-not $Report.Trusted) {
        Write-CpLog WARN "Nothing deleted - the scan is not trusted: $($Report.Reasons -join '; ')"
        $script:Run.Summary.Add("pae-VM: $($stale.Count) stale record(s) reported, none deleted (scan not trusted).")
        return
    }
    $age = ((Get-Date) - $Report.Created).TotalMinutes
    if ($age -gt $MaxReportAgeMinutes) {
        Write-CpLog WARN ("Nothing deleted - the scan is {0:N0} minute(s) old (limit {1}). Run again." -f $age, $MaxReportAgeMinutes)
        return
    }

    if (-not $script:Run.Interactive) {
        Write-CpLog WARN 'Nothing deleted - choosing records needs an interactive console.'
        return
    }
    $selected = $null
    for ($try = 1; $try -le 5 -and $null -eq $selected; $try++) {
        $text = ([string](Read-Host "Stale records to delete: numbers 1-$($stale.Count) like 1,3,5-7, A = all listed, Enter = none")).Trim()
        Write-CpLog PROMPT "Record selection -> '$text'"
        if ($text -eq '') { Write-CpLog INFO 'No records selected - nothing deleted.'; return }
        $choice = ConvertFrom-CpSelection -Text $text -Max $stale.Count
        if ($null -eq $choice -or ($choice.Unassigned -and -not $choice.All)) { Write-CpLog WARN 'Invalid selection.'; continue }
        $selected = if ($choice.All) { $stale } else { @($stale | Where-Object { $choice.Numbers -contains $_.No }) }
    }
    if ($null -eq $selected) { throw 'No valid record selection after 5 tries.' }

    $keep = [System.Collections.Generic.List[object]]::new()
    foreach ($poolGroup in ($selected | Group-Object Pool)) {
        if ($poolGroup.Name -eq '(no pool)') { foreach ($r in $poolGroup.Group) { $keep.Add($r) }; continue }
        if (Read-CpYesNo -Question "Is provisioning disabled in Horizon Console for pool '$($poolGroup.Name)' ($($poolGroup.Count) record(s))?" -Default $false) {
            foreach ($r in $poolGroup.Group) { $keep.Add($r) }
        }
        else {
            Write-CpLog WARN "Pool $($poolGroup.Name) skipped - disable provisioning first, then run again."
        }
    }
    if ($keep.Count -eq 0) { Write-CpLog INFO 'Nothing left to delete.'; return }

    if (-not (Confirm-CpPhrase -Phrase 'DELETE' -What "delete $($keep.Count) pae-VM record(s) from ADAM on $LdapServer")) { $script:Run.Aborted = $true; return }
    $backup = Invoke-CpAdamBackup -VdmExport $Pre.VdmExport -Reason 'pae-vm-cleanup'
    if (-not $backup) { Write-CpLog ERROR 'No verified backup - nothing deleted.'; return }

    $results = [System.Collections.Generic.List[object]]::new()
    foreach ($r in $keep) {
        try {
            $res = Remove-CpPaeVmRecord -Row $r -Confirm:$false
            $results.Add($res)
            $level = switch ($res.Outcome) { 'Removed' { 'OK' } 'Skipped' { 'WARN' } default { 'ERROR' } }
            Write-CpLog $level "[$($r.No)] $($res.Outcome): $($r.DisplayName) - $($res.Detail)"
            if ($res.Outcome -eq 'Failed') {
                Add-CpError -Stage 'pae-VM removal' -Action 'Delete record' -Message $res.Detail -Target $r.DN -Correction 'Check the ADAM replication state; restore from the backup if needed.'
            }
        }
        catch {
            Add-CpError -Stage 'pae-VM removal' -Action 'Delete record' -ErrorRecord $_ -Target $r.DN -Correction 'Check permissions on OU=Servers; restore from the backup if needed.'
            $results.Add([pscustomobject]@{ Time = (Get-Date).ToString('o'); No = $r.No; DisplayName = $r.DisplayName; Pool = $r.Pool; DN = $r.DN; Outcome = 'Failed'; Detail = $_.Exception.Message })
            if (-not (Read-CpYesNo -Question 'Continue with the next record?' -Default $false)) { $script:Run.Aborted = $true; break }
        }
    }
    $null = Save-CpCsv -Rows $results.ToArray() -Name 'pae-vm-removal.csv'
    $removed = @($results | Where-Object Outcome -eq 'Removed').Count
    $script:Run.Summary.Add("pae-VM: $removed removed, $(@($results | Where-Object Outcome -eq 'Skipped').Count) skipped, $(@($results | Where-Object Outcome -eq 'Failed').Count) failed. Backup: $backup")
    Write-CpLog INFO 'Next: re-enable provisioning on the pools you disabled, then run horizondbchk.cmd --scanMachines to confirm pool health.'
    Write-CpLog INFO 'This script does not touch AD computer accounts, the Events database or any VM.'
}

#endregion

#region Stage 5/6 - iccleanup session (console-attached) and verification

function ConvertTo-CpArgumentLine {
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string[]]$ArgumentList)
    $quoted = foreach ($a in $ArgumentList) {
        if ($a -eq '' -or $a -match '[\s"*?]') { '"' + (($a -replace '(\\*)"', '$1$1\"') -replace '(\\+)$', '$1$1') + '"' }
        else { $a }
    }
    return ($quoted -join ' ')
}

function Invoke-CpIcCleanupSession {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Pre, [Parameter(Mandatory)]$Before)
    Write-CpSection 'Stage 5 - remove unused internal VM groups with Omnissa iccleanup'
    $rows = @($Before.Rows)
    if ($rows.Count -eq 0) {
        Write-CpLog OK 'The four ClonePrep folders hold no VMs on any connected vCenter - nothing for iccleanup to do.'
        $script:Run.Summary.Add('ClonePrep folders: no internal VMs found.')
        return
    }
    $ours = @($rows | Where-Object Owner -eq 'this pod').Count
    $other = @($rows | Where-Object Owner -eq 'other client id').Count
    $noId = $rows.Count - $ours - $other
    Write-CpLog EVIDENCE "ClonePrep VMs: $ours carry this pod's client id ($($Pre.PodClientId)), $other carry another client id, $noId have no cloneprep.client.uuid."
    $idConfirmed = $ours -gt 0
    if (-not $idConfirmed) {
        Write-CpLog WARN "No internal VM carries pae-GUID $($Pre.PodClientId) in cloneprep.client.uuid, so -clientId cannot be confirmed against vCenter."
    }
    if ($other -gt 0) {
        Write-CpLog WARN "$other internal VM(s) belong to another client id (another pod shares this vCenter). -clientId keeps iccleanup to this pod; never run it without -clientId here."
    }

    $groupsDir = Join-Path $env:ProgramData 'ClonePrepCleanup'
    foreach ($s in @($script:VcSessions)) {
        $argList = @('-vc', $s.Name, '-uid', $s.User)
        if ($s.SkipCert) { $argList += '-skipCertVeri' }
        $argList += @('-clientId', $Pre.PodClientId)
        $line = ConvertTo-CpArgumentLine -ArgumentList $argList
        $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
        $groupsFile = Join-Path $groupsDir ('icgroups_{0}_{1}.txt' -f ($s.Name -replace '[^A-Za-z0-9\.\-]', '_'), $stamp)
        $vcRows = @($rows | Where-Object VCenter -eq $s.Name)
        Write-CpLog INFO "vCenter $($s.Name): $($vcRows.Count) internal VM(s) in the ClonePrep folders."
        if ($vcRows.Count -eq 0) { Write-CpLog DETAIL "Nothing to clean on $($s.Name)."; continue }

        $guide = @(
            "Command: `"$($Pre.IcCleanup)`" $line"
            'Inside iccleanup (commands and prompts are the tool''s own):'
            "  1. At 'Please enter vCenter Password:' type the password for $($s.User)."
            "  2. At 'Please input the command (list/unprotect/delete/exit):' type:   list -D"
            '     -D/--detect lists internal VM groups not used by any assignment (prime tag, master VM or snapshot missing).'
            "     If the tool answers 'Wrong options for command', type:   list --detect"
            "  3. At the 'list>' prompt type:   output -F $groupsFile"
            '     (saves all internal VM groups; the file is copied into this run''s log folder).'
            '  4. Type:   delete -h      and read the exact option this build uses for a group index.'
            '  5. Delete ONE unused group at a time with that index option and the index from the latest list -D result.'
            '     iccleanup asks you to type a case-sensitive confirmation before it deletes.'
            "  6. Repeat list -D until it reports: Didn't detect any internal VM groups whose prime tag/master VM/snapshot id is missing."
            '  7. Type back, then exit.'
            'Do NOT use -all and do NOT use the folders option: only unused groups are removed; the four ClonePrep folders stay.'
            "If iccleanup reports 'Cloning of VM ... is in progress', exit and run this script again later."
        )
        foreach ($g in $guide) { Write-CpLog INFO $g }

        if ($script:Run.Mode -ne 'Cleanup') {
            Write-CpLog INFO "Report mode - iccleanup was not started for $($s.Name). Run in Cleanup mode, or start the command above yourself and use only list -D and output."
            continue
        }
        if (-not $idConfirmed -and -not (Read-CpYesNo -Question "Start iccleanup anyway with -clientId $($Pre.PodClientId)?" -Default $false)) {
            Write-CpLog WARN "iccleanup skipped for $($s.Name) - client id not confirmed."
            continue
        }
        if (-not (Confirm-CpPhrase -Phrase 'ICCLEANUP' -What "start Omnissa iccleanup against $($s.Name) for client id $($Pre.PodClientId)")) {
            $script:Run.Aborted = $true
            continue
        }
        try {
            $null = New-Item -ItemType Directory -Path $groupsDir -Force -ErrorAction Stop
        }
        catch {
            Add-CpError -Stage 'iccleanup' -Action 'Create folder for the output file' -ErrorRecord $_ -Target $groupsDir -Correction 'Use another output path at step 3.'
        }

        $toolLog = Join-Path $script:Run.LogDir "iccleanup_$($s.Name -replace '[^A-Za-z0-9\.\-]', '_')_$stamp.log"
        $started = Get-Date
        $code = $null
        Write-CpLog STEP "Starting iccleanup for $($s.Name) in this console. Its own output is not captured (it needs the console to read the password); the transcript records this script's part."
        try {
            $proc = Start-Process -FilePath $Pre.IcCleanup -ArgumentList $line -WorkingDirectory $Pre.ToolsPath -NoNewWindow -PassThru -ErrorAction Stop
            $null = $proc.Handle
            $proc.WaitForExit()
            $code = $proc.ExitCode
            $script:Run['IcLaunched'] = [int]$script:Run['IcLaunched'] + 1
        }
        catch {
            Add-CpError -Stage 'iccleanup' -Action 'Start iccleanup.cmd' -ErrorRecord $_ -Target $s.Name -Correction 'Check the tools folder and run this script from an elevated console window.'
        }
        $finished = Get-Date
        $level = if ($code -eq 0) { 'OK' } else { 'WARN' }
        Write-CpLog $level ("iccleanup for {0} ended: exit code {1}, {2:N0} s" -f $s.Name, $(if ($null -eq $code) { 'n/a' } else { $code }), ($finished - $started).TotalSeconds)
        if ($null -ne $code -and $code -ne 0) {
            Add-CpError -Stage 'iccleanup' -Action 'iccleanup session' -Message "Exit code $code" -Target $s.Name -Correction "Read the tool's messages above. 'Console required to read passwords' means start this script from a real console window; a certification error means answer yes to skip certificate validation."
        }
        try {
            [System.IO.File]::WriteAllLines($toolLog, [string[]]@(
                    "Label    : iccleanup $($s.Name)",
                    "Command  : `"$($Pre.IcCleanup)`" $line",
                    "Directory: $($Pre.ToolsPath)",
                    "Started  : $($started.ToString('o'))",
                    "Finished : $($finished.ToString('o'))",
                    "Exit code: $(if ($null -eq $code) { 'n/a' } else { $code })",
                    'Output   : console-attached (not captured)'))
            $script:Run.Outputs.Add($toolLog)
        }
        catch {
            Write-CpLog WARN "Could not write $toolLog : $($_.Exception.Message)"
        }
        foreach ($f in @(Get-ChildItem -LiteralPath $groupsDir -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -ge $started })) {
            try {
                $copy = Join-Path $script:Run.LogDir $f.Name
                Copy-Item -LiteralPath $f.FullName -Destination $copy -Force -ErrorAction Stop
                $script:Run.Outputs.Add($copy)
                Write-CpLog OK "iccleanup output file copied: $copy"
            }
            catch {
                Write-CpLog WARN "Could not copy $($f.FullName): $($_.Exception.Message)"
            }
        }
    }
}

function Compare-CpClonePrepInventory {
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Before, [Parameter(Mandatory)]$After)
    Write-CpSection 'Stage 6 - verify the ClonePrep folders (before vs after)'
    $afterByKey = @{}
    foreach ($r in $After.Rows) { $afterByKey["$($r.VCenter)|$($r.MoRef)"] = $r }
    $beforeKeys = [System.Collections.Generic.HashSet[string]]::new()
    $diff = [System.Collections.Generic.List[object]]::new()
    foreach ($r in $Before.Rows) {
        $key = "$($r.VCenter)|$($r.MoRef)"
        $null = $beforeKeys.Add($key)
        $status = if ($afterByKey.ContainsKey($key)) { 'StillPresent' } else { 'Removed' }
        $diff.Add([pscustomobject]@{ Status = $status; VCenter = $r.VCenter; ClonePrepFolder = $r.ClonePrepFolder; VmName = $r.VmName; MoRef = $r.MoRef; Owner = $r.Owner; CreateDate = $r.CreateDate })
    }
    foreach ($r in $After.Rows) {
        if (-not $beforeKeys.Contains("$($r.VCenter)|$($r.MoRef)")) {
            $diff.Add([pscustomobject]@{ Status = 'New'; VCenter = $r.VCenter; ClonePrepFolder = $r.ClonePrepFolder; VmName = $r.VmName; MoRef = $r.MoRef; Owner = $r.Owner; CreateDate = $r.CreateDate })
        }
    }
    foreach ($d in $diff) { Write-CpLog DETAIL ("  {0,-12} {1,-40} {2,-10} {3}" -f $d.Status, $d.VmName, $d.MoRef, $d.ClonePrepFolder) }
    $null = Save-CpCsv -Rows $diff.ToArray() -Name 'clone-prep-diff.csv'
    $removed = @($diff | Where-Object Status -eq 'Removed').Count
    $still = @($diff | Where-Object Status -eq 'StillPresent').Count
    $new = @($diff | Where-Object Status -eq 'New').Count
    Write-CpLog OK "ClonePrep verification: $removed removed, $still still present, $new new."
    if (-not $After.Ok) { Write-CpLog WARN 'The after-inventory had errors, so "Removed" may include VMs that could not be read.' }
    $script:Run.Summary.Add("ClonePrep folders: $removed VM(s) removed, $still still present (in use or not deleted), $new new.")
}

#endregion

#region Summary and main flow

function Write-CpSummary {
    [CmdletBinding()]
    param([int]$ExitCode)
    Write-CpSection 'Run summary'
    Write-CpLog INFO ("Mode {0}, target {1}, duration {2:hh\:mm\:ss}" -f $script:Run.Mode, $script:Run.Target, ((Get-Date) - $script:Run.Started))
    foreach ($line in $script:Run.Summary) { Write-CpLog INFO $line }
    Write-CpLog INFO "Errors: $($script:Run.Errors.Count)$(if ($script:Run.Errors.Count) { " (see $($script:Run.ErrorCsv))" }); warnings: $($script:Run.WarningCount)"
    foreach ($o in ($script:Run.Outputs | Select-Object -Unique)) { Write-CpLog INFO "Output: $o" }
    Write-CpLog INFO 'Limits of this run (reported, not guessed):'
    Write-CpLog INFO '  - The delete index option of iccleanup is not visible in the shipped strings; read it from "delete -h" in the tool.'
    Write-CpLog INFO '  - Internal VM groups are not mapped to pools here; iccleanup "list -D" (not used by any assignment) is the deciding test.'
    Write-CpLog INFO '  - pae-VM records count as present in Horizon or vCenter when id, MoRef or any name matches; any match keeps the record.'
    Write-CpLog INFO '  - iccleanup output is console-only; keep the console window or its scroll-back if you need that text.'
    $meaning = switch ($ExitCode) { 0 { 'finished with no errors' } 1 { 'pre-flight failed' } 2 { 'finished with errors' } 3 { 'stopped by the operator' } default { 'unknown' } }
    Write-CpLog INFO "Exit code $ExitCode ($meaning). Session log: $($script:Run.LogFile)"
}

function Invoke-CpMain {
    [CmdletBinding()]
    param()
    $script:Run['IcLaunched'] = 0
    $pre = Invoke-CpPreflight
    if ($null -eq $pre) { return 1 }
    $doAdam = $script:Run.Target -in 'All', 'AdamRecords'
    $doFolders = $script:Run.Target -in 'All', 'ClonePrepFolders'

    $horizon = $null
    if ($doAdam) { $horizon = Get-CpHorizonInventory }

    if (-not (Connect-CpVCenter)) {
        Add-CpError -Stage 'vCenter' -Action 'Connect' -Message 'No vCenter Server is connected.' -Correction 'At least one vCenter is required for both targets.'
        return 2
    }

    $report = $null
    if ($doAdam) {
        $vcIndex = Get-CpVCenterVmIndex
        try { $report = Invoke-CpPaeVmScan -Pre $pre -Horizon $horizon -VcIndex $vcIndex }
        catch { Add-CpError -Stage 'pae-VM scan' -Action 'Scan' -ErrorRecord $_ -Correction 'No pae-VM record was changed.' }
    }

    $before = $null
    if ($doFolders) {
        $before = Get-CpClonePrepInventory -PodClientId $pre.PodClientId -Label 'before'
        $null = Save-CpCsv -Rows $before.Rows -Name 'clone-prep-before.csv'
    }

    if ($doAdam -and $null -ne $report) {
        try { Invoke-CpPaeVmRemoval -Report $report -Pre $pre }
        catch { Add-CpError -Stage 'pae-VM removal' -Action 'Removal' -ErrorRecord $_ -Correction 'Check pae-vm-removal.csv and the ADAM backup.' }
    }

    if ($doFolders -and $null -ne $before) {
        try { Invoke-CpIcCleanupSession -Pre $pre -Before $before }
        catch { Add-CpError -Stage 'iccleanup' -Action 'Session' -ErrorRecord $_ }
        if ([int]$script:Run['IcLaunched'] -gt 0) {
            $after = Get-CpClonePrepInventory -PodClientId $pre.PodClientId -Label 'after'
            $null = Save-CpCsv -Rows $after.Rows -Name 'clone-prep-after.csv'
            Compare-CpClonePrepInventory -Before $before -After $after
        }
        elseif ($script:Run.Mode -eq 'Report') {
            $script:Run.Summary.Add("ClonePrep folders: $(@($before.Rows).Count) internal VM(s) inventoried, nothing changed (Report mode).")
        }
    }

    if ($script:Run.Aborted) { return 3 }
    if ($script:Run.Errors.Count -gt 0) { return 2 }
    return 0
}

$exitCode = 0
try {
    Initialize-CpRun -Root $LogRoot
    $exitCode = [int](@(Invoke-CpMain)[-1])
}
catch {
    if ($script:Run.LogFile) { Add-CpError -Stage 'Run' -Action 'Unhandled failure' -ErrorRecord $_ }
    else { Write-Host "FATAL: $($_.Exception.Message)" -ForegroundColor Red }
    $exitCode = 2
}
finally {
    Disconnect-CpHorizonApi
    if ($script:VcSessions.Count -gt 0) { Disconnect-CpVCenter }
    if ($script:Run.LogFile) { Write-CpSummary -ExitCode $exitCode }
    if ($script:Run.TranscriptOn) {
        try { $null = Stop-Transcript } catch { Write-Warning "Stop-Transcript failed: $($_.Exception.Message)" }
    }
}
exit $exitCode

#endregion
