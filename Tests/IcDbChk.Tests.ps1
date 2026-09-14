<#
  horizondbchk runner and the fixed scan preset:

    horizondbchk.cmd --scanMachines --limit 1000 --force --verbose

  Invoke-IcTool is mocked except in the console-mode test, where the process
  launcher Start-IcExternalProcess is mocked instead.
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

Describe 'horizondbchk scan preset' {

    BeforeEach {
        $global:IcTest.Session = New-IcTestSession 'icdbchk'
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{ 'horizondbchk.cmd' = 'C:\mock\horizondbchk.cmd' }
            Mock -ModuleName HorizonMaintenance Test-IcToolFlag { $true }
            Mock -ModuleName HorizonMaintenance Confirm-IcDestructive { $true }
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult 'Found 0 machine(s) with errors' }
        }
    }

    AfterEach {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'uses exactly --limit 1000 --force --verbose' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcDbChkScanPresetArgument) -join ' ' | Should -BeExactly '--limit 1000 --force --verbose'
        }
    }

    It 'sends the documented command line and nothing else' {
        InModuleScope 'HorizonMaintenance' {
            Invoke-IcDbChkScanPreset 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 1 -Exactly -ParameterFilter {
                ($ArgumentList -join ' ') -ceq '--scanMachines --limit 1000 --force --verbose' -and
                $FilePath -eq 'C:\mock\horizondbchk.cmd' -and
                -not $StdInLines
            }
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly -ParameterFilter {
                $ArgumentList -contains '--noErrorCheck'
            }
        }
    }

    It 'asks for the typed confirmation and logs the command' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Write-IcLog { }
            Invoke-IcDbChkScanPreset 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Confirm-IcDestructive -Times 1 -Exactly -ParameterFilter {
                $Action -eq 'horizondbchk.cmd --scanMachines --limit 1000 --force --verbose' -and $Target -eq 'all pools'
            }
            Should -Invoke -ModuleName HorizonMaintenance Write-IcLog -Times 1 -Exactly -ParameterFilter {
                $Message -eq 'Command: horizondbchk.cmd --scanMachines --limit 1000 --force --verbose'
            }
        }
    }

    It 'sends nothing when the confirmation is refused' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Confirm-IcDestructive { $false }
            Invoke-IcDbChkScanPreset 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly
        }
    }

    It 'records a clean scan as Pass' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Write-IcResult { }
            Invoke-IcDbChk -Operation '--scanMachines' -ExtraArgs @('--limit', '1000') -Destructive 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Write-IcResult -Times 1 -Exactly -ParameterFilter { $Status -eq 'Pass' }
        }
    }

    It 'answers prompts with the whole word yes' {
        InModuleScope 'HorizonMaintenance' {
            Invoke-IcDbChk -Operation '--removeMachine' -ExtraArgs @('--desktopName', 'P', '--machineName', 'M') -Destructive -AutoAnswerYes 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 1 -Exactly -ParameterFilter {
                $StdInLines.Count -eq 5 -and @($StdInLines | Where-Object { $_ -cne 'yes' }).Count -eq 0
            }
        }
    }
}

Describe 'Console-mode tool runs' {

    BeforeEach {
        $global:IcTest.Session = New-IcTestSession 'icconsole'
        $global:IcTest.Tool = Join-Path $global:IcTest.Session 'IcMaint.cmd'
        Set-Content -LiteralPath $global:IcTest.Tool -Value '@echo off'
    }

    AfterEach {
        if ($global:IcTest.Session) { Remove-Item -LiteralPath $global:IcTest.Session -Recurse -Force -ErrorAction SilentlyContinue }
    }

    It 'quotes arguments the way the C runtime parses them' {
        InModuleScope 'HorizonMaintenance' {
            ConvertTo-IcCommandLine -ArgumentList @('-vc', 'vc01', '-uid', 'a b') | Should -Be '-vc vc01 -uid "a b"'
        }
    }

    It 'hands the process the console and captures nothing' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Start-IcExternalProcess { 0 }
            $r = Invoke-IcTool -Console -Label 'icmaint_on_h1' -FilePath $global:IcTest.Tool -ArgumentList @('-vc', 'vc01', '-hostName', 'h1') 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Start-IcExternalProcess -Times 1 -Exactly -ParameterFilter {
                $ArgumentLine -eq '-vc vc01 -hostName h1'
            }
            $r.Succeeded | Should -BeTrue
            @($r.Output).Count | Should -Be 0
        }
    }
}
