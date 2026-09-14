<#
  Horizon Advisor launcher: argument rules (never a password), locating the
  script without extracting the download, and the report filter.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '_Common.ps1')
}

Describe 'Get-IcAdvisorArgumentList' {

    It 'builds a server pre-check' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcAdvisorArgumentList -Validation server -TargetHorizonVersion 2603) -join ' ' |
                Should -Be '-Flow precheck -Validation server -TargetHorizonVersion 2603'
        }
    }

    It 'needs no target version for ldap' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcAdvisorArgumentList -Validation ldap) -join ' ' | Should -Be '-Flow precheck -Validation ldap'
        }
    }

    It 'refuses a validation without its required values' {
        InModuleScope 'HorizonMaintenance' {
            { Get-IcAdvisorArgumentList -Validation server } | Should -Throw '*TargetHorizonVersion*'
            { Get-IcAdvisorArgumentList -Validation activedirectory -TargetHorizonVersion 2603 } | Should -Throw '*AdFqdn*'
            { Get-IcAdvisorArgumentList -Validation vcenter -TargetHorizonVersion 2603 -VCenterFqdn vc } | Should -Throw '*VCenterVersion*'
        }
    }

    It 'builds an all pre-check with every value and never a password' {
        InModuleScope 'HorizonMaintenance' {
            $a = Get-IcAdvisorArgumentList -Validation all -TargetHorizonVersion 2603 -AdFqdn corp.local `
                                           -VCenterFqdn vc.corp.local -VCenterVersion 8.0.3 `
                                           -HorizonAdminUsername admin -HorizonDomain CORP -AcceptSelfSignedCertificate
            ($a -join ' ') | Should -Be ('-Flow precheck -Validation all -TargetHorizonVersion 2603 -AdFqdn corp.local ' +
                                         '-VCenterFqdn vc.corp.local -VCenterVersion 8.0.3 -HorizonAdminUsername admin ' +
                                         '-HorizonDomain CORP -AcceptSelfSignedCertificate')
            ($a -join ' ') | Should -Not -Match '(?i)password'
        }
    }

    It 'returns only -Help for help' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcAdvisorArgumentList -Help -Validation all) -join ' ' | Should -Be '-Help'
        }
    }

    It 'runs the script with -File and no execution policy bypass' {
        InModuleScope 'HorizonMaintenance' {
            $a = Get-IcAdvisorShellArgument -ScriptPath 'C:\x\Start-HorizonAdvisor.ps1' -ArgumentList @('-Help')
            ($a -join ' ') | Should -Be '-NoProfile -File C:\x\Start-HorizonAdvisor.ps1 -Help'
            ($a -join ' ') | Should -Not -Match '(?i)bypass|ExecutionPolicy'
        }
    }
}

Describe 'Find-IcAdvisorScript and Get-IcAdvisorReport' {

    BeforeEach {
        $global:IcTest.Session = New-IcTestSession 'icadv'
        $global:IcTest.Scratch = New-IcTestRoot 'icadvfiles'
    }

    AfterEach {
        foreach ($p in @($global:IcTest.Session, $global:IcTest.Scratch)) {
            if ($p -and (Test-Path -LiteralPath $p)) { Remove-Item -LiteralPath $p -Recurse -Force -ErrorAction SilentlyContinue }
        }
    }

    It 'finds the script one folder down' {
        $sub = New-Item -ItemType Directory -Path (Join-Path $global:IcTest.Scratch 'Omnissa-Horizon-Advisor-2603')
        Set-Content -LiteralPath (Join-Path $sub.FullName 'Start-HorizonAdvisor.ps1') -Value '# stub'
        InModuleScope 'HorizonMaintenance' {
            $r = Find-IcAdvisorScript -Candidate @('', $global:IcTest.Scratch)
            $r.Path | Should -BeLike '*Omnissa-Horizon-Advisor-2603\Start-HorizonAdvisor.ps1'
        }
    }

    It 'accepts the script file itself' {
        $file = Join-Path $global:IcTest.Scratch 'Start-HorizonAdvisor.ps1'
        Set-Content -LiteralPath $file -Value '# stub'
        InModuleScope 'HorizonMaintenance' {
            (Find-IcAdvisorScript -Candidate @(Join-Path $global:IcTest.Scratch 'Start-HorizonAdvisor.ps1')).Path |
                Should -BeLike '*Start-HorizonAdvisor.ps1'
        }
    }

    It 'reports an unextracted zip and leaves it alone' {
        $zip = Join-Path $global:IcTest.Scratch 'Omnissa-Horizon-Advisor-2603-8.18.0.zip'
        Set-Content -LiteralPath $zip -Value 'not really a zip'
        InModuleScope 'HorizonMaintenance' {
            $r = Find-IcAdvisorScript -Candidate @($global:IcTest.Scratch)
            $r.Path | Should -BeNullOrEmpty
            $r.Zip | Should -BeLike '*Horizon-Advisor*.zip'
            @(Get-ChildItem -LiteralPath $global:IcTest.Scratch).Count | Should -Be 1
        }
    }

    It 'lists only pre-check reports, newest first, and honours -Since' {
        $old = Join-Path $global:IcTest.Scratch 'Horizon_PreCheck_Report_old.html'
        $new = Join-Path $global:IcTest.Scratch 'server-Precheck_Report.txt'
        Set-Content -LiteralPath $old -Value 'a'
        Set-Content -LiteralPath $new -Value 'b'
        Set-Content -LiteralPath (Join-Path $global:IcTest.Scratch 'HorizonAdvisor.log') -Value 'c'
        (Get-Item -LiteralPath $old).LastWriteTime = (Get-Date).AddDays(-2)
        InModuleScope 'HorizonMaintenance' {
            $all = @(Get-IcAdvisorReport -Path $global:IcTest.Scratch)
            $all.Count | Should -Be 2
            $all[0].Name | Should -Be 'server-Precheck_Report.txt'
            @(Get-IcAdvisorReport -Path $global:IcTest.Scratch -Since (Get-Date).AddDays(-1)).Count | Should -Be 1
            @(Get-IcAdvisorReport -Path (Join-Path $global:IcTest.Scratch 'missing')).Count | Should -Be 0
        }
    }
}
