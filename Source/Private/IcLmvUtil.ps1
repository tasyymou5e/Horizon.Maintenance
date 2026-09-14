<#
  lmvutil.cmd (Cloud Pod Architecture): argument builders for the documented
  command options, the read-only / state-changing classification, and the
  runner. Builders throw on an invalid combination, so nothing half-built is
  ever sent.

  --join is never built. It takes the remote Connection Server's password as
  an argument, which would put it in the process list and the logs.
#>

function Test-IcLmvUtilStateChange {
    <# True unless the command only lists or shows. Anything unrecognised counts as a change. #>
    [OutputType([bool])]
    [CmdletBinding()]
    param([string[]]$ArgumentList = @())

    $readOnly = @(
        'help'
        'listPods'
        'listSites'
        'listGlobalEntitlements'
        'listGlobalApplicationEntitlements'
        'listAssociatedPools'
        'listEntitlements'
        'listUserAssignments'
        'showUserHomeSites'
        'showGroupHomeSites'
        'resolveUserHomeSite'
    )
    $cmd = Get-IcAdminCliCommandName -ArgumentList $ArgumentList
    if (-not $cmd) { return $true }
    return ($cmd -notin $readOnly)
}

function Get-IcLmvUtilConfirmPhrase {
    <# The typed phrase for a state change; the ones that break a federation get their own. #>
    [OutputType([string])]
    [CmdletBinding()]
    param([string[]]$ArgumentList = @())

    switch (Get-IcAdminCliCommandName -ArgumentList $ArgumentList) {
        'uninitialize' { return 'UNINITIALIZE' }
        'unjoin' { return 'UNJOIN' }
        'ejectPod' { return 'EJECT' }
        'deleteSite' { return 'DELETE' }
        'deleteGlobalEntitlement' { return 'DELETE' }
        'deleteGlobalApplicationEntitlement' { return 'DELETE' }
        'activatePendingCertificate' { return 'ACTIVATE' }
    }
    return 'YES'
}

function Get-IcLmvUtilFederationArgument {
    <#
      --initialize, --uninitialize, --unjoin, --ejectPod --pod and --updatePod.
      --join is deliberately not offered (see the file header).
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('initialize', 'uninitialize', 'unjoin', 'ejectPod', 'updatePod')]
        [string]$Operation,
        [string]$PodName,
        [string]$NewPodName,
        [string]$Description
    )

    switch ($Operation) {
        'ejectPod' {
            Assert-IcCpaName -Value $PodName -What 'The pod name'
            return @('--ejectPod', '--pod', $PodName)
        }
        'updatePod' {
            Assert-IcCpaName -Value $PodName -What 'The pod name'
            if (-not $NewPodName -and -not $Description) { throw '--updatePod needs a new pod name, a description, or both.' }
            $list = @('--updatePod', '--podName', $PodName)
            if ($NewPodName) {
                Assert-IcCpaName -Value $NewPodName -What 'The new pod name'
                $list += @('--newPodName', $NewPodName)
            }
            if ($Description) {
                Assert-IcCpaDescription -Value $Description
                $list += @('--description', $Description)
            }
            return $list
        }
        default { return @('--' + $Operation.ToLowerInvariant()) }
    }
}

function Get-IcLmvUtilSiteArgument {
    <# --createSite, --editSite, --deleteSite and --assignPodToSite. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('createSite', 'editSite', 'deleteSite', 'assignPodToSite')]
        [string]$Operation,
        [Parameter(Mandatory)][string]$SiteName,
        [string]$NewSiteName,
        [string]$Description,
        [string]$PodName
    )

    Assert-IcCpaName -Value $SiteName -What 'The site name'
    if ($Description) { Assert-IcCpaDescription -Value $Description }

    switch ($Operation) {
        'createSite' {
            $list = @('--createSite', '--siteName', $SiteName)
            if ($Description) { $list += @('--description', $Description) }
            return $list
        }
        'editSite' {
            if (-not $NewSiteName -and -not $Description) { throw '--editSite needs a new site name, a description, or both.' }
            $list = @('--editSite', '--siteName', $SiteName)
            if ($NewSiteName) {
                Assert-IcCpaName -Value $NewSiteName -What 'The new site name'
                $list += @('--newSiteName', $NewSiteName)
            }
            if ($Description) { $list += @('--description', $Description) }
            return $list
        }
        # The published syntax spells this one --sitename, all lower case.
        'deleteSite' { return @('--deleteSite', '--sitename', $SiteName) }
        'assignPodToSite' {
            Assert-IcCpaName -Value $PodName -What 'The pod name'
            return @('--assignPodToSite', '--podName', $PodName, '--siteName', $SiteName)
        }
    }
}

function Get-IcLmvUtilEntitlementArgument {
    <#
      Create, update or delete a global desktop or application entitlement.
      Covers the common options. The rest (tags, category folders, client
      restrictions, backup entitlements...) are listed by
      "lmvutil --createGlobalEntitlement --help".
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('create', 'update', 'delete')][string]$Operation,
        [Parameter(Mandatory)][ValidateSet('Desktop', 'Application')][string]$Type,
        [Parameter(Mandatory)][string]$EntitlementName,
        [string]$Scope,
        [string]$DesktopKind,
        [string]$AliasName,
        [switch]$DisableAliasName,
        [string]$Description,
        [switch]$Disabled,
        [switch]$Enabled,
        [switch]$FromHome,
        [switch]$RequireHomeSite,
        [switch]$MultipleSessionAutoClean,
        [string]$DefaultProtocol,
        [switch]$PreLaunch
    )

    $isApp = $Type -eq 'Application'
    $noun  = if ($isApp) { 'GlobalApplicationEntitlement' } else { 'GlobalEntitlement' }
    Assert-IcCpaName -Value $EntitlementName -What 'The global entitlement name'
    if ($Operation -eq 'delete') { return @("--delete$noun", '--entitlementName', $EntitlementName) }

    if ($Scope -and $Scope -notin @('ANY', 'SITE', 'LOCAL')) { throw "--scope is ANY, SITE or LOCAL, not '$Scope'." }
    if ($Operation -eq 'create' -and -not $Scope) { throw 'A new global entitlement needs a scope: ANY, SITE or LOCAL.' }

    if ($DesktopKind) {
        if ($DesktopKind -notin @('Dedicated', 'Floating')) { throw "A global desktop entitlement is Dedicated or Floating, not '$DesktopKind'." }
        if ($isApp -or $Operation -ne 'create') { throw 'Dedicated or floating is chosen only when a global desktop entitlement is created.' }
    } elseif ($Operation -eq 'create' -and -not $isApp) {
        throw 'A new global desktop entitlement must be dedicated or floating (--isDedicated or --isFloating).'
    }

    if ($AliasName -and $DisableAliasName) { throw '--aliasName and --disableAliasName cannot be used together.' }
    if ($Description) { Assert-IcCpaDescription -Value $Description }
    if ($Disabled -and $Enabled) { throw '--disabled and --enabled cannot be used together.' }
    if ($Enabled -and $Operation -eq 'create') { throw '--enabled applies only to an update; a new entitlement is enabled unless --disabled is given.' }
    if ($RequireHomeSite -and $Operation -eq 'create' -and -not $FromHome) { throw '--requireHomeSite applies only together with --fromHome.' }
    if ($DefaultProtocol) {
        if ($DefaultProtocol -notin @('BLAST', 'PCOIP', 'RDP')) { throw "--defaultProtocol is BLAST, PCOIP or RDP, not '$DefaultProtocol'." }
        if ($isApp -and $DefaultProtocol -eq 'RDP') { throw 'Global application entitlements take PCOIP or BLAST, not RDP.' }
    }
    if ($PreLaunch -and -not $isApp) { throw '--preLaunch applies only to global application entitlements.' }

    $verb = if ($Operation -eq 'create') { 'create' } else { 'update' }
    $list = @("--$verb$noun", '--entitlementName', $EntitlementName)
    if ($AliasName) { $list += @('--aliasName', $AliasName) }
    if ($DisableAliasName) { $list += '--disableAliasName' }
    if ($Scope) { $list += @('--scope', $Scope.ToUpperInvariant()) }
    if ($DesktopKind) { $list += $(if ($DesktopKind -eq 'Dedicated') { '--isDedicated' } else { '--isFloating' }) }
    if ($Description) { $list += @('--description', $Description) }
    if ($Disabled) { $list += '--disabled' }
    if ($Enabled) { $list += '--enabled' }
    if ($FromHome) { $list += '--fromHome' }
    if ($MultipleSessionAutoClean) { $list += '--multipleSessionAutoClean' }
    if ($RequireHomeSite) { $list += '--requireHomeSite' }
    if ($DefaultProtocol) { $list += @('--defaultProtocol', $DefaultProtocol.ToUpperInvariant()) }
    if ($PreLaunch) { $list += '--preLaunch' }

    if ($Operation -eq 'update' -and $list.Count -eq 3) { throw 'Nothing to change: give at least one option to update.' }
    return $list
}

function Get-IcLmvUtilPoolArgument {
    <# --addPoolAssociation, --removePoolAssociation and --listAssociatedPools. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('add', 'remove', 'list')][string]$Operation,
        [Parameter(Mandatory)][string]$EntitlementName,
        [string]$PoolId
    )

    Assert-IcCpaName -Value $EntitlementName -What 'The global entitlement name'
    if ($Operation -eq 'list') { return @('--listAssociatedPools', '--entitlementName', $EntitlementName) }

    if ($PoolId -notmatch (Get-IcPattern -Name 'PoolId')) {
        throw "--poolId takes the pool's ID (letters, digits, - and _), not its display name: '$PoolId'"
    }
    $verb = if ($Operation -eq 'add') { '--addPoolAssociation' } else { '--removePoolAssociation' }
    return @($verb, '--entitlementName', $EntitlementName, '--poolId', $PoolId)
}

function Get-IcLmvUtilMemberArgument {
    <# --addUserEntitlement, --addGroupEntitlement, --removeUserEntitlement, --removeGroupEntitlement. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('add', 'remove')][string]$Operation,
        [Parameter(Mandatory)][ValidateSet('User', 'Group')][string]$Kind,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$EntitlementName
    )

    $isUser = $Kind -eq 'User'
    Assert-IcDomainPrincipal -Value $Name -What $(if ($isUser) { 'The user' } else { 'The group' })
    Assert-IcCpaName -Value $EntitlementName -What 'The global entitlement name'

    $verb = if ($Operation -eq 'add') { 'add' } else { 'remove' }
    $noun = if ($isUser) { 'UserEntitlement' } else { 'GroupEntitlement' }
    $flag = if ($isUser) { '--userName' } else { '--groupName' }
    return @("--$verb$noun", $flag, $Name, '--entitlementName', $EntitlementName)
}

function Get-IcLmvUtilHomeSiteArgument {
    <#
      --createUserHomeSite / --createGroupHomeSite, --deleteUserHomeSite /
      --deleteGroupHomeSite, --showUserHomeSites / --showGroupHomeSites and
      --resolveUserHomeSite. An entitlement name makes it a per-entitlement
      home site.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('create', 'delete', 'show', 'resolve')][string]$Operation,
        [Parameter(Mandatory)][ValidateSet('User', 'Group')][string]$Kind,
        [Parameter(Mandatory)][string]$Name,
        [string]$SiteName,
        [string]$EntitlementName
    )

    $isUser = $Kind -eq 'User'
    $k      = if ($isUser) { 'User' } else { 'Group' }
    $flag   = if ($isUser) { '--userName' } else { '--groupName' }
    Assert-IcDomainPrincipal -Value $Name -What $(if ($isUser) { 'The user' } else { 'The group' })
    if ($EntitlementName) { Assert-IcCpaName -Value $EntitlementName -What 'The global entitlement name' }

    switch ($Operation) {
        'create' {
            Assert-IcCpaName -Value $SiteName -What 'The site name'
            $list = @("--create$($k)HomeSite", $flag, $Name, '--siteName', $SiteName)
        }
        'delete' { $list = @("--delete$($k)HomeSite", $flag, $Name) }
        'show' { $list = @("--show$($k)HomeSites", $flag, $Name) }
        'resolve' {
            if (-not $isUser) { throw 'Only a user''s home site can be resolved; there is no group form.' }
            if (-not $EntitlementName) { throw '--resolveUserHomeSite needs the global entitlement name.' }
            return @('--resolveUserHomeSite', '--entitlementName', $EntitlementName, '--userName', $Name)
        }
    }
    if ($EntitlementName) { $list += @('--entitlementName', $EntitlementName) }
    return $list
}

function Get-IcLmvUtilListArgument {
    <#
      The listing commands. --listEntitlements and --listUserAssignments take
      exactly one filter each.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('pods', 'sites', 'globalEntitlements', 'globalApplicationEntitlements', 'entitlements', 'userAssignments')]
        [string]$Operation,
        [string]$UserName,
        [string]$GroupName,
        [string]$EntitlementName,
        [string]$PodName,
        [string]$SiteName
    )

    switch ($Operation) {
        'pods' { return @('--listPods') }
        'sites' { return @('--listSites') }
        'globalEntitlements' { return @('--listGlobalEntitlements') }
        'globalApplicationEntitlements' { return @('--listGlobalApplicationEntitlements') }
    }

    $filters = [ordered]@{
        '--userName'        = $UserName
        '--groupName'       = $GroupName
        '--entitlementName' = $EntitlementName
        '--podName'         = $PodName
        '--siteName'        = $SiteName
    }
    if ($Operation -eq 'entitlements') {
        $cmd     = '--listEntitlements'
        $allowed = @('--userName', '--groupName', '--entitlementName')
    } else {
        $cmd     = '--listUserAssignments'
        $allowed = @('--userName', '--entitlementName', '--podName', '--siteName')
    }
    $given = @($filters.Keys | Where-Object { $filters[$_] })
    if ($given.Count -ne 1 -or $given[0] -notin $allowed) {
        throw "$cmd takes exactly one of $($allowed -join ', ')."
    }

    $flag  = $given[0]
    $value = $filters[$flag]
    if ($flag -in @('--userName', '--groupName')) { Assert-IcDomainPrincipal -Value $value -What 'The user or group' }
    else { Assert-IcCpaName -Value $value -What 'The name' }
    return @($cmd, $flag, $value)
}

function Get-IcLmvUtilCertificateArgument {
    <# --createPendingCertificate and --activatePendingCertificate. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('createPending', 'activatePending')][string]$Operation)

    if ($Operation -eq 'createPending') { return @('--createPendingCertificate') }
    return @('--activatePendingCertificate')
}

function Invoke-IcLmvUtil {
    <# Classify an lmvutil command, pick its confirmation phrase, and run it through the shared runner. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [Parameter(Mandatory)][string[]]$AuthArgument,
        [string]$Target,
        [string]$Impact = ''
    )

    $cmd = Get-IcAdminCliCommandName -ArgumentList $ArgumentList
    $params = @{
        Tool         = 'lmvutil.cmd'
        ArgumentList = $ArgumentList
        AuthArgument = $AuthArgument
        StateChange  = [bool](Test-IcLmvUtilStateChange -ArgumentList $ArgumentList)
        Label        = ('lmvutil_' + $cmd.ToLowerInvariant())
        Target       = $Target
        Impact       = $Impact
        Phrase       = (Get-IcLmvUtilConfirmPhrase -ArgumentList $ArgumentList)
    }
    return (Invoke-IcAdminCli @params)
}
