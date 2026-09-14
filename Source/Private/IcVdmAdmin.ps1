<#
  vdmadmin.exe: one argument builder per documented command form, the
  read-only / state-changing classification, and a single runner that gates,
  logs and saves output.

  Built from the Horizon 8 Administration guide (V2606, syntax identical back
  to V2206), vdmadmin Command Usage and Command Options pages. Doc errata are
  handled as noted beside each builder:
    1 -getDCT and -outfile are separate arguments
    2 -domain and -clientid are separate arguments
    3 -markForSpaceReclamation is spelled in lower camel case
    4 -b is never passed to -R or -T
    5 -I -eventSyslog is not offered -b (its syntax lines omit it)
    6 -T -list and -removeall take -owner only
    7 -H always takes -xml; -I -report always takes -xml or -csv

  Forms that put a password on the command line are deliberately not built:
  -Q -clientauth -password, -T -domainauth -add/-update, and
  -I -eventSyslog -user/-password. -b is only ever "-b user *", so vdmadmin
  prompts for the password itself.
#>

function Get-IcVdmAdminAuthArgument {
    <# "-b user *" for running as another Administrators-role user, or nothing. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z]$')][string]$Option,
        [string]$UserName
    )

    if (-not $UserName) { return @() }
    $opt = $Option.ToUpperInvariant()
    if ($opt -in @('R', 'T')) {
        Write-IcLog "vdmadmin -$opt does not accept -b. Run the toolkit as an Administrators-role user instead." -Level WARN
        return @()
    }
    if ($UserName -notmatch (Get-IcPattern -Name 'DomainUserOrUpn')) {
        throw "-b needs DOMAIN\user or user@domain, not '$UserName'."
    }
    return @('-b', $UserName, '*')
}

function Join-IcVdmAdminCommand {
    <#
      The full vdmadmin argument vector. -b goes straight after the option
      letter, except for -Q, whose syntax prints it after the sub-operation
      ("-Q -clientauth -add [-b ...]", "-Q -enable [-b ...]").
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z]$')][string]$Option,
        [AllowNull()][AllowEmptyCollection()][string[]]$AuthArgument = @(),
        [AllowNull()][AllowEmptyCollection()][string[]]$ArgumentList = @()
    )

    $opt  = '-' + $Option.ToUpperInvariant()
    $auth = @($AuthArgument | Where-Object { $_ })
    $rest = @($ArgumentList | Where-Object { $null -ne $_ })
    if ($auth.Count -eq 0) { return @($opt) + $rest }

    $at = 0
    if ($opt -eq '-Q' -and $rest.Count -gt 0) {
        $at = if ($rest[0] -ieq '-clientauth') { [math]::Min(2, $rest.Count) } else { 1 }
    }
    return @($opt) + @($rest | Select-Object -First $at) + $auth + @($rest | Select-Object -Skip $at)
}

function Test-IcVdmAdminStateChange {
    <#
      True when a vdmadmin command changes configuration, AD, LDAP or VM
      state; false when it only displays or reports. Unknown options count as
      state changes, so they are always gated.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z]$')][string]$Option,
        [AllowNull()][AllowEmptyCollection()][string[]]$ArgumentList = @()
    )

    $a = @($ArgumentList | Where-Object { $_ } | ForEach-Object { ([string]$_).ToLowerInvariant() })
    switch ($Option.ToUpperInvariant()) {
        'A' { return (($a -contains '-setloglevel') -or (($a -contains '-override') -and (($a -contains '-i') -or ($a -contains '-r')))) }
        'H' { return $false }
        'I' { return ($a -contains '-eventsyslog') }
        'M' { return ($a -contains '-markforspacereclamation') }
        'N' { return (($a -contains '-add') -or ($a -contains '-remove') -or ($a -contains '-removeall')) }
        'O' { return $false }
        'P' { return $false }
        'Q' { return -not (($a -contains '-clientauth') -and (($a -contains '-getdefaults') -or ($a -contains '-list'))) }
        'R' { return $false }
        'T' { return -not ($a -contains '-list') }
        'U' { return $false }
        'X' { return (($a -contains '-resolve') -or ($a -contains '-seizeschemamaster')) }
        default { return $true }   # F, L, S, V and anything unknown
    }
}

function Get-IcVdmAdminAgentArgument {
    <# -A: agent logging (1a) and IP address override (1b). #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('getstatus', 'getversion', 'getloglevel', 'list', 'getlogfile', 'getDCT', 'setloglevel', 'overrideList', 'overrideSet', 'overrideRemove')]
        [string]$Operation,
        [Parameter(Mandatory)][string]$Desktop,
        [string]$Machine,
        [string]$LogFile,
        [string]$OutFile,
        [string]$Level,
        [string]$Address,
        [switch]$Xml
    )

    if ($Operation -in @('list', 'getlogfile', 'getDCT', 'overrideList', 'overrideSet') -and -not $Machine) {
        throw "-m machine is required for -A $Operation."
    }
    $d = @('-d', $Desktop)
    $m = @()
    if ($Machine) { $m = @('-m', $Machine) }

    switch ($Operation) {
        'getDCT' {
            if (-not $OutFile) { throw '-outfile is required for -getDCT.' }
            return @('-getDCT', '-outfile', $OutFile) + $d + $m
        }
        'getlogfile' {
            if (-not $LogFile) { throw 'The log file name is required for -getlogfile.' }
            if (-not $OutFile) { throw '-outfile is required for -getlogfile.' }
            return @('-getlogfile', $LogFile, '-outfile', $OutFile) + $d + $m
        }
        'list' {
            $x = @()
            if ($Xml) { $x = @('-xml', '-n') }
            return @('-list') + $x + $d + $m
        }
        'setloglevel' {
            if ($Level -notin @('debug', 'normal', 'trace')) { throw '-setloglevel takes debug, normal or trace.' }
            return @('-setloglevel', $Level.ToLowerInvariant()) + $d + $m
        }
        'overrideList' { return @('-override', '-list') + $d + $m }
        'overrideSet' {
            if (-not $Address) { throw '-i ip_or_dns is required to set an override.' }
            return @('-override', '-i', $Address) + $d + $m
        }
        'overrideRemove' { return @('-override', '-r') + $d + $m }
    }

    # getstatus, getversion, getloglevel: [-xml] only, no -w/-n in their syntax.
    $x = @()
    if ($Xml) { $x = @('-xml') }
    return @('-' + $Operation.ToLowerInvariant()) + $x + $d + $m
}

function Get-IcVdmAdminFspArgument {
    <# -F: update foreign security principals for one user, or all users when -User is blank. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param([string]$User)

    if (-not $User) { return @() }
    if ($User -notmatch (Get-IcPattern -Name 'DomainUser')) { throw "-u needs DOMAIN\user, not '$User'." }
    return @('-u', $User)
}

function Get-IcVdmAdminHealthArgument {
    <# -H: health monitors. Every form takes -xml (erratum 7); -n keeps the capture in UTF-8. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [ValidateSet('CBMonitor', 'DBMonitor', 'DomainMonitor', 'SGMonitor', 'VCMonitor')][string]$MonitorId,
        [string]$InstanceId
    )

    if ($InstanceId -and -not $MonitorId) { throw '-instanceid needs -monitorid.' }
    if (-not $MonitorId) { return @('-list', '-xml', '-n') }
    $id = @('CBMonitor', 'DBMonitor', 'DomainMonitor', 'SGMonitor', 'VCMonitor') | Where-Object { $_ -ieq $MonitorId } | Select-Object -First 1
    if (-not $InstanceId) { return @('-list', '-monitorid', $id, '-xml', '-n') }
    return @('-monitorid', $id, '-instanceid', $InstanceId, '-xml', '-n')
}

function Get-IcVdmAdminReportArgument {
    <# -I: list reports, or run one report as XML or CSV (erratum 7). #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('list', 'report')][string]$Operation,
        [string]$Report,
        [string]$View,
        [string]$StartDate,
        [string]$EndDate,
        [ValidateSet('text', 'xml', 'csv')][string]$Format = 'text'
    )

    $fmt = $Format.ToLowerInvariant()
    if ($Operation -eq 'list') {
        if ($fmt -eq 'csv') { throw '-I -list takes -xml, not -csv.' }
        if ($fmt -eq 'xml') { return @('-list', '-xml', '-n') }
        return @('-list')
    }

    if (-not $Report -or -not $View) { throw '-I -report needs a report and a view name (see -I -list).' }
    if ($fmt -eq 'text') { throw '-I -report needs -xml or -csv.' }
    $datePattern = Get-IcPattern -Name 'VdmAdminDate'
    $a = @('-report', $Report, '-view', $View)
    if ($StartDate) {
        if ($StartDate -notmatch $datePattern) { throw "-startdate must be yyyy-MM-dd-HH:mm:ss, not '$StartDate'." }
        $a += @('-startdate', $StartDate)
    }
    if ($EndDate) {
        if ($EndDate -notmatch $datePattern) { throw "-enddate must be yyyy-MM-dd-HH:mm:ss, not '$EndDate'." }
        $a += @('-enddate', $EndDate)
    }
    return $a + @('-n', "-$fmt")
}

function Get-IcVdmAdminSyslogArgument {
    <#
      -I -eventSyslog. The -user/-password form is not built: it puts a
      password on the command line.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('disable', 'enableLocal', 'enablePath')][string]$Operation,
        [string]$Path
    )

    switch ($Operation) {
        'disable'     { return @('-eventSyslog', '-disable') }
        'enableLocal' { return @('-eventSyslog', '-enable', '-localOnly') }
    }
    if (-not $Path -or $Path -notmatch (Get-IcPattern -Name 'UncPath')) { throw "-path needs a UNC path such as \\server\share\events, not '$Path'." }
    return @('-eventSyslog', '-enable', '-path', $Path)
}

function Get-IcVdmAdminAssignArgument {
    <# -L: assign a dedicated machine, or remove assignments by machine or by user. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('assign', 'unassign')][string]$Operation,
        [Parameter(Mandatory)][string]$Desktop,
        [string]$Machine,
        [string]$User
    )

    if ($User -and $User -notmatch (Get-IcPattern -Name 'DomainUser')) { throw "-u needs DOMAIN\user, not '$User'." }
    if ($Operation -eq 'assign') {
        if (-not $Machine -or -not $User) { throw 'Assigning needs both -m machine and -u DOMAIN\user.' }
        return @('-d', $Desktop, '-m', $Machine, '-u', $User)
    }
    if ([bool]$Machine -eq [bool]$User) { throw 'Unassigning needs exactly one of -m machine or -u DOMAIN\user.' }
    if ($Machine) { return @('-d', $Desktop, '-m', $Machine, '-r') }
    return @('-d', $Desktop, '-u', $User, '-r')
}

function Get-IcVdmAdminMachineArgument {
    <# -M: machine information (6a), or mark an instant clone for space reclamation (6b, erratum 3). #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('info', 'reclaim')][string]$Operation,
        [string]$Machine,
        [string]$User,
        [string]$Desktop,
        [ValidateSet('text', 'xml', 'csv')][string]$Format = 'text'
    )

    if ($Operation -eq 'reclaim') {
        if (-not $Desktop -or -not $Machine) { throw '-markForSpaceReclamation needs -d desktop and -m machine.' }
        return @('-d', $Desktop, '-m', $Machine, '-markForSpaceReclamation')
    }

    if ($Machine -and ($User -or $Desktop)) { throw 'Give -m machine, or -u DOMAIN\user with or without -d desktop - not both.' }
    if (-not ($Machine -or $User -or $Desktop)) { throw 'Give -m machine, or -u DOMAIN\user and/or -d desktop.' }
    if ($User -and $User -notmatch (Get-IcPattern -Name 'DomainUser')) { throw "-u needs DOMAIN\user, not '$User'." }

    $a = @()
    if ($Machine) { $a += @('-m', $Machine) }
    if ($User)    { $a += @('-u', $User) }
    if ($Desktop) { $a += @('-d', $Desktop) }
    $fmt = $Format.ToLowerInvariant()
    if ($fmt -ne 'text') { $a += @("-$fmt", '-n') }
    return $a
}

function Get-IcVdmAdminDomainFilterArgument {
    <# -N -domains: list the filters, or change the exclusion, inclusion or search list. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('list', 'listActive', 'add', 'remove', 'removeAll')][string]$Operation,
        [ValidateSet('exclude', 'include', 'search')][string]$List,
        [string]$Domain,
        [string]$Server,
        [switch]$Xml
    )

    $x = @()
    if ($Xml) { $x = @('-xml', '-n') }
    switch ($Operation) {
        'list'       { return @('-domains', '-list') + $x }
        'listActive' { return @('-domains', '-list', '-active') + $x }
    }

    if (-not $List) { throw "-N $Operation needs one of -exclude, -include or -search." }
    $s = @()
    if ($Server) { $s = @('-s', $Server) }
    $l = '-' + $List.ToLowerInvariant()

    if ($Operation -eq 'removeAll') { return @('-domains', $l, '-removeall') + $s }

    if (-not $Domain -or $Domain -notmatch (Get-IcPattern -Name 'NetBiosName')) {
        throw "-domain takes the NetBIOS name of the domain, not '$Domain'."
    }
    return @('-domains', $l, '-domain', $Domain, ('-' + $Operation.ToLowerInvariant())) + $s
}

function Get-IcVdmAdminUnentitledArgument {
    <# -O (machines) and -P (policies) of unentitled users; both take the same arguments. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [ValidateSet('none', 'machine', 'user')][string]$Order = 'none',
        [switch]$Xml,
        [switch]$NoXslt,
        [string]$XsltPath
    )

    if (($NoXslt -or $XsltPath) -and -not $Xml) { throw '-noxslt and -xsltpath only apply with -xml.' }
    if ($NoXslt -and $XsltPath) { throw 'Use -noxslt or -xsltpath, not both.' }

    $a = @()
    switch ($Order) {
        'machine' { $a += '-ld' }
        'user'    { $a += '-lu' }
    }
    if ($Xml) {
        $a += @('-n', '-xml')
        if ($NoXslt)   { $a += '-noxslt' }
        if ($XsltPath) { $a += @('-xsltpath', $XsltPath) }
    }
    return $a
}

function Get-IcVdmAdminKioskArgument {
    <#
      -Q: kiosk mode clients. Accounts are always created or updated with
      -genpassword (erratum 2 handled: -domain and -clientid are separate);
      the -password form is not built. -removeall always carries -force
      because the toolkit has already confirmed it and the utility's own
      prompt would hang a captured run.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('getDefaults', 'list', 'add', 'update', 'remove', 'removeAll', 'setDefaults', 'enable', 'disable')]
        [string]$Operation,
        [string]$Domain,
        [string]$ClientId,
        [string]$OrganizationalUnit,
        [ValidateSet('unchanged', 'expire', 'noexpire')][string]$PasswordExpiry = 'unchanged',
        [string]$Group,
        [switch]$NoGroup,
        [string]$Description,
        [string]$Server,
        [switch]$RequirePassword,
        [switch]$Xml
    )

    if ($Group -and $NoGroup) { throw 'Use -group or -nogroup, not both.' }

    $extra = @()
    if ($OrganizationalUnit) { $extra += @('-ou', $OrganizationalUnit) }
    switch ($PasswordExpiry) {
        'expire'   { $extra += '-expirepassword' }
        'noexpire' { $extra += '-noexpirepassword' }
    }
    if ($Group)   { $extra += @('-group', $Group) }
    if ($NoGroup) { $extra += '-nogroup' }

    $x = @()
    if ($Xml) { $x = @('-xml') }

    switch ($Operation) {
        'getDefaults' { return @('-clientauth', '-getdefaults') + $x }
        'list'        { return @('-clientauth', '-list') + $x }
        'removeAll'   { return @('-clientauth', '-removeall', '-force') }
        'setDefaults' {
            if ($extra.Count -eq 0) { throw '-setdefaults needs at least one of -ou, -expirepassword/-noexpirepassword, -group/-nogroup.' }
            return @('-clientauth', '-setdefaults') + $extra
        }
        'enable' {
            if (-not $Server -or $Server -notmatch (Get-IcPattern -Name 'NetBiosName')) { throw "-s takes the Connection Server NetBIOS name, not '$Server'." }
            $r = @()
            if ($RequirePassword) { $r = @('-requirepassword') }
            return @('-enable', '-s', $Server) + $r
        }
        'disable' {
            if (-not $Server -or $Server -notmatch (Get-IcPattern -Name 'NetBiosName')) { throw "-s takes the Connection Server NetBIOS name, not '$Server'." }
            return @('-disable', '-s', $Server)
        }
    }

    # add, update, remove
    if (-not $Domain) { throw "-Q $Operation needs -domain." }
    if (-not $ClientId -or $ClientId -notmatch (Get-IcPattern -Name 'KioskClientId')) {
        throw "-clientid takes a MAC address or a client name of at most 20 characters, not '$ClientId'."
    }
    $id = @('-domain', $Domain, '-clientid', $ClientId)
    $desc = @()
    if ($Description) { $desc = @('-description', $Description) }

    switch ($Operation) {
        'remove' { return @('-clientauth', '-remove') + $id }
        'update' { return @('-clientauth', '-update') + $id + @('-genpassword') + $desc }
    }
    return @('-clientauth', '-add') + $id + @('-genpassword') + $extra + $desc
}

function Get-IcVdmAdminFirstUserArgument {
    <# -R: first user of a machine, by IP address. Works only with agents older than View Agent 5.1. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Address)

    if ($Address -notmatch (Get-IcPattern -Name 'IpV4Address')) { throw "-R -i takes the machine's IP address, not '$Address'." }
    return @('-i', $Address)
}

function Get-IcVdmAdminServerRemoveArgument {
    <# -S: remove a Connection Server entry from the replicated configuration. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Server)

    if ($Server -notmatch (Get-IcPattern -Name 'NetBiosName')) { throw "-s takes the Connection Server NetBIOS name, not '$Server'." }
    return @('-r', '-s', $Server)
}

function Get-IcVdmAdminDomainAuthArgument {
    <#
      -T -domainauth: list or remove administrator secondary credentials.
      -add and -update take a plain-text -password and are not built.
      -list and -removeall take -owner only (erratum 6).
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('list', 'remove', 'removeAll')][string]$Operation,
        [Parameter(Mandatory)][string]$Owner,
        [string]$User
    )

    $userPattern = Get-IcPattern -Name 'DomainUser'
    if ($Owner -notmatch $userPattern) { throw "-owner needs DOMAIN\user, not '$Owner'." }
    switch ($Operation) {
        'list'      { return @('-domainauth', '-list', '-owner', $Owner) }
        'removeAll' { return @('-domainauth', '-removeall', '-owner', $Owner) }
    }
    if (-not $User -or $User -notmatch $userPattern) { throw "-user needs DOMAIN\user, not '$User'." }
    return @('-domainauth', '-remove', '-owner', $Owner, '-user', $User)
}

function Get-IcVdmAdminUserArgument {
    <# -U: information about a user. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$User,
        [switch]$Xml
    )

    if ($User -notmatch (Get-IcPattern -Name 'DomainUser')) { throw "-u needs DOMAIN\user, not '$User'." }
    $a = @('-u', $User)
    if ($Xml) { $a += @('-n', '-xml') }
    return $a
}

function Get-IcVdmAdminLockArgument {
    <# -V: unlock (-e) or lock (-p) machines, by pool and machine names or by vCenter DN and inventory path. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('unlock', 'lock')][string]$Operation,
        [string]$Desktop,
        [AllowEmptyCollection()][string[]]$Machine = @(),
        [string]$VCenterDn,
        [string]$VmPath
    )

    $flag = if ($Operation -eq 'unlock') { '-e' } else { '-p' }
    $machines = @($Machine | Where-Object { $_ })
    $byPool = [bool]$Desktop -or $machines.Count -gt 0
    $byPath = [bool]$VCenterDn -or [bool]$VmPath

    if ($byPool -and $byPath) { throw 'Use -d/-m or -vcdn/-vmpath, not both.' }
    if ($byPool) {
        if (-not $Desktop -or $machines.Count -eq 0) { throw '-V by pool needs -d desktop and at least one -m machine.' }
        $a = @($flag, '-d', $Desktop)
        foreach ($m in $machines) { $a += @('-m', $m) }
        return $a
    }
    if ($byPath) {
        if (-not $VCenterDn -or -not $VmPath) { throw '-V by path needs both -vcdn and -vmpath.' }
        return @($flag, '-vcdn', $VCenterDn, '-vmpath', $VmPath)
    }
    throw '-V needs -d with -m, or -vcdn with -vmpath.'
}

function Get-IcVdmAdminCollisionArgument {
    <# -X: detect or resolve LDAP entry and schema collisions, or seize the schema master role. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('collisions', 'schemaCollisions', 'seizeSchemaMaster')][string]$Operation,
        [switch]$Resolve,
        [switch]$Global
    )

    switch ($Operation) {
        'collisions' {
            if ($Global) { throw '-collisions does not take -global.' }
            $a = @('-collisions')
            if ($Resolve) { $a += '-resolve' }
            return $a
        }
        'schemaCollisions' {
            $a = @('-schemacollisions')
            if ($Resolve) { $a += '-resolve' }
            if ($Global)  { $a += '-global' }
            return $a
        }
    }
    if ($Resolve) { throw '-seizeSchemaMaster does not take -resolve.' }
    $a = @('-seizeSchemaMaster')
    if ($Global) { $a += '-global' }
    return $a
}

function Invoke-IcVdmAdmin {
    <#
      Run one vdmadmin command. State-changing commands (per
      Test-IcVdmAdminStateChange) go through the typed confirmation gate;
      read-only ones run even under -DryRun. Captured output is saved to the
      results folder. Runs that carry "-b user *", or pass -Console (kiosk
      accounts whose generated password is printed), are attached to the
      console and nothing is captured.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z]$')][string]$Option,
        [AllowNull()][AllowEmptyCollection()][string[]]$ArgumentList = @(),
        [AllowNull()][AllowEmptyCollection()][string[]]$AuthArgument = @(),
        [string]$Label,
        [string]$Target = '',
        [string]$Impact = '',
        [string]$Phrase = 'YES',
        [switch]$Console
    )

    $opt  = $Option.ToUpperInvariant()
    $item = "vdmadmin -$opt $Target".Trim()
    $tool = 'vdmadmin.exe'
    if (-not $script:Ctx.Tools.ContainsKey($tool)) {
        Write-IcLog 'vdmadmin.exe is not present in the tools folder on this server.' -Level ERROR
        Write-IcResult -Item $item -Status Skipped -Detail 'utility not found' | Out-Null
        return $null
    }

    $auth    = @($AuthArgument | Where-Object { $_ })
    $full    = @(Join-IcVdmAdminCommand -Option $opt -AuthArgument $auth -ArgumentList $ArgumentList)
    $display = 'vdmadmin.exe ' + (ConvertTo-IcCommandLine -ArgumentList $full)
    $lower   = @($full | ForEach-Object { ([string]$_).ToLowerInvariant() })
    Write-IcLog "Command: $display" -Level INFO

    if (Test-IcVdmAdminStateChange -Option $opt -ArgumentList $ArgumentList) {
        $state = $true
        $tgt = if ($Target) { $Target } else { "vdmadmin -$opt" }
        if (-not (Confirm-IcDestructive -Action $display -Target $tgt -Impact $Impact -Phrase $Phrase)) { return $null }
    } else {
        $state = $false
        if ($script:Ctx.DryRun) { Write-IcLog '[DRY-RUN] read-only vdmadmin command still runs.' -Level DEBUG }
    }

    $lbl = if ($Label) { $Label } else { 'vdmadmin_' + $opt.ToLowerInvariant() }
    $useConsole = $Console -or ($auth.Count -gt 0)
    if ($useConsole -and -not (Test-IcInteractive)) {
        Write-IcLog 'This vdmadmin command prompts on the console, so it is not run unattended.' -Level WARN
        Write-IcResult -Item $item -Status Skipped -Detail 'needs an interactive console' | Out-Null
        return $null
    }

    $params = @{
        Label           = $lbl
        FilePath        = $script:Ctx.Tools[$tool]
        ArgumentList    = $full
        DisplayOverride = $display
    }

    if ($useConsole) {
        $res = Invoke-IcTool @params -Console
    } else {
        # -xml without -n is UTF-16 by default; decode it as such while capturing.
        $utf16 = ($lower -contains '-xml') -and -not ($lower -contains '-n')
        $prevEncoding = $null
        if ($utf16) {
            try {
                $prevEncoding = [Console]::OutputEncoding
                [Console]::OutputEncoding = [System.Text.Encoding]::Unicode
            } catch {
                $prevEncoding = $null
            }
        }
        try {
            $res = Invoke-IcTool @params
        } finally {
            if ($prevEncoding) {
                try { [Console]::OutputEncoding = $prevEncoding } catch { Write-IcLog 'Could not restore the console output encoding.' -Level DEBUG }
            }
        }
    }

    $saved = $null
    if (-not $useConsole -and $res.OutputText) {
        $ext = if ($lower -contains '-xml') {
                   if ($opt -in @('O', 'P') -and -not ($lower -contains '-noxslt')) { 'html' } else { 'xml' }
               } elseif ($lower -contains '-csv') { 'csv' } else { 'txt' }
        $saved = Join-Path $script:Ctx.Dirs.Results ('{0}_{1}.{2}' -f $lbl, $script:Ctx.Stamp, $ext)
        Set-Content -LiteralPath $saved -Value $res.OutputText -Encoding utf8
    }

    $detail = "exit $($res.ExitCode); log $($res.LogPath)"
    if ($saved) { $detail += "; output $saved" }

    if (-not $res.Succeeded) {
        Write-IcResult -Item $item -Status Fail -Detail $detail | Out-Null
    } elseif (-not $useConsole -and $res.OutputText -match (Get-IcPattern -Name 'ToolRejectedInput')) {
        Write-IcLog 'vdmadmin returned usage text: the command line was not accepted.' -Level ERROR
        Write-IcResult -Item $item -Status Fail -Detail "rejected command line; $detail" | Out-Null
    } elseif ($state) {
        Write-IcResult -Item $item -Status Changed -Detail $detail | Out-Null
    } else {
        Write-IcResult -Item $item -Status Info -Detail $detail | Out-Null
    }
    return $res
}
