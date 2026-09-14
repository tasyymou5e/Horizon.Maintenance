<#
  Parent VM / ESXi host maintenance: host-list parsing, IcMaint.cmd argument
  building, host selection from a PowerCLI report, and the batch runner.

  Invoke-IcTool is mocked: nothing here launches IcMaint.cmd.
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

Describe 'ConvertTo-IcHostNameList' {

    BeforeAll { $global:IcTest.Session = New-IcTestSession 'icpvm' }
    AfterAll {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'splits, drops comments and IP addresses, and de-duplicates without regard to case' {
        InModuleScope 'HorizonMaintenance' {
            $text = "esx01.lab.local, esx02.lab.local`r`n# a comment line`r`n10.0.0.5 ESX01.lab.local;esx03  # trailing"
            $list = @(ConvertTo-IcHostNameList -Text $text 6>$null)
            ($list -join '|') | Should -Be 'esx01.lab.local|esx02.lab.local|esx03'
        }
    }

    It 'returns an empty list for blank text' {
        InModuleScope 'HorizonMaintenance' {
            @(ConvertTo-IcHostNameList -Text '' 6>$null).Count | Should -Be 0
        }
    }
}

Describe 'Get-IcIcMaintArgumentList' {

    It 'builds the documented required options in order' {
        InModuleScope 'HorizonMaintenance' {
            $a = Get-IcIcMaintArgumentList -VCenter 'vc01.lab.local' -User 'administrator@vsphere.local' -HostName 'esx01.lab.local' -Mode 'on'
            ($a -join ' ') | Should -Be '-vc vc01.lab.local -uid administrator@vsphere.local -hostName esx01.lab.local -maintenance ON'
        }
    }

    It 'adds -skipCertVeri only when asked and never a password option' {
        InModuleScope 'HorizonMaintenance' {
            $a = Get-IcIcMaintArgumentList -VCenter 'vc' -User 'u' -HostName 'h' -Mode OFF -SkipCertVeri
            $a[-1] | Should -BeExactly '-skipCertVeri'
            ($a -join ' ') | Should -Not -Match '(?i)pass'
        }
    }
}

Describe 'Select-IcParentVmHost' {

    BeforeAll { $global:IcTest.Session = New-IcTestSession 'icpvmsel' }
    AfterAll {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    BeforeEach {
        $global:IcTest.Report = @(
            [pscustomobject]@{ Cluster = 'A'; Host = 'h1'; ConnectionState = 'Connected'; ParentVmCount = 2; InstantCloneMaintenance = ''; ClusterSkipMaintenance = '' }
            [pscustomobject]@{ Cluster = 'A'; Host = 'h2'; ConnectionState = 'Connected'; ParentVmCount = 0; InstantCloneMaintenance = '2'; ClusterSkipMaintenance = '' }
            [pscustomobject]@{ Cluster = 'A'; Host = 'h3'; ConnectionState = 'Maintenance'; ParentVmCount = 1; InstantCloneMaintenance = '0'; ClusterSkipMaintenance = '' }
            [pscustomobject]@{ Cluster = 'B'; Host = 'h4'; ConnectionState = 'Connected'; ParentVmCount = 3; InstantCloneMaintenance = '1'; ClusterSkipMaintenance = '1' }
        )
    }

    It 'ON keeps connected hosts with parent VMs' {
        InModuleScope 'HorizonMaintenance' {
            (@(Select-IcParentVmHost -Report $global:IcTest.Report -Mode ON 6>$null) -join ',') | Should -Be 'h1'
        }
    }

    It 'ON -IncludeEmpty also keeps connected hosts without parent VMs' {
        InModuleScope 'HorizonMaintenance' {
            (@(Select-IcParentVmHost -Report $global:IcTest.Report -Mode ON -IncludeEmpty 6>$null) -join ',') | Should -Be 'h1,h2'
        }
    }

    It 'OFF keeps hosts whose maintenance annotation is set, and skips opted-out clusters' {
        InModuleScope 'HorizonMaintenance' {
            (@(Select-IcParentVmHost -Report $global:IcTest.Report -Mode OFF 6>$null) -join ',') | Should -Be 'h2'
        }
    }
}

Describe 'Invoke-IcIcMaintBatch' {

    AfterEach {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'runs nothing under -DryRun' {
        $global:IcTest.Session = New-IcTestSession 'icpvmdry' -DryRun
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{ 'IcMaint.cmd' = 'C:\mock\IcMaint.cmd' }
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            $s = Invoke-IcIcMaintBatch -VCenter vc -User u -HostName @('h1', 'h2') -Mode ON 6>$null
            $s.NotRun | Should -Be 2
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly
        }
    }

    It 'runs nothing unattended' {
        $global:IcTest.Session = New-IcTestSession 'icpvmna'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'IcMaint.cmd' = 'C:\mock\IcMaint.cmd' }
            $ctx.Interactive = $false
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            $s = Invoke-IcIcMaintBatch -VCenter vc -User u -HostName @('h1') -Mode OFF 6>$null
            $s.NotRun | Should -Be 1
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly
        }
    }

    It 'runs each host attached to the console' {
        $global:IcTest.Session = New-IcTestSession 'icpvmok'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'IcMaint.cmd' = 'C:\mock\IcMaint.cmd' }
            $ctx.Interactive = $true
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult }
            $s = Invoke-IcIcMaintBatch -VCenter vc -User u -HostName @('h1', 'h2') -Mode ON -SkipCertVeri 6>$null
            $s.Succeeded | Should -Be 2
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 2 -Exactly -ParameterFilter {
                $Console -and ($ArgumentList -join ' ') -match '^-vc vc -uid u -hostName h[12] -maintenance ON -skipCertVeri$'
            }
        }
    }

    It 'stops after a failure when the operator says no' {
        $global:IcTest.Session = New-IcTestSession 'icpvmfail'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools = @{ 'IcMaint.cmd' = 'C:\mock\IcMaint.cmd' }
            $ctx.Interactive = $true
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult -ExitCode 1 }
            Mock -ModuleName HorizonMaintenance Read-IcYesNo { $false }
            $s = Invoke-IcIcMaintBatch -VCenter vc -User u -HostName @('h1', 'h2', 'h3') -Mode ON 6>$null
            $s.Failed | Should -Be 1
            $s.NotRun | Should -Be 2
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 1 -Exactly
        }
    }
}
