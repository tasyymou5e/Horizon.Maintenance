<#
  vdmadmin: every argument builder against the documented syntax (including
  the doc errata), the read-only / state-changing classification, and the
  runner's gating. Invoke-IcTool is mocked; vdmadmin.exe is never launched.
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

Describe 'vdmadmin authentication and command assembly' {

    BeforeAll { $global:IcTest.Session = New-IcTestSession 'icvdmauth' }
    AfterAll {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'only ever builds the prompting -b form' {
        InModuleScope 'HorizonMaintenance' {
            @(Get-IcVdmAdminAuthArgument -Option A).Count | Should -Be 0
            (Get-IcVdmAdminAuthArgument -Option A -UserName 'CORP\admin') -join ' ' | Should -Be '-b CORP\admin *'
            (Get-IcVdmAdminAuthArgument -Option M -UserName 'admin@corp.local') -join ' ' | Should -Be '-b admin@corp.local *'
            { Get-IcVdmAdminAuthArgument -Option A -UserName 'admin' } | Should -Throw
        }
    }

    It 'never passes -b to -R or -T' {
        InModuleScope 'HorizonMaintenance' {
            @(Get-IcVdmAdminAuthArgument -Option R -UserName 'CORP\admin' 6>$null).Count | Should -Be 0
            @(Get-IcVdmAdminAuthArgument -Option t -UserName 'CORP\admin' 6>$null).Count | Should -Be 0
        }
    }

    It 'puts -b after the option letter' {
        InModuleScope 'HorizonMaintenance' {
            (Join-IcVdmAdminCommand -Option a -AuthArgument @('-b', 'CORP\x', '*') -ArgumentList @('-getstatus', '-d', 'P')) -join ' ' |
                Should -Be '-A -b CORP\x * -getstatus -d P'
            (Join-IcVdmAdminCommand -Option H -ArgumentList @('-list', '-xml', '-n')) -join ' ' | Should -Be '-H -list -xml -n'
        }
    }

    It 'puts -b after the -Q sub-operation, as the -Q syntax prints it' {
        InModuleScope 'HorizonMaintenance' {
            (Join-IcVdmAdminCommand -Option Q -AuthArgument @('-b', 'CORP\x', '*') -ArgumentList @('-clientauth', '-list')) -join ' ' |
                Should -Be '-Q -clientauth -list -b CORP\x *'
            (Join-IcVdmAdminCommand -Option Q -AuthArgument @('-b', 'CORP\x', '*') -ArgumentList @('-enable', '-s', 'CS1')) -join ' ' |
                Should -Be '-Q -enable -b CORP\x * -s CS1'
        }
    }
}

Describe 'Test-IcVdmAdminStateChange' {

    It '<Option> <Arguments> changes state: <Expected>' -ForEach @(
        @{ Option = 'A'; Arguments = '-getstatus -d P'; Expected = $false }
        @{ Option = 'A'; Arguments = '-override -list -d P -m M'; Expected = $false }
        @{ Option = 'A'; Arguments = '-override -r -d P'; Expected = $true }
        @{ Option = 'A'; Arguments = '-setloglevel debug -d P'; Expected = $true }
        @{ Option = 'F'; Arguments = ''; Expected = $true }
        @{ Option = 'H'; Arguments = '-list -xml'; Expected = $false }
        @{ Option = 'I'; Arguments = '-report events -view user_events -csv'; Expected = $false }
        @{ Option = 'I'; Arguments = '-eventSyslog -disable'; Expected = $true }
        @{ Option = 'L'; Arguments = '-d P -m M -u CORP\u'; Expected = $true }
        @{ Option = 'M'; Arguments = '-m M'; Expected = $false }
        @{ Option = 'M'; Arguments = '-d P -m M -markForSpaceReclamation'; Expected = $true }
        @{ Option = 'N'; Arguments = '-domains -list'; Expected = $false }
        @{ Option = 'N'; Arguments = '-domains -exclude -removeall'; Expected = $true }
        @{ Option = 'O'; Arguments = '-ld'; Expected = $false }
        @{ Option = 'Q'; Arguments = '-clientauth -list'; Expected = $false }
        @{ Option = 'Q'; Arguments = '-disable -s CS1'; Expected = $true }
        @{ Option = 'R'; Arguments = '-i 10.0.0.1'; Expected = $false }
        @{ Option = 'S'; Arguments = '-r -s CS2'; Expected = $true }
        @{ Option = 'T'; Arguments = '-domainauth -list -owner CORP\a'; Expected = $false }
        @{ Option = 'T'; Arguments = '-domainauth -removeall -owner CORP\a'; Expected = $true }
        @{ Option = 'U'; Arguments = '-u CORP\u'; Expected = $false }
        @{ Option = 'V'; Arguments = '-e -d P -m M'; Expected = $true }
        @{ Option = 'X'; Arguments = '-collisions'; Expected = $false }
        @{ Option = 'X'; Arguments = '-schemacollisions -resolve'; Expected = $true }
        @{ Option = 'X'; Arguments = '-seizeSchemaMaster'; Expected = $true }
        @{ Option = 'Z'; Arguments = '-list'; Expected = $true }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Option = $Option; Arguments = $Arguments; Expected = $Expected } {
            param($Option, $Arguments, $Expected)
            $list = @($Arguments -split ' ' | Where-Object { $_ })
            Test-IcVdmAdminStateChange -Option $Option -ArgumentList $list | Should -Be $Expected
        }
    }
}

Describe 'vdmadmin argument builders' {

    It '-A follows the syntax, with -getDCT and -outfile separate (erratum 1)' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmAdminAgentArgument -Operation getDCT -Desktop P -Machine M -OutFile 'C:\t\dct.zip') -join ' ' |
                Should -Be '-getDCT -outfile C:\t\dct.zip -d P -m M'
            (Get-IcVdmAdminAgentArgument -Operation getlogfile -Desktop P -Machine M -LogFile 'debug.txt' -OutFile 'C:\t\d.txt') -join ' ' |
                Should -Be '-getlogfile debug.txt -outfile C:\t\d.txt -d P -m M'
            (Get-IcVdmAdminAgentArgument -Operation getstatus -Desktop P -Xml) -join ' ' | Should -Be '-getstatus -xml -d P'
            (Get-IcVdmAdminAgentArgument -Operation setloglevel -Desktop P -Level DEBUG) -join ' ' | Should -Be '-setloglevel debug -d P'
            (Get-IcVdmAdminAgentArgument -Operation overrideSet -Desktop P -Machine M -Address '10.1.1.1') -join ' ' | Should -Be '-override -i 10.1.1.1 -d P -m M'
            (Get-IcVdmAdminAgentArgument -Operation overrideRemove -Desktop P) -join ' ' | Should -Be '-override -r -d P'
            { Get-IcVdmAdminAgentArgument -Operation list -Desktop P } | Should -Throw
            { Get-IcVdmAdminAgentArgument -Operation setloglevel -Desktop P -Level verbose } | Should -Throw
        }
    }

    It '-F updates one user or all users' {
        InModuleScope 'HorizonMaintenance' {
            @(Get-IcVdmAdminFspArgument).Count | Should -Be 0
            (Get-IcVdmAdminFspArgument -User 'CORP\jo') -join ' ' | Should -Be '-u CORP\jo'
        }
    }

    It '-H always asks for XML (erratum 7)' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmAdminHealthArgument) -join ' ' | Should -Be '-list -xml -n'
            (Get-IcVdmAdminHealthArgument -MonitorId vcmonitor) -join ' ' | Should -Be '-list -monitorid VCMonitor -xml -n'
            (Get-IcVdmAdminHealthArgument -MonitorId DBMonitor -InstanceId 'abc') -join ' ' | Should -Be '-monitorid DBMonitor -instanceid abc -xml -n'
        }
    }

    It '-I -report needs -xml or -csv and a valid date (erratum 7)' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmAdminReportArgument -Operation report -Report events -View user_events -StartDate '2026-09-01-00:00:00' -Format csv) -join ' ' |
                Should -Be '-report events -view user_events -startdate 2026-09-01-00:00:00 -n -csv'
            { Get-IcVdmAdminReportArgument -Operation report -Report events -View user_events } | Should -Throw
            { Get-IcVdmAdminReportArgument -Operation report -Report events -View user_events -StartDate '2026-09-01' -Format xml } | Should -Throw
            (Get-IcVdmAdminReportArgument -Operation list) -join ' ' | Should -Be '-list'
        }
    }

    It '-I -eventSyslog never builds the -user/-password form' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmAdminSyslogArgument -Operation enableLocal) -join ' ' | Should -Be '-eventSyslog -enable -localOnly'
            (Get-IcVdmAdminSyslogArgument -Operation enablePath -Path '\\fs01\events') -join ' ' | Should -Be '-eventSyslog -enable -path \\fs01\events'
            { Get-IcVdmAdminSyslogArgument -Operation enablePath -Path 'C:\events' } | Should -Throw
            (Get-Command Get-IcVdmAdminSyslogArgument).Parameters.Keys | Should -Not -Contain 'Password'
        }
    }

    It '-L assigns and unassigns' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmAdminAssignArgument -Operation assign -Desktop P -Machine M -User 'CORP\jo') -join ' ' | Should -Be '-d P -m M -u CORP\jo'
            (Get-IcVdmAdminAssignArgument -Operation unassign -Desktop P -User 'CORP\jo') -join ' ' | Should -Be '-d P -u CORP\jo -r'
            { Get-IcVdmAdminAssignArgument -Operation unassign -Desktop P -Machine M -User 'CORP\jo' } | Should -Throw
        }
    }

    It '-M spells -markForSpaceReclamation as the syntax does (erratum 3)' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmAdminMachineArgument -Operation reclaim -Desktop P -Machine M)[-1] | Should -BeExactly '-markForSpaceReclamation'
            (Get-IcVdmAdminMachineArgument -Operation info -User 'CORP\jo' -Desktop P -Format csv) -join ' ' | Should -Be '-u CORP\jo -d P -csv -n'
            { Get-IcVdmAdminMachineArgument -Operation info -Machine M -User 'CORP\jo' } | Should -Throw
        }
    }

    It '-N builds list, add and removeall forms' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmAdminDomainFilterArgument -Operation listActive -Xml) -join ' ' | Should -Be '-domains -list -active -xml -n'
            (Get-IcVdmAdminDomainFilterArgument -Operation add -List exclude -Domain CORP) -join ' ' | Should -Be '-domains -exclude -domain CORP -add'
            (Get-IcVdmAdminDomainFilterArgument -Operation removeAll -List search -Server CS1) -join ' ' | Should -Be '-domains -search -removeall -s CS1'
            { Get-IcVdmAdminDomainFilterArgument -Operation add -List include -Domain 'corp.example.com' } | Should -Throw
        }
    }

    It '-O and -P take ordering and XSLT options' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmAdminUnentitledArgument -Order user -Xml -NoXslt) -join ' ' | Should -Be '-lu -n -xml -noxslt'
            @(Get-IcVdmAdminUnentitledArgument).Count | Should -Be 0
            { Get-IcVdmAdminUnentitledArgument -NoXslt } | Should -Throw
        }
    }

    It '-Q separates -domain and -clientid (erratum 2) and never uses -password' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmAdminKioskArgument -Operation add -Domain MYORG -ClientId 'custom-kiosk1' -Group kiosk -Description 'Lobby') -join ' ' |
                Should -Be '-clientauth -add -domain MYORG -clientid custom-kiosk1 -genpassword -group kiosk -description Lobby'
            (Get-IcVdmAdminKioskArgument -Operation update -Domain MYORG -ClientId '00:11:22:33:44:55') -join ' ' |
                Should -Be '-clientauth -update -domain MYORG -clientid 00:11:22:33:44:55 -genpassword'
            (Get-IcVdmAdminKioskArgument -Operation removeAll) -join ' ' | Should -Be '-clientauth -removeall -force'
            (Get-IcVdmAdminKioskArgument -Operation enable -Server CS1 -RequirePassword) -join ' ' | Should -Be '-enable -s CS1 -requirepassword'
            (Get-Command Get-IcVdmAdminKioskArgument).Parameters.Keys | Should -Not -Contain 'Password'
            { Get-IcVdmAdminKioskArgument -Operation setDefaults } | Should -Throw
            { Get-IcVdmAdminKioskArgument -Operation add -Domain MYORG -ClientId 'this-name-is-far-too-long-for-kiosk' } | Should -Throw
        }
    }

    It '-R, -S and -U validate their single argument' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmAdminFirstUserArgument -Address '10.0.0.9') -join ' ' | Should -Be '-i 10.0.0.9'
            { Get-IcVdmAdminFirstUserArgument -Address 'vm01' } | Should -Throw
            (Get-IcVdmAdminServerRemoveArgument -Server CS2) -join ' ' | Should -Be '-r -s CS2'
            (Get-IcVdmAdminUserArgument -User 'CORP\jo' -Xml) -join ' ' | Should -Be '-u CORP\jo -n -xml'
        }
    }

    It '-T lists and removes with -owner only, and never adds (erratum 6)' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmAdminDomainAuthArgument -Operation list -Owner 'CORP\admin') -join ' ' | Should -Be '-domainauth -list -owner CORP\admin'
            (Get-IcVdmAdminDomainAuthArgument -Operation remove -Owner 'CORP\admin' -User 'TRUST\svc') -join ' ' |
                Should -Be '-domainauth -remove -owner CORP\admin -user TRUST\svc'
            { Get-IcVdmAdminDomainAuthArgument -Operation add -Owner 'CORP\admin' } | Should -Throw
        }
    }

    It '-V repeats -m for each machine, or uses the vCenter path' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmAdminLockArgument -Operation unlock -Desktop P -Machine @('m1', 'm2')) -join ' ' | Should -Be '-e -d P -m m1 -m m2'
            (Get-IcVdmAdminLockArgument -Operation lock -VCenterDn 'CN=vc' -VmPath '/DC/vm/x') -join ' ' | Should -Be '-p -vcdn CN=vc -vmpath /DC/vm/x'
            { Get-IcVdmAdminLockArgument -Operation lock -Desktop P -Machine m1 -VmPath '/x' } | Should -Throw
        }
    }

    It '-X builds detect, resolve and seize forms' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcVdmAdminCollisionArgument -Operation schemaCollisions -Resolve -Global) -join ' ' | Should -Be '-schemacollisions -resolve -global'
            (Get-IcVdmAdminCollisionArgument -Operation seizeSchemaMaster -Global) -join ' ' | Should -Be '-seizeSchemaMaster -global'
            { Get-IcVdmAdminCollisionArgument -Operation collisions -Global } | Should -Throw
        }
    }
}

Describe 'Invoke-IcVdmAdmin' {

    AfterEach {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'skips when vdmadmin.exe is not installed' {
        $global:IcTest.Session = New-IcTestSession 'icvdmnone'
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{}
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            Mock -ModuleName HorizonMaintenance Write-IcResult { }
            Invoke-IcVdmAdmin -Option H -ArgumentList @('-list', '-xml', '-n') 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly
            Should -Invoke -ModuleName HorizonMaintenance Write-IcResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Skipped' }
        }
    }

    It 'still runs a read-only command under -DryRun and saves its output' {
        $global:IcTest.Session = New-IcTestSession 'icvdmro' -DryRun
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{ 'vdmadmin.exe' = 'C:\mock\vdmadmin.exe' }
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult '<Monitors />' }
            Invoke-IcVdmAdmin -Option H -ArgumentList @('-list', '-xml', '-n') -Label 'vdmadmin_h_test' 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 1 -Exactly -ParameterFilter {
                ($ArgumentList -join ' ') -eq '-H -list -xml -n' -and -not $Console
            }
            $saved = @(Get-ChildItem -LiteralPath (Get-IcContext).Dirs.Results -Filter 'vdmadmin_h_test_*.xml')
            $saved.Count | Should -Be 1
        }
    }

    It 'does not run a state change under -DryRun' {
        $global:IcTest.Session = New-IcTestSession 'icvdmdry' -DryRun
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{ 'vdmadmin.exe' = 'C:\mock\vdmadmin.exe' }
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            Invoke-IcVdmAdmin -Option X -ArgumentList @('-collisions', '-resolve') 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly
        }
    }

    It 'runs a confirmed state change and records it as Changed' {
        $global:IcTest.Session = New-IcTestSession 'icvdmchg'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'vdmadmin.exe' = 'C:\mock\vdmadmin.exe' }
            $ctx.Interactive = $true
            Mock -ModuleName HorizonMaintenance Confirm-IcDestructive { $true }
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult 'Operation completed' }
            Mock -ModuleName HorizonMaintenance Write-IcResult { }
            Invoke-IcVdmAdmin -Option V -ArgumentList @('-e', '-d', 'P', '-m', 'M') -Target 'M' 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Confirm-IcDestructive -Times 1 -Exactly
            Should -Invoke -ModuleName HorizonMaintenance Write-IcResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Changed' }
        }
    }

    It 'runs "-b user *" attached to the console, and never unattended' {
        $global:IcTest.Session = New-IcTestSession 'icvdmb'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'vdmadmin.exe' = 'C:\mock\vdmadmin.exe' }
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }

            $ctx.Interactive = $false
            Invoke-IcVdmAdmin -Option U -ArgumentList @('-u', 'CORP\jo') -AuthArgument @('-b', 'CORP\admin', '*') 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly

            $ctx.Interactive = $true
            Invoke-IcVdmAdmin -Option U -ArgumentList @('-u', 'CORP\jo') -AuthArgument @('-b', 'CORP\admin', '*') 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 1 -Exactly -ParameterFilter {
                $Console -and ($ArgumentList -join ' ') -eq '-U -b CORP\admin * -u CORP\jo'
            }
        }
    }

    It 'fails when vdmadmin answers with usage text' {
        $global:IcTest.Session = New-IcTestSession 'icvdmusage'
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{ 'vdmadmin.exe' = 'C:\mock\vdmadmin.exe' }
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult 'Usage: vdmadmin -U [-b ...]' }
            Mock -ModuleName HorizonMaintenance Write-IcResult { }
            Invoke-IcVdmAdmin -Option U -ArgumentList @('-u', 'CORP\jo') 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Write-IcResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Fail' }
        }
    }
}
