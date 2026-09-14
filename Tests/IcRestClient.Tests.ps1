<#
  The Horizon REST client, against a mocked transport.

  Three things here are worth a test rather than a run against production:
  the API-version fallback (endpoint versions move between Horizon releases,
  so a hard-coded v1 breaks on upgrade), HAS_MORE_RECORDS paging (a missed
  page silently shortens an inventory report), and the fact that the bearer
  token never reaches a log file.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '_Common.ps1')

    function global:New-IcHttpError {
        <# What Invoke-WebRequest throws for an HTTP status, so the client's status handling is exercised for real. #>
        param([int]$StatusCode = 404)
        $response = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]$StatusCode)
        return [Microsoft.PowerShell.Commands.HttpResponseException]::new("Response status code does not indicate success: $StatusCode", $response)
    }

    function global:New-IcWebResponse {
        <# The two members Invoke-IcApiGet reads off a web response. #>
        param([string]$Content = '[]', [switch]$MoreRecords)
        $headers = @{}
        if ($MoreRecords) { $headers['HAS_MORE_RECORDS'] = @('true') }
        return [pscustomobject]@{ Content = $Content; Headers = $headers; StatusCode = 200 }
    }

    function global:Set-IcFakeApiSession {
        <# Pretend we are logged in, without going near a network. #>
        & (Get-Module HorizonMaintenance) {
            (Get-IcContext).Api = @{
                Server   = 'cs1.example.local'
                SkipCert = $true
                Headers  = @{ Authorization = 'Bearer fake'; Accept = 'application/json' }
                Refresh  = 'fake-refresh'
                LoggedIn = Get-Date
            }
        }
    }
}

Describe 'Invoke-IcApiGet' {

    BeforeEach { $global:IcTest.Session = New-IcTestSession 'icapi' }

    AfterEach {
        $path = $global:IcTest.Session
        if ($path -and (Test-Path -LiteralPath $path)) {
            Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'says so and returns nothing when there is no API session' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Api = $null
            $result = Invoke-IcApiGet -PathTemplate 'inventory/{v}/machines' 6>$null
            @($result).Count | Should -Be 0
            (Get-IcContext).WarnCount | Should -BeGreaterThan 0
        }
    }

    It 'moves on to the next API version when the first one is not there' {
        Set-IcFakeApiSession
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-WebRequest {
                if ($Uri -match '/v1/') { throw (New-IcHttpError 404) }
                New-IcWebResponse (Get-IcFixture 'rest-machines-page1.json')
            }

            $machines = @(Invoke-IcApiGet -PathTemplate 'inventory/{v}/machines' -Versions @('v1', 'v2') 6>$null)
            $machines.Count | Should -Be 5
            $machines[0].name | Should -Be 'W11-POOL-01-001'
            Should -Invoke -ModuleName HorizonMaintenance Invoke-WebRequest -Times 1 -Exactly `
                -ParameterFilter { $Uri -match '/v2/' }
        }
    }

    It 'treats <Code> as "wrong version", not as a failure' -ForEach @(
        @{ Code = 400 }
        @{ Code = 404 }
        @{ Code = 405 }
    ) {
        Set-IcFakeApiSession
        InModuleScope 'HorizonMaintenance' -Parameters @{ Code = $Code } {
            param($Code)
            Mock -ModuleName HorizonMaintenance Invoke-WebRequest {
                if ($Uri -match '/v1/') { throw (New-IcHttpError $Code) }
                New-IcWebResponse (Get-IcFixture 'rest-desktop-pools.json')
            }

            $pools = @(Invoke-IcApiGet -PathTemplate 'inventory/{v}/desktop-pools' -Versions @('v1', 'v2') 6>$null)
            $pools.Count | Should -Be 2
            # A version probe is not an operator-visible problem.
            (Get-IcContext).ErrorCount | Should -Be 0
        }
    }

    It 'follows HAS_MORE_RECORDS until the server stops setting it' {
        Set-IcFakeApiSession
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-WebRequest {
                # Keyed off the URI rather than a counter: the client is
                # supposed to be asking for page=2 next, and this proves it.
                if ($Uri -match 'page=1&') {
                    New-IcWebResponse -Content '[{"name":"page1-a"},{"name":"page1-b"}]' -MoreRecords
                } else {
                    New-IcWebResponse -Content '[{"name":"page2-a"}]'
                }
            }

            $all = @(Invoke-IcApiGet -PathTemplate 'inventory/{v}/machines' -Versions @('v1') 6>$null)
            $all.Count | Should -Be 3
            @($all | ForEach-Object name) | Should -Contain 'page2-a'
            Should -Invoke -ModuleName HorizonMaintenance Invoke-WebRequest -Times 2 -Exactly
        }
    }

    It 'asks for a single page and no paging parameters under -NoPaging' {
        Set-IcFakeApiSession
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-WebRequest {
                New-IcWebResponse -Content '[{"name":"only"}]' -MoreRecords
            }

            $all = @(Invoke-IcApiGet -PathTemplate 'inventory/{v}/sessions' -Versions @('v1') -NoPaging 6>$null)
            $all.Count | Should -Be 1
            Should -Invoke -ModuleName HorizonMaintenance Invoke-WebRequest -Times 1 -Exactly `
                -ParameterFilter { $Uri -notmatch 'page=' }
        }
    }

    It 'stops paging at 200 pages instead of looping forever' {
        Set-IcFakeApiSession
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-WebRequest {
                # A server that always claims there is more is the failure
                # mode this cap exists for.
                New-IcWebResponse -Content '[{"name":"endless"}]' -MoreRecords
            }

            # The guard breaks when the page counter reaches 201, so exactly
            # 200 pages are fetched and 200 records come back.
            $all = @(Invoke-IcApiGet -PathTemplate 'inventory/{v}/machines' -Versions @('v1') 6>$null)
            $all.Count | Should -Be 200
            (Get-IcContext).WarnCount | Should -BeGreaterThan 0
        }
    }

    It 'reports a real transport failure rather than silently returning nothing' {
        Set-IcFakeApiSession
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-WebRequest { throw (New-IcHttpError 500) }

            $all = @(Invoke-IcApiGet -PathTemplate 'inventory/{v}/machines' -Versions @('v1') 6>$null)
            $all.Count | Should -Be 0
            (Get-IcContext).WarnCount | Should -BeGreaterThan 0
        }
    }

    It 'survives a response body that is not JSON' {
        Set-IcFakeApiSession
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-WebRequest {
                New-IcWebResponse -Content '<html>502 Bad Gateway</html>'
            }
            { Invoke-IcApiGet -PathTemplate 'inventory/{v}/machines' -Versions @('v1') 6>$null } |
                Should -Not -Throw
            @(Invoke-IcApiGet -PathTemplate 'inventory/{v}/machines' -Versions @('v1') 6>$null).Count |
                Should -Be 0
            # A body that cannot be read is an incomplete inventory, not an empty one.
            (Get-IcContext).WarnCount | Should -BeGreaterThan 0
        }
    }

    It 'returns nothing and warns when a later page fails, without trying another version' {
        # Page 1 succeeded, so this version exists; a 400 now means the
        # collection is incomplete, and a partial list must not look whole.
        Set-IcFakeApiSession
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-WebRequest {
                if ($Uri -match 'page=1&') { New-IcWebResponse -Content '[{"name":"page1-a"}]' -MoreRecords }
                else { throw (New-IcHttpError 400) }
            }

            $all = @(Invoke-IcApiGet -PathTemplate 'inventory/{v}/machines' -Versions @('v1', 'v2') 6>$null)
            $all.Count | Should -Be 0
            (Get-IcContext).WarnCount | Should -BeGreaterThan 0
            Should -Invoke -ModuleName HorizonMaintenance Invoke-WebRequest -Times 0 -Exactly `
                -ParameterFilter { $Uri -match '/v2/' }
        }
    }

    It 'sends the bearer token as a header and never in the URL' {
        Set-IcFakeApiSession
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-WebRequest { New-IcWebResponse -Content '[]' }
            Invoke-IcApiGet -PathTemplate 'inventory/{v}/machines' -Versions @('v1') 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-WebRequest -Times 1 -Exactly `
                -ParameterFilter { $Headers.Authorization -match '^Bearer ' -and $Uri -notmatch 'Bearer' }
        }
    }
}

Describe 'Connect-IcHorizonApi' {

    BeforeEach {
        $global:IcTest.Session = New-IcTestSession 'iclogin'
        InModuleScope 'HorizonMaintenance' {
            Import-IcConfig 6>$null
            (Get-IcContext).Config['ApiServer'] = 'cs1.example.local'
            (Get-IcContext).Config['ApiDomain'] = 'EXAMPLE'
        }
    }

    AfterEach {
        $path = $global:IcTest.Session
        if ($path -and (Test-Path -LiteralPath $path)) {
            Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'stops without calling the server when no credential is given' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcCredential { $null }
            Mock -ModuleName HorizonMaintenance Invoke-RestMethod { throw 'should not be called' }

            Connect-IcHorizonApi 6>$null | Should -BeFalse
            Should -Invoke -ModuleName HorizonMaintenance Invoke-RestMethod -Times 0 -Exactly
        }
    }

    It 'refuses <User> before calling the server, because the domain has its own field' -ForEach @(
        @{ User = 'EXAMPLE\svc-horizon' }
        @{ User = 'svc-horizon@example.local' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ User = $User } {
            param($User)
            $cred = [pscredential]::new($User,
                (ConvertTo-SecureString 'not-a-real-password' -AsPlainText -Force))
            Mock -ModuleName HorizonMaintenance Get-IcCredential { $cred }
            Mock -ModuleName HorizonMaintenance Invoke-RestMethod { throw 'should not be called' }

            Connect-IcHorizonApi 6>$null | Should -BeFalse

            Should -Invoke -ModuleName HorizonMaintenance Invoke-RestMethod -Times 0 -Exactly
            $ctx = Get-IcContext
            $ctx.Api | Should -BeNullOrEmpty
            $ctx.Config['ApiUser'] | Should -Not -Be $User
            @($ctx.Results | Where-Object { $_.Item -eq 'REST API login' -and $_.Status -eq 'Fail' }).Count |
                Should -Be 1
        }
    }

    It 'records a Fail result when the server rejects the login' {
        InModuleScope 'HorizonMaintenance' {
            # Throwaway value, only ever handed to a mock.
            $cred = [pscredential]::new('svc-horizon',
                (ConvertTo-SecureString 'not-a-real-password' -AsPlainText -Force))
            Mock -ModuleName HorizonMaintenance Get-IcCredential { $cred }
            Mock -ModuleName HorizonMaintenance Invoke-RestMethod { throw 'HTTP 401 Unauthorized' }

            Connect-IcHorizonApi 6>$null | Should -BeFalse

            $ctx = Get-IcContext
            $ctx.Api        | Should -BeNullOrEmpty
            $ctx.ErrorCount | Should -BeGreaterThan 0
            @($ctx.Results | Where-Object { $_.Item -eq 'REST API login' -and $_.Status -eq 'Fail' }).Count |
                Should -Be 1
        }
    }

    It 'keeps the token out of every log file' {
        InModuleScope 'HorizonMaintenance' {
            $cred = [pscredential]::new('svc-horizon',
                (ConvertTo-SecureString 'not-a-real-password' -AsPlainText -Force))
            Mock -ModuleName HorizonMaintenance Get-IcCredential { $cred }
            Mock -ModuleName HorizonMaintenance Invoke-RestMethod {
                [pscustomobject]@{
                    access_token  = 'ACCESS-TOKEN-MUST-NOT-BE-LOGGED'
                    refresh_token = 'REFRESH-TOKEN-MUST-NOT-BE-LOGGED'
                }
            }

            Connect-IcHorizonApi 6>$null | Should -BeTrue

            $ctx = Get-IcContext
            $ctx.Api.Headers.Authorization | Should -Be 'Bearer ACCESS-TOKEN-MUST-NOT-BE-LOGGED'

            $contents = Get-ChildItem -LiteralPath $ctx.LogRoot -Recurse -File |
                ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw }
            $logged = @($contents) -join "`n"
            $logged | Should -Not -Match 'ACCESS-TOKEN-MUST-NOT-BE-LOGGED'
            $logged | Should -Not -Match 'REFRESH-TOKEN-MUST-NOT-BE-LOGGED'
            $logged | Should -Not -Match 'not-a-real-password'
            # The account name is fine to log - it is what an auditor needs.
            $logged | Should -Match 'svc-horizon'
        }
    }

    It 'remembers the server, domain and account for next time, but not the password' {
        InModuleScope 'HorizonMaintenance' {
            $cred = [pscredential]::new('svc-horizon',
                (ConvertTo-SecureString 'not-a-real-password' -AsPlainText -Force))
            Mock -ModuleName HorizonMaintenance Get-IcCredential { $cred }
            Mock -ModuleName HorizonMaintenance Invoke-RestMethod {
                [pscustomobject]@{ access_token = 'x'; refresh_token = 'y' }
            }

            Connect-IcHorizonApi 6>$null | Should -BeTrue
            $cfg = (Get-IcContext).Config
            $cfg['ApiServer'] | Should -Be 'cs1.example.local'
            $cfg['ApiDomain'] | Should -Be 'EXAMPLE'
            $cfg['ApiUser']   | Should -Be 'svc-horizon'
            @($cfg.Keys) -join ' ' | Should -Not -Match '(?i)password|secret|token'
        }
    }
}

Describe 'Disconnect-IcHorizonApi' {

    BeforeEach { $global:IcTest.Session = New-IcTestSession 'iclogout' }

    AfterEach {
        $path = $global:IcTest.Session
        if ($path -and (Test-Path -LiteralPath $path)) {
            Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'does nothing when there is no session' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Api = $null
            Mock -ModuleName HorizonMaintenance Invoke-RestMethod { throw 'should not be called' }
            { Disconnect-IcHorizonApi 6>$null } | Should -Not -Throw
            Should -Invoke -ModuleName HorizonMaintenance Invoke-RestMethod -Times 0 -Exactly
        }
    }

    It 'drops the cached token even when the logout call fails' {
        Set-IcFakeApiSession
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-RestMethod { throw 'connection reset' }
            { Disconnect-IcHorizonApi 6>$null } | Should -Not -Throw
            (Get-IcContext).Api | Should -BeNullOrEmpty
        }
    }
}

Describe 'Get-IcProp' {

    BeforeAll {
        $machines = (Get-IcFixture 'rest-machines-page1.json') | ConvertFrom-Json
    }

    It 'returns the first name that is actually populated' {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Machine = $machines[0] } {
            param($Machine)
            # user_id is null on an unassigned machine, so the fallback wins.
            Get-IcProp -Object $Machine -Name 'user_id', 'name' | Should -Be 'W11-POOL-01-001'
            Get-IcProp -Object $Machine -Name 'name', 'user_id' | Should -Be 'W11-POOL-01-001'
        }
    }

    It 'skips a property that exists but is empty' {
        InModuleScope 'HorizonMaintenance' {
            $obj = [pscustomobject]@{ display_name = ''; name = 'W11-POOL-01' }
            Get-IcProp -Object $obj -Name 'display_name', 'name' | Should -Be 'W11-POOL-01'
        }
    }

    It 'returns the default when nothing matches' {
        InModuleScope 'HorizonMaintenance' {
            $obj = [pscustomobject]@{ name = 'x' }
            Get-IcProp -Object $obj -Name 'nope', 'also_nope' -Default 'n/a' | Should -Be 'n/a'
            Get-IcProp -Object $obj -Name 'nope' | Should -Be ''
        }
    }

    It 'returns the default for a null object instead of throwing' {
        # Horizon omits whole objects between versions; a null here must not
        # take an inventory report down.
        InModuleScope 'HorizonMaintenance' {
            Get-IcProp -Object $null -Name 'name' -Default 'unknown' | Should -Be 'unknown'
        }
    }

    It 'copes with the state names the toolkit classifies on' {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Machines = $machines } {
            param($Machines)
            $states = @($Machines | ForEach-Object { Get-IcProp -Object $_ -Name 'state' -Default 'UNKNOWN' })
            $states | Should -Contain 'AVAILABLE'
            $states | Should -Contain 'ERROR'
            $states | Should -Contain 'DELETING'
            $states | Should -Contain 'AGENT_UNREACHABLE'
        }
    }
}
