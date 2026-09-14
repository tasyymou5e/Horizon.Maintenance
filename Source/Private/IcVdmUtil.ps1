<#
  vdmutil.cmd: True SSO (enrollment servers, connectors, SAML authenticators)
  and URL content redirection settings. Argument builders, the read-only /
  state-changing classification, and the runner. Builders throw on an
  invalid combination, so nothing half-built is ever sent.
#>

function Test-IcVdmUtilStateChange {
    <#
      False for --listURLSetting, --readURLSetting, --help and the --truesso
      --list forms. Everything else, including anything unrecognised, counts
      as a change.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param([string[]]$ArgumentList = @())

    $tokens = @($ArgumentList)
    $cmd = Get-IcAdminCliCommandName -ArgumentList $tokens
    if (-not $cmd) { return $true }
    if ($cmd -in @('help', 'listURLSetting', 'readURLSetting')) { return $false }
    if ($cmd -eq 'truesso') {
        $changing = @('--add', '--remove', '--edit', '--delete', '--create')
        if (@($tokens | Where-Object { $_ -in $changing }).Count -gt 0) { return $true }
        return -not ($tokens -contains '--list' -or $tokens -contains '--help')
    }
    return $true
}

function Get-IcVdmUtilConfirmPhrase {
    <# DELETE for a connector or URL setting, REMOVE for an enrollment server, YES otherwise. #>
    [OutputType([string])]
    [CmdletBinding()]
    param([string[]]$ArgumentList = @())

    $tokens = @($ArgumentList)
    $cmd = Get-IcAdminCliCommandName -ArgumentList $tokens
    if ($cmd -eq 'deleteURLSetting') { return 'DELETE' }
    if ($cmd -eq 'truesso') {
        if ($tokens -contains '--delete') { return 'DELETE' }
        if ($tokens -contains '--remove') { return 'REMOVE' }
    }
    return 'YES'
}

function Get-IcVdmUtilEnrollmentArgument {
    <# --truesso --environment: list, add and remove enrollment servers. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('listAll', 'list', 'listDomain', 'add', 'remove')][string]$Operation,
        [string]$EnrollmentServer,
        [string]$Domain
    )

    $base = @('--truesso', '--environment')
    if ($Operation -eq 'listAll') { return $base + @('--list', '--enrollmentServers') }

    Assert-IcFqdn -Value $EnrollmentServer -What 'The enrollment server'
    switch ($Operation) {
        'list' { return $base + @('--list', '--enrollmentServer', $EnrollmentServer) }
        'listDomain' {
            Assert-IcFqdn -Value $Domain -What 'The domain'
            return $base + @('--list', '--enrollmentServer', $EnrollmentServer, '--domain', $Domain)
        }
        'add' { return $base + @('--add', '--enrollmentServer', $EnrollmentServer) }
        'remove' { return $base + @('--remove', '--enrollmentServer', $EnrollmentServer) }
    }
}

function Get-IcVdmUtilConnectorArgument {
    <#
      --truesso connectors: list, create, edit and delete. The create form is
      the one in "Configure Horizon Connection Server for True SSO"; the
      connector command table leaves it out.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('list', 'create', 'edit', 'delete')][string]$Operation,
        [string]$Domain,
        [string]$Template,
        [string]$Mode,
        [string]$PrimaryEnrollmentServer,
        [string]$SecondaryEnrollmentServer,
        [string[]]$CertificateServer = @(),
        [switch]$Detailed
    )

    if ($Operation -eq 'list') {
        $list = @('--truesso', '--list', '--connector')
        if ($Detailed) { $list += '--verbose' }
        return $list
    }

    Assert-IcFqdn -Value $Domain -What 'The connector domain'
    if ($Operation -eq 'delete') { return @('--truesso', '--delete', '--connector', '--domain', $Domain) }

    if ($Mode -and $Mode -notin @('enabled', 'disabled')) { throw "--mode is enabled or disabled, not '$Mode'." }
    if ($PrimaryEnrollmentServer) { Assert-IcFqdn -Value $PrimaryEnrollmentServer -What 'The primary enrollment server' }
    if ($SecondaryEnrollmentServer) { Assert-IcFqdn -Value $SecondaryEnrollmentServer -What 'The secondary enrollment server' }
    $cas = @($CertificateServer | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    foreach ($ca in $cas) {
        if ($ca -match ',') { throw "A certificate authority name cannot contain a comma: '$ca'" }
    }

    if ($Operation -eq 'create') {
        if (-not $Template) { throw 'A new connector needs the certificate template name (--template).' }
        if (-not $PrimaryEnrollmentServer) { throw 'A new connector needs a primary enrollment server (--primaryEnrollmentServer).' }
        if ($cas.Count -eq 0) { throw 'A new connector needs at least one certificate authority common name (--certificateServer).' }
        if (-not $Mode) { throw 'A new connector needs --mode enabled or disabled.' }
        $list = @('--truesso', '--create', '--connector', '--domain', $Domain, '--template', $Template,
                  '--primaryEnrollmentServer', $PrimaryEnrollmentServer)
        if ($SecondaryEnrollmentServer) { $list += @('--secondaryEnrollmentServer', $SecondaryEnrollmentServer) }
        $list += @('--certificateServer', ($cas -join ','), '--mode', $Mode.ToLowerInvariant())
        return $list
    }

    $list = @('--truesso', '--connector', '--domain', $Domain, '--edit')
    if ($Template) { $list += @('--template', $Template) }
    if ($Mode) { $list += @('--mode', $Mode.ToLowerInvariant()) }
    if ($PrimaryEnrollmentServer) { $list += @('--primaryEnrollmentServer', $PrimaryEnrollmentServer) }
    if ($SecondaryEnrollmentServer) { $list += @('--secondaryEnrollmentServer', $SecondaryEnrollmentServer) }
    if ($cas.Count -gt 0) { $list += @('--certificateServer', ($cas -join ',')) }
    if ($list.Count -eq 5) { throw 'Nothing to change: give at least one connector setting to edit.' }
    return $list
}

function Get-IcVdmUtilAuthenticatorArgument {
    <# --truesso SAML authenticators: list, show one, set the True SSO mode. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('list', 'show', 'edit')][string]$Operation,
        [string]$Name,
        [string]$TrueSsoMode,
        [switch]$Detailed
    )

    if ($Operation -eq 'list') {
        $list = @('--truesso', '--list', '--authenticator')
        if ($Detailed) { $list += '--verbose' }
        return $list
    }

    if (-not $Name -or -not $Name.Trim()) { throw 'Give the authenticator''s label, as the list shows it (--name).' }
    if ($Operation -eq 'show') { return @('--truesso', '--list', '--authenticator', '--name', $Name) }

    if ($TrueSsoMode -notin @('ENABLED', 'ALWAYS', 'DISABLED')) { throw "--truessoMode is ENABLED, ALWAYS or DISABLED, not '$TrueSsoMode'." }
    return @('--truesso', '--edit', '--authenticator', '--name', $Name, '--truessoMode', $TrueSsoMode.ToUpperInvariant())
}

function Get-IcVdmUtilUrlSettingArgument {
    <# URL content redirection settings: every --*URLSetting command. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('list', 'read', 'create', 'update', 'delete', 'enable', 'disable', 'addUser', 'addGroup', 'removeUser', 'removeGroup')]
        [string]$Operation,
        [string]$SettingName,
        [string]$Scope,
        [string]$Description,
        [string]$UrlScheme,
        [string]$EntitledApplication,
        [string]$EntitledDesktop,
        [string]$AgentUrlPattern,
        [string]$UserName,
        [string]$GroupName
    )

    if ($Operation -eq 'list') { return @('--listURLSetting') }
    if (-not $SettingName -or $SettingName -match '\s') { throw "--urlSettingName takes the setting's name, without spaces: '$SettingName'" }
    $name = @('--urlSettingName', $SettingName)

    switch ($Operation) {
        'read' { return @('--readURLSetting') + $name }
        'delete' { return @('--deleteURLSetting') + $name }
        'enable' { return @('--enableURLSetting') + $name }
        'disable' { return @('--disableURLSetting') + $name }
        'addUser' {
            Assert-IcDomainPrincipal -Value $UserName -What 'The user'
            return @('--addUserURLSetting') + $name + @('--userName', $UserName)
        }
        'addGroup' {
            Assert-IcDomainPrincipal -Value $GroupName -What 'The group'
            return @('--addGroupURLSetting') + $name + @('--groupName', $GroupName)
        }
        'removeUser' {
            Assert-IcDomainPrincipal -Value $UserName -What 'The user'
            return @('--removeUserURLSetting') + $name + @('--userName', $UserName)
        }
        # The published syntax takes --userGroup here, where the add form takes --groupName.
        'removeGroup' {
            Assert-IcDomainPrincipal -Value $GroupName -What 'The group'
            return @('--removeGroupURLSetting') + $name + @('--userGroup', $GroupName)
        }
    }

    if ($Scope -and $Scope -notin @('LOCAL', 'GLOBAL')) { throw "--urlRedirectionScope is LOCAL or GLOBAL, not '$Scope'." }
    if ($Operation -eq 'create' -and -not $Scope) { throw 'A new URL content redirection setting needs --urlRedirectionScope LOCAL or GLOBAL.' }
    if ($EntitledApplication -and $EntitledDesktop) { throw '--entitledApplication and --entitledDesktop cannot be used together.' }
    if ($Description) { Assert-IcCpaDescription -Value $Description }
    if ($UrlScheme -and $UrlScheme -notmatch (Get-IcPattern -Name 'UrlScheme')) {
        throw "--urlScheme takes a scheme name such as http, https, mailto or callto: '$UrlScheme'"
    }

    $verb = if ($Operation -eq 'create') { '--createURLSetting' } else { '--updateURLSetting' }
    $list = @($verb) + $name
    if ($Scope) { $list += @('--urlRedirectionScope', $Scope.ToUpperInvariant()) }
    if ($Description) { $list += @('--description', $Description) }
    if ($UrlScheme) { $list += @('--urlScheme', $UrlScheme.ToLowerInvariant()) }
    if ($EntitledApplication) { $list += @('--entitledApplication', $EntitledApplication) }
    if ($EntitledDesktop) { $list += @('--entitledDesktop', $EntitledDesktop) }
    if ($AgentUrlPattern) { $list += @('--agentURLPattern', $AgentUrlPattern) }
    if ($Operation -eq 'update' -and $list.Count -eq 3) { throw 'Nothing to change: give at least one option to update.' }
    return $list
}

function Invoke-IcVdmUtil {
    <# Classify a vdmutil command, pick its confirmation phrase, and run it through the shared runner. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [Parameter(Mandatory)][string[]]$AuthArgument,
        [string]$Target,
        [string]$Impact = ''
    )

    $words = @($ArgumentList | Where-Object { $_ -match '^--[A-Za-z]+$' -and $_ -ne '--verbose' } | Select-Object -First 3)
    $params = @{
        Tool         = 'vdmutil.cmd'
        ArgumentList = $ArgumentList
        AuthArgument = $AuthArgument
        StateChange  = [bool](Test-IcVdmUtilStateChange -ArgumentList $ArgumentList)
        Label        = ('vdmutil_' + ((@($words | ForEach-Object { $_.Substring(2) }) -join '_').ToLowerInvariant()))
        Target       = $Target
        Impact       = $Impact
        Phrase       = (Get-IcVdmUtilConfirmPhrase -ArgumentList $ArgumentList)
    }
    return (Invoke-IcAdminCli @params)
}
