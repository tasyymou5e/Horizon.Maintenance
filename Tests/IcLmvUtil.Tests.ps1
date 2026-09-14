<#
  lmvutil (Cloud Pod Architecture) and the shared admin-CLI runner: the
  --authPassword * form, command-line quoting, every argument builder against
  the documented syntax, the read-only / state-changing classification, and
  the runner's gating. Invoke-IcTool is mocked; lmvutil.cmd is never launched.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '_Common.ps1')

    function global:New-IcToolResult {
        <# The shape Invoke-IcTool returns, for mocks. #>
        param([string]$Text = '', [int]$ExitCode = 0)
        $lines = if ($Text) { @($Text -split "\r?\n") } else { @() }
        return [pscustomobject]@{
            Label      = 'mock'
            Command    = 'mock'
            ExitCode   = $ExitCode
            Succeeded  = ($ExitCode -eq 0)
            Output     = $lines
            OutputText = $Text
            LogPath    = 'C:\mock\process.log'
            Seconds    = 0.1
        }
    }
}

Describe 'lmvutil / vdmutil authentication' {

    BeforeAll { $global:IcTest.Session = New-IcTestSession 'iccliauth' }
    AfterAll {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'only ever builds --authPassword *' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcAdminCliAuthArgument -UserName 'admin' -Domain 'CORP') -join ' ' |
                Should -Be '--authAs admin --authDomain CORP --authPassword *'
            (Get-IcAdminCliAuthArgument -UserName 'admin' -Domain 'corp.example.com')[3] | Should -Be 'corp.example.com'
            (Get-Command Get-IcAdminCliAuthArgument).Parameters.Keys | Should -Not -Contain 'Password'
        }
    }

    It 'rejects <User> as the --authAs value' -ForEach @(
        @{ User = 'CORP\admin' }
        @{ User = 'admin@corp.example.com' }
        @{ User = '' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ User = $User } {
            param($User)
            { Get-IcAdminCliAuthArgument -UserName $User -Domain 'CORP' } | Should -Throw
        }
    }

    It 'rejects a domain with a space in it' {
        InModuleScope 'HorizonMaintenance' {
            { Get-IcAdminCliAuthArgument -UserName 'admin' -Domain 'corp example' } | Should -Throw
        }
    }

    It 'refuses an authentication block that is not the prompting form (<Case>)' -ForEach @(
        @{ Case = 'real password'; Auth = @('--authAs', 'admin', '--authDomain', 'CORP', '--authPassword', 'Secret1') }
        @{ Case = 'no password option'; Auth = @('--authAs', 'admin', '--authDomain', 'CORP') }
        @{ Case = 'DOMAIN\user'; Auth = @('--authAs', 'CORP\admin', '--authDomain', 'CORP', '--authPassword', '*') }
        @{ Case = 'empty'; Auth = @() }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Auth = $Auth } {
            param($Auth)
            { Assert-IcAdminCliAuthArgument -AuthArgument $Auth } | Should -Throw '*--authPassword*'
        }
    }

    It 'quotes * and ? so the Java launcher does not expand them into file names' {
        InModuleScope 'HorizonMaintenance' {
            ConvertTo-IcCommandLine -ArgumentList @('--authAs', 'admin', '--authPassword', '*') |
                Should -Be '--authAs admin --authPassword "*"'
            ConvertTo-IcCommandLine -ArgumentList @('--agentURLPattern', '*.example.com', 'a?b') |
                Should -Be '--agentURLPattern "*.example.com" "a?b"'
            ConvertTo-IcCommandLine -ArgumentList @('--listPods') | Should -Be '--listPods'
        }
    }

    It 'has no builder or runner that takes a password, and no --join builder' {
        InModuleScope 'HorizonMaintenance' {
            $commands = @(Get-Command -Name 'Get-IcLmvUtil*', 'Get-IcVdmUtil*', 'Invoke-IcLmvUtil', 'Invoke-IcVdmUtil', 'Invoke-IcAdminCli', 'Get-IcAdminCliAuthArgument')
            $commands.Count | Should -BeGreaterThan 10
            foreach ($c in $commands) {
                @($c.Parameters.Keys | Where-Object { $_ -match 'Password' }) | Should -BeNullOrEmpty -Because "$($c.Name) must not accept a password"
            }
            $set = (Get-Command Get-IcLmvUtilFederationArgument).Parameters['Operation'].Attributes |
                Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] }
            $set.ValidValues | Should -Not -Contain 'join'
        }
    }
}

Describe 'lmvutil classification' {

    BeforeAll { $global:IcTest.Session = New-IcTestSession 'iclmvclass' }
    AfterAll {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'treats "<Line>" as a state change: <Expected>' -ForEach @(
        @{ Line = '--listPods'; Expected = $false }
        @{ Line = '--listSites'; Expected = $false }
        @{ Line = '--listGlobalEntitlements'; Expected = $false }
        @{ Line = '--listAssociatedPools --entitlementName GE'; Expected = $false }
        @{ Line = '--listUserAssignments --podName East'; Expected = $false }
        @{ Line = '--showGroupHomeSites --groupName CORP\g'; Expected = $false }
        @{ Line = '--resolveUserHomeSite --entitlementName GE --userName CORP\u'; Expected = $false }
        @{ Line = '--verbose --listPods'; Expected = $false }
        @{ Line = '--initialize'; Expected = $true }
        @{ Line = '--createGlobalEntitlement --entitlementName GE'; Expected = $true }
        @{ Line = '--deleteSite --sitename London'; Expected = $true }
        @{ Line = '--addPoolAssociation --entitlementName GE --poolId P'; Expected = $true }
        @{ Line = '--somethingNew'; Expected = $true }
        @{ Line = ''; Expected = $true }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Line = $Line; Expected = $Expected } {
            param($Line, $Expected)
            $tokens = if ($Line) { @($Line -split ' ') } else { @() }
            Test-IcLmvUtilStateChange -ArgumentList $tokens | Should -Be $Expected
        }
    }

    It 'asks for <Phrase> before <Command>' -ForEach @(
        @{ Command = '--uninitialize'; Phrase = 'UNINITIALIZE' }
        @{ Command = '--unjoin'; Phrase = 'UNJOIN' }
        @{ Command = '--ejectPod'; Phrase = 'EJECT' }
        @{ Command = '--deleteGlobalApplicationEntitlement'; Phrase = 'DELETE' }
        @{ Command = '--activatePendingCertificate'; Phrase = 'ACTIVATE' }
        @{ Command = '--createSite'; Phrase = 'YES' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Command = $Command; Phrase = $Phrase } {
            param($Command, $Phrase)
            Get-IcLmvUtilConfirmPhrase -ArgumentList @($Command) | Should -BeExactly $Phrase
        }
    }
}

Describe 'lmvutil argument builders' {

    BeforeAll { $global:IcTest.Session = New-IcTestSession 'iclmvbuild' }
    AfterAll {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'federation: initialize, eject and update' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcLmvUtilFederationArgument -Operation initialize) -join ' ' | Should -Be '--initialize'
            (Get-IcLmvUtilFederationArgument -Operation uninitialize) -join ' ' | Should -Be '--uninitialize'
            (Get-IcLmvUtilFederationArgument -Operation unjoin) -join ' ' | Should -Be '--unjoin'
            (Get-IcLmvUtilFederationArgument -Operation ejectPod -PodName 'East Pod') -join '|' | Should -Be '--ejectPod|--pod|East Pod'
            (Get-IcLmvUtilFederationArgument -Operation updatePod -PodName East -NewPodName East2 -Description 'Main pod') -join '|' |
                Should -Be '--updatePod|--podName|East|--newPodName|East2|--description|Main pod'
            { Get-IcLmvUtilFederationArgument -Operation updatePod -PodName East } | Should -Throw
            { Get-IcLmvUtilFederationArgument -Operation ejectPod } | Should -Throw
        }
    }

    It 'sites: --deleteSite uses the documented --sitename spelling' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcLmvUtilSiteArgument -Operation deleteSite -SiteName London) -join ' ' | Should -BeExactly '--deleteSite --sitename London'
            (Get-IcLmvUtilSiteArgument -Operation createSite -SiteName London -Description 'UK') -join ' ' |
                Should -Be '--createSite --siteName London --description UK'
            (Get-IcLmvUtilSiteArgument -Operation assignPodToSite -SiteName London -PodName East) -join ' ' |
                Should -Be '--assignPodToSite --podName East --siteName London'
            (Get-IcLmvUtilSiteArgument -Operation editSite -SiteName London -NewSiteName Paris) -join ' ' |
                Should -Be '--editSite --siteName London --newSiteName Paris'
            { Get-IcLmvUtilSiteArgument -Operation editSite -SiteName London } | Should -Throw
            { Get-IcLmvUtilSiteArgument -Operation createSite -SiteName ('x' * 65) } | Should -Throw
        }
    }

    It 'global desktop entitlements need --isDedicated or --isFloating' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcLmvUtilEntitlementArgument -Operation create -Type Desktop -EntitlementName 'Windows 8 Desktop' -Scope LOCAL -DesktopKind Dedicated) -join '|' |
                Should -Be '--createGlobalEntitlement|--entitlementName|Windows 8 Desktop|--scope|LOCAL|--isDedicated'
            (Get-IcLmvUtilEntitlementArgument -Operation create -Type Desktop -EntitlementName GE -Scope ANY -DesktopKind Floating -FromHome -RequireHomeSite -DefaultProtocol blast) -join ' ' |
                Should -Be '--createGlobalEntitlement --entitlementName GE --scope ANY --isFloating --fromHome --requireHomeSite --defaultProtocol BLAST'
            { Get-IcLmvUtilEntitlementArgument -Operation create -Type Desktop -EntitlementName GE -Scope ANY } | Should -Throw '*--isDedicated or --isFloating*'
            { Get-IcLmvUtilEntitlementArgument -Operation create -Type Desktop -EntitlementName GE -DesktopKind Floating } | Should -Throw '*scope*'
            { Get-IcLmvUtilEntitlementArgument -Operation create -Type Desktop -EntitlementName GE -Scope WORLD -DesktopKind Floating } | Should -Throw
        }
    }

    It 'global application entitlements, updates and deletes' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcLmvUtilEntitlementArgument -Operation create -Type Application -EntitlementName Calc -Scope ANY -DefaultProtocol BLAST -PreLaunch) -join ' ' |
                Should -Be '--createGlobalApplicationEntitlement --entitlementName Calc --scope ANY --defaultProtocol BLAST --preLaunch'
            { Get-IcLmvUtilEntitlementArgument -Operation create -Type Application -EntitlementName Calc -Scope ANY -DefaultProtocol RDP } | Should -Throw
            { Get-IcLmvUtilEntitlementArgument -Operation create -Type Application -EntitlementName Calc -Scope ANY -DesktopKind Floating } | Should -Throw
            (Get-IcLmvUtilEntitlementArgument -Operation update -Type Desktop -EntitlementName GE -Description 'new text' -Enabled) -join '|' |
                Should -Be '--updateGlobalEntitlement|--entitlementName|GE|--description|new text|--enabled'
            { Get-IcLmvUtilEntitlementArgument -Operation update -Type Desktop -EntitlementName GE } | Should -Throw '*Nothing to change*'
            { Get-IcLmvUtilEntitlementArgument -Operation update -Type Desktop -EntitlementName GE -Enabled -Disabled } | Should -Throw
            (Get-IcLmvUtilEntitlementArgument -Operation delete -Type Application -EntitlementName Calc) -join ' ' |
                Should -Be '--deleteGlobalApplicationEntitlement --entitlementName Calc'
        }
    }

    It 'pool associations take the pool ID' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcLmvUtilPoolArgument -Operation add -EntitlementName GE -PoolId 'W11-Pool_01') -join ' ' |
                Should -Be '--addPoolAssociation --entitlementName GE --poolId W11-Pool_01'
            (Get-IcLmvUtilPoolArgument -Operation remove -EntitlementName GE -PoolId P1) -join ' ' |
                Should -Be '--removePoolAssociation --entitlementName GE --poolId P1'
            (Get-IcLmvUtilPoolArgument -Operation list -EntitlementName GE) -join ' ' | Should -Be '--listAssociatedPools --entitlementName GE'
            { Get-IcLmvUtilPoolArgument -Operation add -EntitlementName GE -PoolId 'W11 Pool' } | Should -Throw
        }
    }

    It 'users and groups' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcLmvUtilMemberArgument -Operation add -Kind Group -Name 'CORP\VDI Users' -EntitlementName GE) -join '|' |
                Should -Be '--addGroupEntitlement|--groupName|CORP\VDI Users|--entitlementName|GE'
            (Get-IcLmvUtilMemberArgument -Operation remove -Kind User -Name 'CORP\jdoe' -EntitlementName GE) -join ' ' |
                Should -Be '--removeUserEntitlement --userName CORP\jdoe --entitlementName GE'
            { Get-IcLmvUtilMemberArgument -Operation add -Kind User -Name 'jdoe' -EntitlementName GE } | Should -Throw '*DOMAIN\name*'
        }
    }

    It 'home sites' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcLmvUtilHomeSiteArgument -Operation create -Kind User -Name 'CORP\jdoe' -SiteName London -EntitlementName GE) -join ' ' |
                Should -Be '--createUserHomeSite --userName CORP\jdoe --siteName London --entitlementName GE'
            (Get-IcLmvUtilHomeSiteArgument -Operation delete -Kind Group -Name 'CORP\VDI Users') -join '|' |
                Should -Be '--deleteGroupHomeSite|--groupName|CORP\VDI Users'
            (Get-IcLmvUtilHomeSiteArgument -Operation show -Kind User -Name 'CORP\jdoe') -join ' ' |
                Should -Be '--showUserHomeSites --userName CORP\jdoe'
            (Get-IcLmvUtilHomeSiteArgument -Operation resolve -Kind User -Name 'CORP\jdoe' -EntitlementName GE) -join ' ' |
                Should -Be '--resolveUserHomeSite --entitlementName GE --userName CORP\jdoe'
            { Get-IcLmvUtilHomeSiteArgument -Operation resolve -Kind Group -Name 'CORP\g' -EntitlementName GE } | Should -Throw
            { Get-IcLmvUtilHomeSiteArgument -Operation create -Kind User -Name 'CORP\jdoe' } | Should -Throw
        }
    }

    It 'listings take exactly one filter where one is needed' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcLmvUtilListArgument -Operation pods) -join ' ' | Should -Be '--listPods'
            (Get-IcLmvUtilListArgument -Operation globalApplicationEntitlements) -join ' ' | Should -Be '--listGlobalApplicationEntitlements'
            (Get-IcLmvUtilListArgument -Operation userAssignments -PodName East) -join ' ' | Should -Be '--listUserAssignments --podName East'
            (Get-IcLmvUtilListArgument -Operation entitlements -GroupName 'CORP\VDI Users') -join '|' | Should -Be '--listEntitlements|--groupName|CORP\VDI Users'
            { Get-IcLmvUtilListArgument -Operation userAssignments -PodName East -SiteName London } | Should -Throw
            { Get-IcLmvUtilListArgument -Operation userAssignments } | Should -Throw
            { Get-IcLmvUtilListArgument -Operation entitlements -PodName East } | Should -Throw
        }
    }

    It 'certificates' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcLmvUtilCertificateArgument -Operation createPending) -join ' ' | Should -Be '--createPendingCertificate'
            (Get-IcLmvUtilCertificateArgument -Operation activatePending) -join ' ' | Should -Be '--activatePendingCertificate'
        }
    }
}

Describe 'Invoke-IcLmvUtil' {

    AfterEach {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'skips when lmvutil.cmd is not installed' {
        $global:IcTest.Session = New-IcTestSession 'iclmvnone'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{}
            $ctx.Interactive = $true
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            Mock -ModuleName HorizonMaintenance Write-IcResult { }
            $auth = Get-IcAdminCliAuthArgument -UserName admin -Domain CORP
            Invoke-IcLmvUtil -ArgumentList @('--listPods') -AuthArgument $auth 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly
            Should -Invoke -ModuleName HorizonMaintenance Write-IcResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Skipped' }
        }
    }

    It 'never runs unattended, because lmvutil prompts for the password' {
        $global:IcTest.Session = New-IcTestSession 'iclmvunatt'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'lmvutil.cmd' = 'C:\mock\lmvutil.cmd' }
            $ctx.Interactive = $false
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            Mock -ModuleName HorizonMaintenance Write-IcResult { }
            $auth = Get-IcAdminCliAuthArgument -UserName admin -Domain CORP
            Invoke-IcLmvUtil -ArgumentList @('--listPods') -AuthArgument $auth 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly
            Should -Invoke -ModuleName HorizonMaintenance Write-IcResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Skipped' }
        }
    }

    It 'runs a read-only command attached to the console, even under -DryRun' {
        $global:IcTest.Session = New-IcTestSession 'iclmvro' -DryRun
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'lmvutil.cmd' = 'C:\mock\lmvutil.cmd' }
            $ctx.Interactive = $true
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            Mock -ModuleName HorizonMaintenance Write-IcResult { }
            $auth = Get-IcAdminCliAuthArgument -UserName admin -Domain CORP
            Invoke-IcLmvUtil -ArgumentList @('--listPods') -AuthArgument $auth 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 1 -Exactly -ParameterFilter {
                $Console -and
                ($ArgumentList -join ' ') -eq '--authAs admin --authDomain CORP --authPassword * --listPods' -and
                $DisplayOverride -eq 'lmvutil.cmd --authAs admin --authDomain CORP --authPassword "*" --listPods' -and
                $Label -eq 'lmvutil_listpods'
            }
            Should -Invoke -ModuleName HorizonMaintenance Write-IcResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Info' }
        }
    }

    It 'does not run a state change under -DryRun' {
        $global:IcTest.Session = New-IcTestSession 'iclmvdry' -DryRun
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'lmvutil.cmd' = 'C:\mock\lmvutil.cmd' }
            $ctx.Interactive = $true
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            $auth = Get-IcAdminCliAuthArgument -UserName admin -Domain CORP
            Invoke-IcLmvUtil -ArgumentList @('--uninitialize') -AuthArgument $auth 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly
        }
    }

    It 'runs a confirmed state change with its own phrase and records it as Changed' {
        $global:IcTest.Session = New-IcTestSession 'iclmvchg'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'lmvutil.cmd' = 'C:\mock\lmvutil.cmd' }
            $ctx.Interactive = $true
            Mock -ModuleName HorizonMaintenance Confirm-IcDestructive { $true }
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            Mock -ModuleName HorizonMaintenance Write-IcResult { }
            $auth = Get-IcAdminCliAuthArgument -UserName admin -Domain CORP
            Invoke-IcLmvUtil -ArgumentList @('--ejectPod', '--pod', 'West') -AuthArgument $auth -Target 'West' 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Confirm-IcDestructive -Times 1 -Exactly -ParameterFilter { $Phrase -ceq 'EJECT' -and $Target -eq 'West' }
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 1 -Exactly -ParameterFilter { $Console }
            Should -Invoke -ModuleName HorizonMaintenance Write-IcResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Changed' }
        }
    }

    It 'records a non-zero exit as Fail' {
        $global:IcTest.Session = New-IcTestSession 'iclmvfail'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'lmvutil.cmd' = 'C:\mock\lmvutil.cmd' }
            $ctx.Interactive = $true
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult -ExitCode 1 }
            Mock -ModuleName HorizonMaintenance Write-IcResult { }
            $auth = Get-IcAdminCliAuthArgument -UserName admin -Domain CORP
            Invoke-IcLmvUtil -ArgumentList @('--listSites') -AuthArgument $auth 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Write-IcResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Fail' }
        }
    }

    It 'refuses credentials outside the authentication block, before anything runs' {
        $global:IcTest.Session = New-IcTestSession 'iclmvcred'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'lmvutil.cmd' = 'C:\mock\lmvutil.cmd' }
            $ctx.Interactive = $true
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            $auth = Get-IcAdminCliAuthArgument -UserName admin -Domain CORP
            { Invoke-IcLmvUtil -ArgumentList @('--join', '--joinServer', 'cs01', '--userName', 'CORP\a', '--password', 'x') -AuthArgument $auth } |
                Should -Throw '*authentication block*'
            { Invoke-IcLmvUtil -ArgumentList @('--listPods') -AuthArgument @('--authAs', 'admin', '--authDomain', 'CORP', '--authPassword', 'x') } |
                Should -Throw
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly
        }
    }
}

Describe 'Invoke-IcLmvUtilMenu' {

    AfterEach {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'returns at once when unattended, without asking for an account' {
        $global:IcTest.Session = New-IcTestSession 'iclmvmenu'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'lmvutil.cmd' = 'C:\mock\lmvutil.cmd' }
            $ctx.Interactive = $false
            Mock -ModuleName HorizonMaintenance Read-IcAdminCliAuth { @() }
            Invoke-IcLmvUtilMenu 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Read-IcAdminCliAuth -Times 0 -Exactly
        }
    }
}
