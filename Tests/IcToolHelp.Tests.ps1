<#
  Usage-text capture and switch validation.

  Invoke-IcTool is mocked throughout: these tests are about what this layer
  asks for and what it concludes, not about launching anything. The fixtures
  are the real usage text from both utilities, so a switch that stops being
  recognised here would stop being recognised on a Connection Server too.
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

Describe 'Get-IcToolHelp' {

    BeforeEach {
        $global:IcTest.Session = New-IcTestSession 'ichelp'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.ToolsPath = 'C:\mock\Server\tools\bin'
            $ctx.Tools = @{
                'iccleanup.cmd'    = 'C:\mock\Server\tools\bin\iccleanup.cmd'
                'horizondbchk.cmd' = 'C:\mock\Server\tools\bin\horizondbchk.cmd'
            }
        }
    }

    AfterEach {
        $path = $global:IcTest.Session
        if ($path -and (Test-Path -LiteralPath $path)) {
            Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'captures the usage text and then answers from cache' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-IcTool {
                New-IcToolResult (Get-IcFixture 'horizondbchk-help.txt')
            }

            $first  = Get-IcToolHelp -ToolName 'horizondbchk.cmd' 6>$null
            $second = Get-IcToolHelp -ToolName 'horizondbchk.cmd' 6>$null

            $first  | Should -Match '--scanMachines'
            $second | Should -Be $first
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 1 -Exactly
        }
    }

    It 'runs the utility again for -Refresh' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-IcTool {
                New-IcToolResult (Get-IcFixture 'horizondbchk-help.txt')
            }

            Get-IcToolHelp -ToolName 'horizondbchk.cmd' 6>$null | Out-Null
            Get-IcToolHelp -ToolName 'horizondbchk.cmd' -Refresh 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 2 -Exactly
        }
    }

    It 'sends the documented help switch to horizondbchk.cmd' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-IcTool {
                New-IcToolResult (Get-IcFixture 'horizondbchk-help.txt')
            }
            Get-IcToolHelp -ToolName 'horizondbchk.cmd' 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 1 -Exactly `
                -ParameterFilter { $ArgumentList -contains '--help' }
        }
    }

    It 'sends no arguments at all to iccleanup.cmd' {
        # tools.psd1 gives iccleanup.cmd an empty HelpArgs on purpose: it has
        # no non-interactive help switch, and an unrecognised argument can
        # still make it connect to vCenter. Passing --help here would be a
        # real-world side effect, so it is worth asserting.
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-IcTool {
                New-IcToolResult (Get-IcFixture 'iccleanup-help.txt')
            }
            Get-IcToolHelp -ToolName 'iccleanup.cmd' 6>$null | Out-Null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 1 -Exactly `
                -ParameterFilter { $ArgumentList.Count -eq 0 }
        }
    }

    It 'warns, returns empty and caches that when the utility is not installed' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult 'should not run' }

            $text = Get-IcToolHelp -ToolName 'lmvutil.cmd' 6>$null
            $text | Should -BeNullOrEmpty
            (Get-IcContext).WarnCount | Should -BeGreaterThan 0
            (Get-IcContext).HelpCache.ContainsKey('lmvutil.cmd') | Should -BeTrue
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly
        }
    }

    It 'never launches a utility marked NoHelp' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools['vdmexport.exe'] = 'C:\mock\Server\tools\bin\vdmexport.exe'
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult 'should not run' }

            Get-IcToolHelp -ToolName 'vdmexport.exe' 6>$null | Should -Be ''
            Get-IcToolHelp -ToolName 'vdmexport.exe' -Refresh 6>$null | Should -Be ''
            (Get-IcContext).WarnCount | Should -Be 0
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcTool -Times 0 -Exactly
        }
    }

    It 'warns when the utility runs but prints nothing usable' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { New-IcToolResult '' }
            Get-IcToolHelp -ToolName 'horizondbchk.cmd' 6>$null | Should -BeNullOrEmpty
            (Get-IcContext).WarnCount | Should -BeGreaterThan 0
        }
    }
}

Describe 'Test-IcToolFlag' {

    BeforeEach {
        $global:IcTest.Session = New-IcTestSession 'icflag'
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{ 'horizondbchk.cmd' = 'C:\mock\horizondbchk.cmd' }
        }
    }

    AfterEach {
        $path = $global:IcTest.Session
        if ($path -and (Test-Path -LiteralPath $path)) {
            Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'accepts <Flag>, which the usage text does mention' -ForEach @(
        @{ Flag = '--scanMachines' }
        @{ Flag = '--removeMachine' }
        @{ Flag = '--desktopName' }
        @{ Flag = '--limit' }
        @{ Flag = '--force' }
        @{ Flag = '--help' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Flag = $Flag } {
            param($Flag)
            Mock -ModuleName HorizonMaintenance Get-IcToolHelp { Get-IcFixture 'horizondbchk-help.txt' }
            Test-IcToolFlag -ToolName 'horizondbchk.cmd' -Flag @($Flag) 6>$null | Should -BeTrue
        }
    }

    It 'refuses a switch the usage text does not mention, in a non-interactive session' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcToolHelp { Get-IcFixture 'horizondbchk-help.txt' }
            (Get-IcContext).Interactive = $false

            Test-IcToolFlag -ToolName 'horizondbchk.cmd' -Flag @('--purgeEverything') 6>$null |
                Should -BeFalse
            (Get-IcContext).WarnCount | Should -BeGreaterThan 0
        }
    }

    It 'names every unrecognised switch in one warning, not just the first' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcToolHelp { Get-IcFixture 'horizondbchk-help.txt' }
            $logged = [System.Collections.Generic.List[string]]::new()
            Mock -ModuleName HorizonMaintenance Write-IcLog { $logged.Add([string]$Message) }

            Test-IcToolFlag -ToolName 'horizondbchk.cmd' -Flag @('--scanMachines', '--nope', '--alsoNope') |
                Should -BeFalse

            $joined = $logged -join "`n"
            $joined | Should -Match '--nope'
            $joined | Should -Match '--alsoNope'
            $joined | Should -Not -Match '--scanMachines'
        }
    }

    It 'lets the command through when there is no usage text to check against' {
        # No help means no evidence either way. Blocking here would make the
        # toolkit useless against a build whose utilities print nothing.
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcToolHelp { '' }
            Test-IcToolFlag -ToolName 'horizondbchk.cmd' -Flag @('--anything') 6>$null | Should -BeTrue
        }
    }

    It 'asks the operator when a switch is missing and somebody is watching' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcToolHelp { Get-IcFixture 'horizondbchk-help.txt' }
            Mock -ModuleName HorizonMaintenance Test-IcInteractive { $true }
            Mock -ModuleName HorizonMaintenance Read-IcYesNo { $true }

            Test-IcToolFlag -ToolName 'horizondbchk.cmd' -Flag @('--nope') 6>$null | Should -BeTrue
            Should -Invoke -ModuleName HorizonMaintenance Read-IcYesNo -Times 1 -Exactly
        }
    }
}

Describe 'Resolve-IcFlagSpelling' {

    BeforeEach { $global:IcTest.Session = New-IcTestSession 'icspell' }

    AfterEach {
        $path = $global:IcTest.Session
        if ($path -and (Test-Path -LiteralPath $path)) {
            Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'takes the exact spelling out of the usage text' {
        # The real call site, from Get-IcVcArgumentList.
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcToolHelp { Get-IcFixture 'iccleanup-help.txt' }
            $spell = @{
                ToolName = 'iccleanup.cmd'
                Regex    = '(?i)(-{1,2}skip[Cc]?[a-zA-Z]*)'
                Fallback = '-skipCertVerification'
            }
            Resolve-IcFlagSpelling @spell 6>$null | Should -Be '-skipCertVeri'
        }
    }

    It 'falls back to the documented spelling when the usage text says nothing' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcToolHelp { 'Usage: something else entirely' }
            $spell = @{
                ToolName = 'iccleanup.cmd'
                Regex    = '(?i)(-{1,2}skip[Cc]?[a-zA-Z]*)'
                Fallback = '-skipCertVeri'
            }
            Resolve-IcFlagSpelling @spell 6>$null | Should -Be '-skipCertVeri'
        }
    }

    It 'falls back when there is no usage text at all' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcToolHelp { '' }
            Resolve-IcFlagSpelling -ToolName 'iccleanup.cmd' -Regex '(?i)(-x)' -Fallback '-fallback' 6>$null |
                Should -Be '-fallback'
        }
    }
}
