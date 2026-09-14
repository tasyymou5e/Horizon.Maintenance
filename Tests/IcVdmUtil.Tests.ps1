<#
  vdmutil (True SSO, URL content redirection): every argument builder
  against the documented syntax (including the --userGroup quirk), the
  read-only / state-changing classification, and the runner. Invoke-IcTool
  is mocked; vdmutil.cmd is never launched.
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

Describe 'vdmutil classification' {

    BeforeAll { $global:IcTest.Session = New-IcTestSession 'icvdmuclass' }
    AfterAll {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'treats "<Line>" as a state change: <Expected>' -ForEach @(
        @{ Line = '--listURLSetting'; Expected = $false }
        @{ Line = '--readURLSetting --urlSettingName x'; Expected = $false }
        @{ Line = '--truesso --environment --list --enrollmentServers'; Expected = $false }
        @{ Line = '--truesso --list --connector --verbose'; Expected = $false }
        @{ Line = '--truesso --list --authenticator --name x'; Expected = $false }
        @{ Line = '--truesso --environment --add --enrollmentServer es01.corp.local'; Expected = $true }
        @{ Line = '--truesso --environment --remove --enrollmentServer es01.corp.local'; Expected = $true }
        @{ Line = '--truesso --connector --domain corp.local --edit --mode disabled'; Expected = $true }
        @{ Line = '--truesso --create --connector --domain corp.local'; Expected = $true }
        @{ Line = '--truesso --edit --authenticator --name x --truessoMode ALWAYS'; Expected = $true }
        @{ Line = '--truesso'; Expected = $true }
        @{ Line = '--createURLSetting --urlSettingName x'; Expected = $true }
        @{ Line = '--enableURLSetting --urlSettingName x'; Expected = $true }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Line = $Line; Expected = $Expected } {
            param($Line, $Expected)
            Test-IcVdmUtilStateChange -ArgumentList @($Line -split ' ') | Should -Be $Expected
        }
    }

    It 'asks for <Phrase> before "<Line>"' -ForEach @(
        @{ Line = '--truesso --delete --connector --domain corp.local'; Phrase = 'DELETE' }
        @{ Line = '--truesso --environment --remove --enrollmentServer es01.corp.local'; Phrase = 'REMOVE' }
        @{ Line = '--deleteURLSetting --urlSettingName x'; Phrase = 'DELETE' }
        @{ Line = '--disableURLSetting --urlSettingName x'; Phrase = 'YES' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Line = $Line; Phrase = $Phrase } {
            param($Line, $Phrase)
            Get-IcVdmUtilConfirmPhrase -ArgumentList @($Line -split ' ') | Should -BeExactly $Phrase
        }
    }
}

Describe 'vdmutil argument builders' {

    BeforeAll { $global:IcTest.Session = New-IcTestSession 'icvdmubuild' }
    AfterAll {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'enrollment servers' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmUtilEnrollmentArgument -Operation listAll) -join ' ' | Should -Be '--truesso --environment --list --enrollmentServers'
            (Get-IcVdmUtilEnrollmentArgument -Operation list -EnrollmentServer es01.corp.local) -join ' ' |
                Should -Be '--truesso --environment --list --enrollmentServer es01.corp.local'
            (Get-IcVdmUtilEnrollmentArgument -Operation listDomain -EnrollmentServer es01.corp.local -Domain corp.local) -join ' ' |
                Should -Be '--truesso --environment --list --enrollmentServer es01.corp.local --domain corp.local'
            (Get-IcVdmUtilEnrollmentArgument -Operation add -EnrollmentServer es01.corp.local) -join ' ' |
                Should -Be '--truesso --environment --add --enrollmentServer es01.corp.local'
            (Get-IcVdmUtilEnrollmentArgument -Operation remove -EnrollmentServer es01.corp.local) -join ' ' |
                Should -Be '--truesso --environment --remove --enrollmentServer es01.corp.local'
            { Get-IcVdmUtilEnrollmentArgument -Operation add -EnrollmentServer es01 } | Should -Throw '*fully qualified*'
        }
    }

    It 'connectors: the documented create form, edit, delete and list' {
        InModuleScope 'HorizonMaintenance' {
            $create = @{
                Operation                 = 'create'
                Domain                    = 'corp.local'
                Template                  = 'TrueSSOTemplate'
                PrimaryEnrollmentServer   = 'es01.corp.local'
                SecondaryEnrollmentServer = 'es02.corp.local'
                CertificateServer         = @('CORP-CA', 'CORP-CA2')
                Mode                      = 'enabled'
            }
            (Get-IcVdmUtilConnectorArgument @create) -join ' ' |
                Should -Be '--truesso --create --connector --domain corp.local --template TrueSSOTemplate --primaryEnrollmentServer es01.corp.local --secondaryEnrollmentServer es02.corp.local --certificateServer CORP-CA,CORP-CA2 --mode enabled'
            $create.Remove('CertificateServer')
            { Get-IcVdmUtilConnectorArgument @create } | Should -Throw '*certificate authority*'

            (Get-IcVdmUtilConnectorArgument -Operation edit -Domain corp.local -Mode disabled) -join ' ' |
                Should -Be '--truesso --connector --domain corp.local --edit --mode disabled'
            { Get-IcVdmUtilConnectorArgument -Operation edit -Domain corp.local } | Should -Throw '*Nothing to change*'
            { Get-IcVdmUtilConnectorArgument -Operation edit -Domain corp.local -Mode on } | Should -Throw
            (Get-IcVdmUtilConnectorArgument -Operation delete -Domain corp.local) -join ' ' | Should -Be '--truesso --delete --connector --domain corp.local'
            (Get-IcVdmUtilConnectorArgument -Operation list -Detailed) -join ' ' | Should -Be '--truesso --list --connector --verbose'
        }
    }

    It 'authenticators' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmUtilAuthenticatorArgument -Operation list) -join ' ' | Should -Be '--truesso --list --authenticator'
            (Get-IcVdmUtilAuthenticatorArgument -Operation show -Name 'WS1 Access') -join '|' | Should -Be '--truesso|--list|--authenticator|--name|WS1 Access'
            (Get-IcVdmUtilAuthenticatorArgument -Operation edit -Name 'WS1' -TrueSsoMode always) -join ' ' |
                Should -Be '--truesso --edit --authenticator --name WS1 --truessoMode ALWAYS'
            { Get-IcVdmUtilAuthenticatorArgument -Operation edit -Name 'WS1' -TrueSsoMode sometimes } | Should -Throw
            { Get-IcVdmUtilAuthenticatorArgument -Operation show } | Should -Throw
        }
    }

    It 'URL content redirection settings, including the --userGroup spelling' {
        InModuleScope 'HorizonMaintenance' {
            $create = @{
                Operation           = 'create'
                SettingName         = 'url-filtering'
                Scope               = 'local'
                UrlScheme           = 'http'
                EntitledApplication = 'Chrome'
                AgentUrlPattern     = '*.example.com'
            }
            (Get-IcVdmUtilUrlSettingArgument @create) -join ' ' |
                Should -Be '--createURLSetting --urlSettingName url-filtering --urlRedirectionScope LOCAL --urlScheme http --entitledApplication Chrome --agentURLPattern *.example.com'
            { Get-IcVdmUtilUrlSettingArgument -Operation create -SettingName x } | Should -Throw '*urlRedirectionScope*'
            { Get-IcVdmUtilUrlSettingArgument -Operation update -SettingName x -EntitledApplication a -EntitledDesktop d } | Should -Throw
            { Get-IcVdmUtilUrlSettingArgument -Operation update -SettingName x } | Should -Throw '*Nothing to change*'
            { Get-IcVdmUtilUrlSettingArgument -Operation read -SettingName 'has space' } | Should -Throw

            (Get-IcVdmUtilUrlSettingArgument -Operation list) -join ' ' | Should -Be '--listURLSetting'
            (Get-IcVdmUtilUrlSettingArgument -Operation disable -SettingName x) -join ' ' | Should -Be '--disableURLSetting --urlSettingName x'
            (Get-IcVdmUtilUrlSettingArgument -Operation addGroup -SettingName x -GroupName 'CORP\VDI Users') -join '|' |
                Should -Be '--addGroupURLSetting|--urlSettingName|x|--groupName|CORP\VDI Users'
            (Get-IcVdmUtilUrlSettingArgument -Operation removeGroup -SettingName x -GroupName 'CORP\VDI Users') -join '|' |
                Should -BeExactly '--removeGroupURLSetting|--urlSettingName|x|--userGroup|CORP\VDI Users'
            (Get-IcVdmUtilUrlSettingArgument -Operation removeUser -SettingName x -UserName 'CORP\jdoe') -join ' ' |
                Should -Be '--removeUserURLSetting --urlSettingName x --userName CORP\jdoe'
        }
    }
}

Describe 'Invoke-IcVdmUtil' {

    AfterEach {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'runs a read-only command attached to the console with the prompting auth block' {
        $global:IcTest.Session = New-IcTestSession 'icvdmuro'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'vdmutil.cmd' = 'C:\mock\vdmutil.cmd' }
            $ctx.Interactive = $true
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            Mock -ModuleName HorizonMaintenance Confirm-IcDestructive { $true }
            $auth = Get-IcAdminCliAuthArgument -UserName admin -Domain corp.local
            Invoke-IcVdmUtil -ArgumentList @(Get-IcVdmUtilConnectorArgument -Operation list) -AuthArgument $auth 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Confirm-IcDestructive -Times 0 -Exactly
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 1 -Exactly -ParameterFilter {
                $Console -and
                $DisplayOverride -eq 'vdmutil.cmd --authAs admin --authDomain corp.local --authPassword "*" --truesso --list --connector' -and
                $Label -eq 'vdmutil_truesso_list_connector'
            }
        }
    }

    It 'skips when vdmutil.cmd is not installed' {
        $global:IcTest.Session = New-IcTestSession 'icvdmunone'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{}
            $ctx.Interactive = $true
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            Mock -ModuleName HorizonMaintenance Write-IcResult { }
            $auth = Get-IcAdminCliAuthArgument -UserName admin -Domain CORP
            Invoke-IcVdmUtil -ArgumentList @('--listURLSetting') -AuthArgument $auth 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly
            Should -Invoke -ModuleName HorizonMaintenance Write-IcResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Skipped' }
        }
    }

    It 'does not delete a connector under -DryRun' {
        $global:IcTest.Session = New-IcTestSession 'icvdmudry' -DryRun
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'vdmutil.cmd' = 'C:\mock\vdmutil.cmd' }
            $ctx.Interactive = $true
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            $auth = Get-IcAdminCliAuthArgument -UserName admin -Domain CORP
            Invoke-IcVdmUtil -ArgumentList @(Get-IcVdmUtilConnectorArgument -Operation delete -Domain corp.local) -AuthArgument $auth 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly
        }
    }

    It 'deletes a connector after DELETE is typed, and records it as Changed' {
        $global:IcTest.Session = New-IcTestSession 'icvdmuchg'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'vdmutil.cmd' = 'C:\mock\vdmutil.cmd' }
            $ctx.Interactive = $true
            Mock -ModuleName HorizonMaintenance Confirm-IcDestructive { $true }
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            Mock -ModuleName HorizonMaintenance Write-IcResult { }
            $auth = Get-IcAdminCliAuthArgument -UserName admin -Domain CORP
            Invoke-IcVdmUtil -ArgumentList @(Get-IcVdmUtilConnectorArgument -Operation delete -Domain corp.local) -AuthArgument $auth -Target 'corp.local' 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Confirm-IcDestructive -Times 1 -Exactly -ParameterFilter { $Phrase -ceq 'DELETE' }
            Should -Invoke -ModuleName HorizonMaintenance Write-IcResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Changed' }
        }
    }
}
