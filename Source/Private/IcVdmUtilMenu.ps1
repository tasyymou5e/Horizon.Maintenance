<#
  vdmutil sub-menus: True SSO enrollment servers, connectors and
  authenticators, and URL content redirection settings. Each collects the
  answers for one documented command and hands them to Invoke-IcVdmUtil.
  Builders throw on an invalid combination; Invoke-IcTask catches that and
  records a Fail result.
#>

function Invoke-IcVdmUtilEnrollment {
    <# List, add and remove True SSO enrollment servers. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'vdmutil: True SSO enrollment servers' -Lines @(
        ' 1  List enrollment servers                 --environment --list --enrollmentServers'
        ' 2  Show one enrollment server              --environment --list --enrollmentServer'
        ' 3  Show one server for one domain          --environment --list --enrollmentServer --domain'
        ' 4  Add an enrollment server                --environment --add     [changes state]'
        ' 5  Remove an enrollment server             --environment --remove  [destructive]'
    )
    $ops = @{ '1' = 'listAll'; '2' = 'list'; '3' = 'listDomain'; '4' = 'add'; '5' = 'remove' }
    if (-not $ops.ContainsKey($choice)) { return }
    $op = $ops[$choice]

    Invoke-IcTask -Name "VdmUtil_enrollment_$op" -Body {
        $p = @{ Operation = $op }
        if ($op -ne 'listAll') {
            $p.EnrollmentServer = Read-IcLine -Prompt 'Enrollment server FQDN' -Pattern (Get-IcPattern -Name 'Fqdn') `
                                              -PatternHelp 'Enter a fully qualified name such as es01.corp.example.com.'
        }
        if ($op -eq 'listDomain') {
            $p.Domain = Read-IcLine -Prompt 'Domain FQDN' -Pattern (Get-IcPattern -Name 'Fqdn') -PatternHelp 'Enter a DNS domain name.'
        }
        $impact = if ($op -eq 'remove') { 'Connectors that use this enrollment server stop issuing True SSO certificates through it.' } else { '' }
        Invoke-IcVdmUtil -ArgumentList @(Get-IcVdmUtilEnrollmentArgument @p) -AuthArgument $AuthArgument `
                         -Target "$($p.EnrollmentServer)" -Impact $impact | Out-Null
    }
}

function Invoke-IcVdmUtilConnector {
    <# List, create, edit and delete True SSO connectors (one per domain). #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'vdmutil: True SSO connectors' -Lines @(
        ' 1  List connectors                         --list --connector'
        ' 2  List connectors with details            --list --connector --verbose'
        ' 3  Create a connector for a domain         --create --connector  [changes state]'
        ' 4  Edit a connector                        --connector --edit   [changes state]'
        ' 5  Delete a connector                      --delete --connector [destructive]'
    )
    $ops = @{ '1' = 'list'; '2' = 'listDetailed'; '3' = 'create'; '4' = 'edit'; '5' = 'delete' }
    if (-not $ops.ContainsKey($choice)) { return }
    $op = $ops[$choice]

    Invoke-IcTask -Name "VdmUtil_connector_$op" -Body {
        if ($op -in @('list', 'listDetailed')) {
            $argList = @(Get-IcVdmUtilConnectorArgument -Operation list -Detailed:($op -eq 'listDetailed'))
            Invoke-IcVdmUtil -ArgumentList $argList -AuthArgument $AuthArgument | Out-Null
            return
        }

        $fqdn = Get-IcPattern -Name 'Fqdn'
        $p = @{
            Operation = $op
            Domain    = (Read-IcLine -Prompt 'Domain FQDN' -Pattern $fqdn -PatternHelp 'Enter a DNS domain name such as corp.example.com.')
        }
        if ($op -ne 'delete') {
            $new = $op -eq 'create'
            if (-not $new) { Write-Host '  Press Enter to leave a setting unchanged.' -ForegroundColor Gray }
            $p.Template = Read-IcLine -Prompt 'Certificate template name' -AllowEmpty:(-not $new)
            $p.PrimaryEnrollmentServer = Read-IcLine -Prompt 'Primary enrollment server FQDN' -AllowEmpty:(-not $new) `
                                                     -Pattern $fqdn -PatternHelp 'Enter a fully qualified name.'
            $p.SecondaryEnrollmentServer = Read-IcLine -Prompt 'Secondary enrollment server FQDN (Enter for none)' -AllowEmpty `
                                                       -Pattern $fqdn -PatternHelp 'Enter a fully qualified name.'
            $cas = Read-IcLine -Prompt 'Certificate authority common name(s), comma-separated' -AllowEmpty:(-not $new)
            $p.CertificateServer = @($cas -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            $p.Mode = Read-IcAdminCliChoice -Prompt 'Mode' -Allowed @('enabled', 'disabled') -Default $(if ($new) { 'enabled' } else { '' }) -AllowEmpty:(-not $new)
        }
        $impact = if ($op -eq 'delete') { 'True SSO stops for users of this domain.' } else { '' }
        Invoke-IcVdmUtil -ArgumentList @(Get-IcVdmUtilConnectorArgument @p) -AuthArgument $AuthArgument `
                         -Target $p.Domain -Impact $impact | Out-Null
    }
}

function Invoke-IcVdmUtilAuthenticator {
    <# List SAML authenticators and set their True SSO mode. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'vdmutil: True SSO authenticators' -Lines @(
        ' 1  List authenticators                     --list --authenticator'
        ' 2  List authenticators with details        --list --authenticator --verbose'
        ' 3  Show one authenticator                  --list --authenticator --name'
        ' 4  Set an authenticator''s True SSO mode    --edit --authenticator --truessoMode  [changes state]'
    )
    $ops = @{ '1' = 'list'; '2' = 'listDetailed'; '3' = 'show'; '4' = 'edit' }
    if (-not $ops.ContainsKey($choice)) { return }
    $op = $ops[$choice]

    Invoke-IcTask -Name "VdmUtil_authenticator_$op" -Body {
        if ($op -in @('list', 'listDetailed')) {
            $argList = @(Get-IcVdmUtilAuthenticatorArgument -Operation list -Detailed:($op -eq 'listDetailed'))
            Invoke-IcVdmUtil -ArgumentList $argList -AuthArgument $AuthArgument | Out-Null
            return
        }
        $p = @{ Operation = $op; Name = (Read-IcLine -Prompt 'Authenticator label, as the list shows it') }
        $impact = ''
        if ($op -eq 'edit') {
            Write-Host '  ENABLED: True SSO when the identity provider sends no password.' -ForegroundColor Gray
            Write-Host '  ALWAYS: True SSO even when a password is available. DISABLED: off.' -ForegroundColor Gray
            $p.TrueSsoMode = Read-IcAdminCliChoice -Prompt 'True SSO mode' -Allowed @('ENABLED', 'ALWAYS', 'DISABLED')
            $impact = "Sets True SSO to $($p.TrueSsoMode) for users signing in through this authenticator."
        }
        Invoke-IcVdmUtil -ArgumentList @(Get-IcVdmUtilAuthenticatorArgument @p) -AuthArgument $AuthArgument `
                         -Target $p.Name -Impact $impact | Out-Null
    }
}

function Invoke-IcVdmUtilUrlSetting {
    <# URL content redirection settings. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'vdmutil: URL content redirection' -Lines @(
        ' 1  List settings                           --listURLSetting'
        ' 2  Show one setting                        --readURLSetting'
        ' 3  Create a setting                        --createURLSetting       [changes state]'
        ' 4  Update a setting                        --updateURLSetting       [changes state]'
        ' 5  Enable a setting                        --enableURLSetting       [changes state]'
        ' 6  Disable a setting                       --disableURLSetting      [changes state]'
        ' 7  Delete a setting                        --deleteURLSetting       [destructive]'
        ' 8  Assign a user                           --addUserURLSetting      [changes state]'
        ' 9  Assign a group                          --addGroupURLSetting     [changes state]'
        '10  Unassign a user                         --removeUserURLSetting   [changes state]'
        '11  Unassign a group                        --removeGroupURLSetting  [changes state]'
    )
    $ops = @{
        '1'  = 'list'
        '2'  = 'read'
        '3'  = 'create'
        '4'  = 'update'
        '5'  = 'enable'
        '6'  = 'disable'
        '7'  = 'delete'
        '8'  = 'addUser'
        '9'  = 'addGroup'
        '10' = 'removeUser'
        '11' = 'removeGroup'
    }
    if (-not $ops.ContainsKey($choice)) { return }
    $op = $ops[$choice]

    Invoke-IcTask -Name "VdmUtil_urlsetting_$op" -Body {
        $p = @{ Operation = $op }
        if ($op -ne 'list') {
            $p.SettingName = Read-IcLine -Prompt 'Setting name (no spaces)' -Pattern '^\S+$' -PatternHelp 'Setting names contain no spaces.'
        }
        switch -Regex ($op) {
            '^(addUser|removeUser)$' { $p.UserName = Read-IcAdminCliPrincipal -Kind User }
            '^(addGroup|removeGroup)$' { $p.GroupName = Read-IcAdminCliPrincipal -Kind Group }
            '^(create|update)$' {
                $new = $op -eq 'create'
                if (-not $new) { Write-Host '  Press Enter to leave a setting unchanged.' -ForegroundColor Gray }
                $p.Scope = Read-IcAdminCliChoice -Prompt 'Redirection scope' -Allowed @('LOCAL', 'GLOBAL') `
                                                 -Default $(if ($new) { 'LOCAL' } else { '' }) -AllowEmpty:(-not $new)
                $p.Description = Read-IcLine -Prompt 'Description (Enter for none)' -AllowEmpty
                $p.UrlScheme = Read-IcLine -Prompt 'URL scheme, such as http or https (Enter for none)' -AllowEmpty `
                                           -Pattern (Get-IcPattern -Name 'UrlScheme') -PatternHelp 'Enter a scheme name such as http.'
                switch (Read-IcAdminCliChoice -Prompt 'Open matching URLs in' -Allowed @('application', 'desktop') -AllowEmpty) {
                    'application' { $p.EntitledApplication = Read-IcLine -Prompt 'Global application entitlement name' }
                    'desktop' { $p.EntitledDesktop = Read-IcLine -Prompt 'Global desktop entitlement name' }
                }
                $p.AgentUrlPattern = Read-IcLine -Prompt 'Agent URL pattern, such as *.example.com (Enter for none)' -AllowEmpty
            }
        }
        $impact = if ($op -eq 'delete') { 'Users assigned to this setting stop having URLs redirected by it.' } else { '' }
        Invoke-IcVdmUtil -ArgumentList @(Get-IcVdmUtilUrlSettingArgument @p) -AuthArgument $AuthArgument `
                         -Target "$($p.SettingName)" -Impact $impact | Out-Null
    }
}

function Show-IcVdmUtilNotes {
    <# Authentication, safety and documentation quirks for the vdmutil menu. #>
    [CmdletBinding()] param()

    $lines = @(
        ''
        '  vdmutil notes'
        '  ------------------------------------------------------------------'
        '  * Sign-in is --authAs <user> --authDomain <domain> --authPassword "*".'
        '    vdmutil asks for the password; it never passes through this toolkit.'
        '    K changes the account.'
        '  * Runs are attached to the console, so vdmutil output is not saved to'
        '    the results folder. The process log records the command and exit code.'
        '  * State changes ask for a typed phrase (DELETE, REMOVE or YES) and are'
        '    skipped under -DryRun.'
        '  * Set up True SSO in order: enrollment servers, then a connector per'
        '    domain, then the SAML authenticator mode.'
        '  * The published syntax unassigns a group from a URL setting with'
        '    --userGroup, not --groupName. If vdmutil rejects it on your build,'
        '    run "vdmutil --help" from the raw tool runner (13).'
        ''
    )
    foreach ($l in $lines) { Write-Host $l -ForegroundColor Gray }
}
