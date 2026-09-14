<#
  Every regex in patterns.psd1, checked two ways:

    1. it compiles, and
    2. it still matches the samples it was written for and still rejects the
       ones it was written to exclude.

  A pattern that stops matching is how a stopped broker goes unreported; a
  pattern that starts matching too much is how a healthy VM ends up in a
  delete list. Both belong in a test rather than in a run against production.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '_Common.ps1')
    $patterns = Get-IcData -Name 'patterns'
}

Describe 'patterns.psd1' {

    It 'is reachable through Get-IcPattern for every key' {
        foreach ($key in $patterns.Keys) {
            { Get-IcPattern -Name $key } | Should -Not -Throw
        }
    }

    It 'throws on an unknown name instead of returning null' {
        # A $null pattern makes -match return $false and -notmatch return
        # $true, which silently inverts a safety check.
        { Get-IcPattern -Name 'NoSuchPattern' } | Should -Throw '*No pattern named*'
    }

    It 'compiles every string pattern' {
        foreach ($key in $patterns.Keys) {
            $value = $patterns[$key]
            if ($value -isnot [string]) { continue }
            { [regex]::new($value) } | Should -Not -Throw -Because "$key must be a valid regex"
        }
    }
}

Describe 'Service patterns' {

    It 'ServiceName matches <Sample>' -ForEach @(
        @{ Sample = 'Omnissa Horizon Connection Server' }
        @{ Sample = 'VMware Horizon View Connection Server' }
        @{ Sample = 'VMwareVDMDS' }
        @{ Sample = 'OmnissaVDMDS' }
        @{ Sample = 'wsbroker' }
        @{ Sample = 'ws_TomcatService' }
        @{ Sample = 'Omnissa Horizon Blast Secure Gateway' }
        @{ Sample = 'VMware Horizon PCoIP Secure Gateway' }
    ) {
        $Sample | Should -Match (Get-IcPattern -Name 'ServiceName')
    }

    It 'ServiceName does not match <Sample>' -ForEach @(
        @{ Sample = 'Print Spooler' }
        @{ Sample = 'Windows Update' }
        @{ Sample = 'MSSQLSERVER' }
    ) {
        $Sample | Should -Not -Match (Get-IcPattern -Name 'ServiceName')
    }

    It 'ConnectionServerService is narrower than ServiceName' {
        $narrow = Get-IcPattern -Name 'ConnectionServerService'
        'Omnissa Horizon Connection Server' | Should -Match $narrow
        'Omnissa Horizon Agent'             | Should -Not -Match $narrow
        'VMwareVDMDS'                       | Should -Not -Match $narrow
    }
}

Describe 'Instant-clone VM name patterns' {

    It 'InternalVmName matches <Sample>' -ForEach @(
        @{ Sample = 'cp-template-a1b2c3d4' }
        @{ Sample = 'cp-replica-9f8e7d6c' }
        @{ Sample = 'cp-parent-0102030405' }
        @{ Sample = 'cp-im-1122334455' }
    ) {
        $Sample | Should -Match (Get-IcPattern -Name 'InternalVmName')
        $Sample | Should -Match (Get-IcPattern -Name 'InternalVmNameAnchored')
    }

    It 'InternalVmNameAnchored will not match a production VM whose name merely contains the prefix' {
        # An unanchored match on a desktop called "backup-cp-replica-copy"
        # would put a live desktop into a delete list.
        $anchored = Get-IcPattern -Name 'InternalVmNameAnchored'
        'backup-cp-replica-copy' | Should -Not -Match $anchored
        'W11-POOL-01-001'        | Should -Not -Match $anchored
    }
}

Describe 'Command-line safety patterns' {

    It 'AllSwitch matches <Sample>' -ForEach @(
        @{ Sample = 'delete --all' }
        @{ Sample = 'delete -all' }
        @{ Sample = 'unprotect --all' }
        @{ Sample = '--all' }
    ) {
        $Sample | Should -Match (Get-IcPattern -Name 'AllSwitch')
    }

    It 'AllSwitch does not match <Sample>' -ForEach @(
        @{ Sample = 'delete --index 3' }
        @{ Sample = 'list --output allvms.txt' }
        @{ Sample = 'delete --allocate' }
    ) {
        $Sample | Should -Not -Match (Get-IcPattern -Name 'AllSwitch')
    }

    It 'DestructiveCleanupCommand separates the state-changing verbs from list' {
        $p = Get-IcPattern -Name 'DestructiveCleanupCommand'
        'delete --index 1'    | Should -Match $p
        'unprotect --index 1' | Should -Match $p
        'list'                | Should -Not -Match $p
        'list --output x.txt' | Should -Not -Match $p
    }

    It 'DestructiveArgument catches the verbs an arbitrary utility might take' {
        $p = Get-IcPattern -Name 'DestructiveArgument'
        '--removeMachine'                      | Should -Match $p
        '-action delete'                       | Should -Match $p
        '--disableDesktop'                     | Should -Match $p
        '--findMachine --machineName W11-001'  | Should -Not -Match $p
        '--help'                               | Should -Not -Match $p
    }
}

Describe 'Output classification patterns' {

    It 'ToolRejectedInput matches a usage banner' {
        $p = Get-IcPattern -Name 'ToolRejectedInput'
        (Get-IcFixture 'horizondbchk-help.txt') | Should -Match $p
        'Unknown command: --scanmachines'       | Should -Match $p
        'Invalid option --limit'                | Should -Match $p
    }

    It 'ToolRejectedInput does not fire on a normal scan' {
        (Get-IcFixture 'dbchk-scanmachines-findings.txt') |
            Should -Not -Match (Get-IcPattern -Name 'ToolRejectedInput')
    }

    It 'AuthFailure matches the wordings each utility uses' {
        $p = Get-IcPattern -Name 'AuthFailure'
        'Authentication failed'            | Should -Match $p
        'Login denied for user'            | Should -Match $p
        'The password is invalid'          | Should -Match $p
        'Connected to vCenter'             | Should -Not -Match $p
    }

    It 'CertFailure separates a certificate problem from a login problem' {
        $p = Get-IcPattern -Name 'CertFailure'
        'SSL handshake error'                      | Should -Match $p
        'The certificate is not trusted'           | Should -Match $p
        'Authentication failed'                    | Should -Not -Match $p
    }
}

Describe 'horizondbchk output patterns' {

    It 'DbChkNoProblems matches the clean verdict' {
        (Get-IcFixture 'dbchk-scanmachines-clean.txt') |
            Should -Match (Get-IcPattern -Name 'DbChkNoProblems')
    }

    It 'DbChkNoProblems does not match a scan that found something' {
        (Get-IcFixture 'dbchk-scanmachines-findings.txt') |
            Should -Not -Match (Get-IcPattern -Name 'DbChkNoProblems')
    }

    It 'DbChkProblemLine picks out only the finding lines' {
        $p     = Get-IcPattern -Name 'DbChkProblemLine'
        $matched = (Get-IcFixture 'dbchk-scanmachines-findings.txt') -split "\r?\n" |
            Where-Object { $_ -match $p }
        $lines = @($matched)

        $lines.Count | Should -BeGreaterThan 0
        ($lines -join ' ') | Should -Match 'W11-POOL-01-003'
        ($lines -join ' ') | Should -Match 'W11-POOL-01-004'
        ($lines -join ' ') | Should -Match 'W11-POOL-02-014'
        ($lines -join ' ') | Should -Not -Match 'W11-POOL-01-001'
    }
}

Describe 'horizondbchk 8.18.0 and IcMaint message wordings' {

    It 'ToolRejectedInput matches <Sample>' -ForEach @(
        @{ Sample = '** ERROR: Unknown option: --noErrorCheck **' }
        @{ Sample = '** ERROR: Missing option: --desktopName **' }
        @{ Sample = '** ERROR: Unknown command: --cleanPool **' }
        @{ Sample = 'Missing required options: vc, uid, hostName, maintenance' }
    ) {
        $Sample | Should -Match (Get-IcPattern -Name 'ToolRejectedInput')
    }

    It 'DbChkNoProblems matches the 8.18.0 clean summary only' {
        $p = Get-IcPattern -Name 'DbChkNoProblems'
        'Found 0 machine(s) with errors in 3 desktop pool(s)' | Should -Match $p
        'Found 2 machine(s) with errors in 1 desktop pool(s)' | Should -Not -Match $p
        'Found 10 machine(s) with errors in 1 desktop pool(s)' | Should -Not -Match $p
    }

    It 'IcNoConsole matches the Java console failure' {
        'Exception: console required to read passwords' | Should -Match (Get-IcPattern -Name 'IcNoConsole')
    }

    It 'ParentVmName matches only parent VMs' {
        $p = Get-IcPattern -Name 'ParentVmName'
        'cp-parent-1234'  | Should -Match $p
        'cp-replica-1234' | Should -Not -Match $p
        'my-cp-parent-1'  | Should -Not -Match $p
    }
}

Describe 'Operator input patterns' {

    It 'IpV4Address and EsxiHostName tell an IP from a host name' {
        $ip = Get-IcPattern -Name 'IpV4Address'
        '10.1.2.3'          | Should -Match $ip
        'esx01.example.lab' | Should -Not -Match $ip
        'esx01.example.lab' | Should -Match (Get-IcPattern -Name 'EsxiHostName')
        'https://esx01'     | Should -Not -Match (Get-IcPattern -Name 'EsxiHostName')
    }

    It 'DomainUser accepts DOMAIN\user only' {
        $p = Get-IcPattern -Name 'DomainUser'
        'CORP\jdoe'      | Should -Match $p
        'jdoe@corp.com'  | Should -Not -Match $p
        'jdoe'           | Should -Not -Match $p
        'CORP\j doe'     | Should -Not -Match $p
    }

    It 'DomainUserOrUpn accepts both forms' {
        $p = Get-IcPattern -Name 'DomainUserOrUpn'
        'CORP\jdoe'     | Should -Match $p
        'jdoe@corp.com' | Should -Match $p
        'jdoe'          | Should -Not -Match $p
    }

    It 'NetBiosName, VdmAdminDate, KioskClientId, UncPath and VersionNumber' {
        'CORP'                   | Should -Match (Get-IcPattern -Name 'NetBiosName')
        'corp.example.com'       | Should -Not -Match (Get-IcPattern -Name 'NetBiosName')
        '2026-09-01-00:00:00'    | Should -Match (Get-IcPattern -Name 'VdmAdminDate')
        '2026-09-01'             | Should -Not -Match (Get-IcPattern -Name 'VdmAdminDate')
        '3C:4A:92:11:22:33'      | Should -Match (Get-IcPattern -Name 'KioskClientId')
        'custom-kiosk01'         | Should -Match (Get-IcPattern -Name 'KioskClientId')
        '\\fs01\horizon\events'  | Should -Match (Get-IcPattern -Name 'UncPath')
        'C:\events'              | Should -Not -Match (Get-IcPattern -Name 'UncPath')
        '2603'                   | Should -Match (Get-IcPattern -Name 'VersionNumber')
        '8.0.3'                  | Should -Match (Get-IcPattern -Name 'VersionNumber')
        'latest'                 | Should -Not -Match (Get-IcPattern -Name 'VersionNumber')
    }

    It 'BareUserName, DomainName and Fqdn take the lmvutil / vdmutil forms' {
        $bare = Get-IcPattern -Name 'BareUserName'
        'admin'            | Should -Match $bare
        'CORP\admin'       | Should -Not -Match $bare
        'admin@corp.com'   | Should -Not -Match $bare
        'CORP'             | Should -Match (Get-IcPattern -Name 'DomainName')
        'corp.example.com' | Should -Match (Get-IcPattern -Name 'DomainName')
        'corp example'     | Should -Not -Match (Get-IcPattern -Name 'DomainName')
        'es01.corp.local'  | Should -Match (Get-IcPattern -Name 'Fqdn')
        'es01'             | Should -Not -Match (Get-IcPattern -Name 'Fqdn')
        'CORP\VDI Users'   | Should -Match (Get-IcPattern -Name 'DomainPrincipal')
        'CORP\jdoe'        | Should -Match (Get-IcPattern -Name 'DomainPrincipal')
        'CORP\jdoe '       | Should -Not -Match (Get-IcPattern -Name 'DomainPrincipal')
        'VDI Users'        | Should -Not -Match (Get-IcPattern -Name 'DomainPrincipal')
    }

    It 'CpaObjectName, PoolId and UrlScheme' {
        'Windows 11 Desktop' | Should -Match (Get-IcPattern -Name 'CpaObjectName')
        (' padded')          | Should -Not -Match (Get-IcPattern -Name 'CpaObjectName')
        ('x' * 65)           | Should -Not -Match (Get-IcPattern -Name 'CpaObjectName')
        'W11-Pool_01'        | Should -Match (Get-IcPattern -Name 'PoolId')
        'W11 Pool'           | Should -Not -Match (Get-IcPattern -Name 'PoolId')
        'https'              | Should -Match (Get-IcPattern -Name 'UrlScheme')
        'http://'            | Should -Not -Match (Get-IcPattern -Name 'UrlScheme')
    }

    It 'AdvisorReportName matches the pre-check report names' {
        $p = Get-IcPattern -Name 'AdvisorReportName'
        'Horizon_PreCheck_Report_20260913.html' | Should -Match $p
        'server-Precheck_Report.txt'            | Should -Match $p
        'HorizonAdvisor.log'                    | Should -Not -Match $p
    }
}

Describe 'Machine state patterns' {

    It 'ProblemMachineState flags <Sample>' -ForEach @(
        @{ Sample = 'ERROR' }
        @{ Sample = 'AGENT_UNREACHABLE' }
        @{ Sample = 'AGENT_ERR_STARTUP_IN_PROGRESS' }
        @{ Sample = 'DELETING' }
        @{ Sample = 'UNKNOWN' }
        @{ Sample = 'PROVISIONING_ERROR' }
        @{ Sample = 'ALREADY_USED' }
    ) {
        $Sample | Should -Match (Get-IcPattern -Name 'ProblemMachineState')
    }

    It 'ProblemMachineState leaves <Sample> alone' -ForEach @(
        @{ Sample = 'AVAILABLE' }
        @{ Sample = 'CONNECTED' }
        @{ Sample = 'DISCONNECTED' }
    ) {
        $Sample | Should -Not -Match (Get-IcPattern -Name 'ProblemMachineState')
    }

    It 'includes DELETING, because --scanMachines will not clear it' {
        # Documented behaviour of horizondbchk: machines in "Deleting" state
        # are skipped, so they have to be reported for a human to deal with.
        'DELETING' | Should -Match (Get-IcPattern -Name 'ProblemMachineState')
        'DELETING' | Should -Match (Get-IcPattern -Name 'DeletingState')
    }

    It 'HealthyState and HealthyVcState agree about OK and differ about connected' {
        'OK'        | Should -Match (Get-IcPattern -Name 'HealthyState')
        'OK'        | Should -Match (Get-IcPattern -Name 'HealthyVcState')
        'CONNECTED' | Should -Match (Get-IcPattern -Name 'HealthyVcState')
    }
}

Describe 'API version list' {

    It 'is an ordered list of version segments' {
        $versions = @(Get-IcPattern -Name 'ApiVersions')
        $versions.Count | Should -BeGreaterThan 1
        $versions[0]    | Should -Be 'v1'
        foreach ($v in $versions) { $v | Should -Match '^v[0-9]+$' }
    }

    It 'is in ascending order, because the client returns on the first version that answers' {
        $numbers = @(Get-IcPattern -Name 'ApiVersions') | ForEach-Object { [int]($_ -replace '^v', '') }
        $numbers | Should -Be (@($numbers) | Sort-Object)
    }
}

Describe 'ADAM naming-context pattern' {

    It 'picks the VDI partition out of a RootDSE namingContexts list' {
        $p = Get-IcPattern -Name 'VdiNamingContext'
        $contexts = @(
            'CN=Configuration,CN={E4BBCFA8-9C0D-4E86-9C13-3E6C4E1D3E9B}'
            'CN=Schema,CN=Configuration,CN={E4BBCFA8-9C0D-4E86-9C13-3E6C4E1D3E9B}'
            'DC=vdi,DC=vmware,DC=int'
        )
        $match = @($contexts | Where-Object { $_ -match $p })
        $match.Count | Should -Be 1
        $match[0]    | Should -Be 'DC=vdi,DC=vmware,DC=int'
    }

    It 'matches the partition name used from Horizon 2503, <Name>' -ForEach @(
        @{ Name = 'DC=vdi,DC=horizon,DC=internal' }
        @{ Name = 'dc=vdi,dc=horizon,dc=internal' }
        @{ Name = 'dc=vdi,dc=vmware,dc=int' }
    ) {
        $Name | Should -Match (Get-IcPattern -Name 'VdiNamingContext')
    }

    It 'does not match the Cloud Pod global partition or the schema, <Name>' -ForEach @(
        @{ Name = 'DC=vdiglobal,DC=vmware,DC=int' }
        @{ Name = 'DC=vdiglobal,DC=horizon,DC=internal' }
        @{ Name = 'CN=Schema,CN=Configuration,CN={E4BBCFA8-9C0D-4E86-9C13-3E6C4E1D3E9B}' }
        @{ Name = 'OU=Servers,DC=vdi,DC=vmware,DC=int' }
    ) {
        $Name | Should -Not -Match (Get-IcPattern -Name 'VdiNamingContext')
    }
}
