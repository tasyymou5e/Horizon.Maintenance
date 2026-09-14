<#
  The menu: note substitution, rendering, and dispatch.

  Dispatch comes straight out of menu.psd1, so the thing worth testing is
  that the list an operator reads and the command that actually runs cannot
  drift apart - including the cases where a key is mistyped, a command has
  been renamed out from under the data file, or an item's note refers to a
  utility that is not installed.

  Show-IcMenu, Show-IcBanner, Resolve-IcMenuNote, Start-IcMenuLoop and
  Show-IcSessionSummary are module-private, so most of this runs
  InModuleScope.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '_Common.ps1')

    function global:Get-IcHostLines {
        <#
          Write-Host goes to the information stream in PowerShell 7, so a
          rendered menu can be captured and asserted on rather than eyeballed.
        #>
        param([Parameter(Mandatory)][scriptblock]$Body)
        return @(& $Body 6>&1 | ForEach-Object { [string]$_ })
    }

    function global:Remove-IcTestSession {
        param([string]$Path)
        if ($Path -and (Test-Path -LiteralPath $Path)) {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Resolve-IcMenuNote' {

    BeforeEach { $global:IcTest.Session = New-IcTestSession 'icnote' }
    AfterEach  { Remove-IcTestSession $global:IcTest.Session }

    It 'returns nothing for an item with no note' {
        InModuleScope 'HorizonMaintenance' {
            Resolve-IcMenuNote -Item @{ Note = ''; NoteToken = '' } | Should -Be ''
        }
    }

    It 'returns a plain note unchanged' {
        InModuleScope 'HorizonMaintenance' {
            Resolve-IcMenuNote -Item @{ Note = '(recommended)'; NoteToken = '' } | Should -Be '(recommended)'
        }
    }

    It 'substitutes the installed dbchk utility name' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{ 'horizondbchk.cmd' = 'C:\mock\horizondbchk.cmd' }
            Resolve-IcMenuNote -Item @{ Note = '({0})'; NoteToken = 'DbChkTool' } |
                Should -Be '(horizondbchk.cmd)'
        }
    }

    It 'substitutes the VMware-branded name on an upgraded system' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{ 'viewdbchk.cmd' = 'C:\mock\viewdbchk.cmd' }
            Resolve-IcMenuNote -Item @{ Note = '({0})'; NoteToken = 'DbChkTool' } |
                Should -Be '(viewdbchk.cmd)'
        }
    }

    It 'says NOT FOUND rather than rendering an empty pair of brackets' {
        # "()" beside a menu item reads like a bug in the toolkit; the
        # operator needs to be told the utility is missing.
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{}
            Resolve-IcMenuNote -Item @{ Note = '({0})'; NoteToken = 'DbChkTool' } |
                Should -Be '(NOT FOUND)'
        }
    }

    It 'leaves an unknown token alone instead of formatting it away' {
        InModuleScope 'HorizonMaintenance' {
            Resolve-IcMenuNote -Item @{ Note = '({0})'; NoteToken = 'SomethingElse' } |
                Should -Be '({0})'
        }
    }
}

Describe 'Show-IcMenu' {

    BeforeEach {
        $global:IcTest.Session = New-IcTestSession 'icmenu'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools     = @{ 'horizondbchk.cmd' = 'C:\mock\horizondbchk.cmd' }
            $ctx.ToolsPath = 'C:\mock\Server\tools\bin'
        }
    }

    AfterEach { Remove-IcTestSession $global:IcTest.Session }

    It 'renders every item label in menu.psd1, and the quit text' {
        $rendered = Get-IcHostLines { InModuleScope 'HorizonMaintenance' { Show-IcMenu } }
        $menu     = Get-IcMenuDefinition
        $text     = $rendered -join "`n"

        foreach ($item in $menu.Items) {
            $text | Should -Match ([regex]::Escape($item.Text))
        }
        $text | Should -Match ([regex]::Escape($menu.QuitText))
    }

    It 'renders every key, once each' {
        $rendered = Get-IcHostLines { InModuleScope 'HorizonMaintenance' { Show-IcMenu } }
        foreach ($item in (Get-IcMenuDefinition).Items) {
            $hits = @($rendered | Where-Object { $_ -match ('^\s*' + [regex]::Escape($item.Key) + '\s\s') })
            $hits.Count | Should -Be 1 -Because "key $($item.Key) must be offered exactly once"
        }
    }

    It 'renders every section title' {
        $rendered = Get-IcHostLines { InModuleScope 'HorizonMaintenance' { Show-IcMenu } }
        $text     = $rendered -join "`n"
        foreach ($section in (Get-IcMenuDefinition).Sections) {
            $text | Should -Match ([regex]::Escape($section.Title))
        }
    }

    It 'starts every annotated note at exactly the measured column' {
        # This is the alignment defect that was fixed by measuring the column
        # instead of hard-coding a pad width. The line format is
        # '{0,6}  {1}{2}', so the note begins at 6 + 2 + NoteColumn.
        $resolved = InModuleScope 'HorizonMaintenance' {
            $menu = Get-IcMenuDefinition
            $menu.Items | Where-Object { $_.Note } | ForEach-Object {
                [pscustomobject]@{
                    Key  = $_.Key
                    Text = $_.Text
                    Note = (Resolve-IcMenuNote -Item $_)
                }
            }
        }
        $expected = @($resolved)
        $expected.Count | Should -BeGreaterThan 1

        $rendered = Get-IcHostLines { InModuleScope 'HorizonMaintenance' { Show-IcMenu } }
        $column   = 8 + (Get-IcMenuDefinition).NoteColumn

        foreach ($e in $expected) {
            $line = $rendered |
                Where-Object { $_ -match ('^\s*' + [regex]::Escape($e.Key) + '\s\s') } |
                Select-Object -First 1
            $line | Should -Not -BeNullOrEmpty -Because "item $($e.Key) must appear in the menu"
            $line.IndexOf($e.Note) | Should -Be $column -Because "note for item $($e.Key) must line up"
        }
    }

    It 'shows the resolved dbchk utility name in the menu itself' {
        $rendered = Get-IcHostLines { InModuleScope 'HorizonMaintenance' { Show-IcMenu } }
        ($rendered -join "`n") | Should -Match 'horizondbchk\.cmd'
    }

    It 'says where the logs and tools are, so the operator does not have to ask' {
        $rendered = Get-IcHostLines { InModuleScope 'HorizonMaintenance' { Show-IcMenu } }
        $text     = $rendered -join "`n"
        $text | Should -Match ([regex]::Escape('C:\mock\Server\tools\bin'))
        $text | Should -Match 'instantclonelogs'
    }

    It 'says NOT FOUND for the tools path when discovery failed' {
        InModuleScope 'HorizonMaintenance' { (Get-IcContext).ToolsPath = $null }
        $rendered = Get-IcHostLines { InModuleScope 'HorizonMaintenance' { Show-IcMenu } }
        ($rendered -join "`n") | Should -Match 'NOT FOUND'
    }

    It 'announces dry-run mode, because it changes what the destructive items do' {
        InModuleScope 'HorizonMaintenance' { (Get-IcContext).DryRun = $true }
        $rendered = Get-IcHostLines { InModuleScope 'HorizonMaintenance' { Show-IcMenu } }
        ($rendered -join "`n") | Should -Match '(?i)dry-run'
    }
}

Describe 'Start-IcMenuLoop' {

    BeforeEach {
        $global:IcTest.Session = New-IcTestSession 'icloop'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Tools     = @{ 'horizondbchk.cmd' = 'C:\mock\horizondbchk.cmd' }
            $ctx.ToolsPath = 'C:\mock\Server\tools\bin'
        }
    }

    AfterEach {
        $global:IcMenuAnswers = $null
        Remove-IcTestSession $global:IcTest.Session
    }

    It 'returns immediately on the quit key' {
        # The answer queue is global because the mock body has to reach it
        # from the module's session state.
        $global:IcMenuAnswers = [System.Collections.Queue]::new(@('Q'))
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcLine { $global:IcMenuAnswers.Dequeue() }
            { Start-IcMenuLoop 6>$null } | Should -Not -Throw
            Should -Invoke -ModuleName HorizonMaintenance Read-IcLine -Times 1 -Exactly
        }
    }

    It 'accepts a lower-case key, because nobody holds shift for a menu' {
        $global:IcMenuAnswers = [System.Collections.Queue]::new(@('q'))
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcLine { $global:IcMenuAnswers.Dequeue() }
            { Start-IcMenuLoop 6>$null } | Should -Not -Throw
        }
    }

    It 'runs the command the data file names for the key that was typed' {
        $global:IcMenuAnswers = [System.Collections.Queue]::new(@('1', 'Q'))
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcLine { $global:IcMenuAnswers.Dequeue() }
            Mock -ModuleName HorizonMaintenance Wait-IcKey { }
            Mock -ModuleName HorizonMaintenance Invoke-IcPrereqCheck { }

            (Get-IcMenuDefinition).Keys['1'].Command | Should -Be 'Invoke-IcPrereqCheck'
            Start-IcMenuLoop 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcPrereqCheck -Times 1 -Exactly
        }
    }

    It 'splats the Arguments the data file supplies' {
        # menu.psd1 item 6 and item 7 are the same command; -ListOnly is the
        # only thing that keeps item 6 from being the destructive one.
        $global:IcMenuAnswers = [System.Collections.Queue]::new(@('6', 'Q'))
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcLine { $global:IcMenuAnswers.Dequeue() }
            Mock -ModuleName HorizonMaintenance Wait-IcKey { }
            Mock -ModuleName HorizonMaintenance Invoke-IcCleanupScripted { }

            $item = (Get-IcMenuDefinition).Keys['6']
            $item.Command             | Should -Be 'Invoke-IcCleanupScripted'
            $item.Arguments['ListOnly'] | Should -BeTrue

            Start-IcMenuLoop 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcCleanupScripted -Times 1 -Exactly `
                -ParameterFilter { $ListOnly -eq $true }
        }
    }

    It 'runs the destructive twin with no arguments at all' {
        $global:IcMenuAnswers = [System.Collections.Queue]::new(@('7', 'Q'))
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcLine { $global:IcMenuAnswers.Dequeue() }
            Mock -ModuleName HorizonMaintenance Wait-IcKey { }
            Mock -ModuleName HorizonMaintenance Invoke-IcCleanupScripted { }

            Start-IcMenuLoop 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcCleanupScripted -Times 1 -Exactly `
                -ParameterFilter { -not $ListOnly }
        }
    }

    It 'pauses after an item that asks for it, and not after one that does not' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcLine { $global:IcMenuAnswers.Dequeue() }
            Mock -ModuleName HorizonMaintenance Wait-IcKey { }
            Mock -ModuleName HorizonMaintenance Invoke-IcPrereqCheck { }
            Mock -ModuleName HorizonMaintenance Invoke-IcDbChkMenu { }

            (Get-IcMenuDefinition).Keys['1'].Pause  | Should -BeTrue
            (Get-IcMenuDefinition).Keys['10'].Pause | Should -BeFalse

            $global:IcMenuAnswers = [System.Collections.Queue]::new(@('1', 'Q'))
            Start-IcMenuLoop 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Wait-IcKey -Times 1 -Exactly

            # Item 10 opens its own sub-menu, so a second pause would mean two
            # prompts in a row. The count must not move.
            $global:IcMenuAnswers = [System.Collections.Queue]::new(@('10', 'Q'))
            Start-IcMenuLoop 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Wait-IcKey -Times 1 -Exactly
        }
    }

    It 'warns and re-draws on a key that is not in the menu' {
        $global:IcMenuAnswers = [System.Collections.Queue]::new(@('99', 'Q'))
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcLine { $global:IcMenuAnswers.Dequeue() }
            Start-IcMenuLoop 6>$null
            (Get-IcContext).WarnCount  | Should -BeGreaterThan 0
            (Get-IcContext).ErrorCount | Should -Be 0
            Should -Invoke -ModuleName HorizonMaintenance Read-IcLine -Times 2 -Exactly
        }
    }

    It 'reports a renamed command instead of ending the session' {
        # If menu.psd1 and the function list ever drift, the operator gets a
        # named error and the menu again, not a terminating exception.
        $global:IcMenuAnswers = [System.Collections.Queue]::new(@('1', 'Q'))
        InModuleScope 'HorizonMaintenance' {
            $fake = @{
                Key         = '1'
                Text        = 'Broken item'
                Note        = ''
                NoteToken   = ''
                Command     = 'Invoke-IcCommandThatDoesNotExist'
                Arguments   = @{}
                Destructive = $false
                Pause       = $false
                Task        = ''
                Group       = 'TEST'
            }
            $keys = [ordered]@{ '1' = $fake }
            Mock -ModuleName HorizonMaintenance Get-IcMenuDefinition {
                @{
                    Title      = 'TEST'
                    Subtitle   = 'test'
                    QuitKey    = 'Q'
                    QuitText   = 'Quit'
                    Sections   = @(@{ Title = 'TEST'; Items = @($fake) })
                    Items      = @($fake)
                    Keys       = $keys
                    NoteColumn = 12
                    Tasks      = [ordered]@{}
                    TaskNames  = @()
                }
            }
            Mock -ModuleName HorizonMaintenance Read-IcLine { $global:IcMenuAnswers.Dequeue() }

            { Start-IcMenuLoop 6>$null } | Should -Not -Throw
            (Get-IcContext).ErrorCount | Should -BeGreaterThan 0
        }
    }
}

Describe 'Show-IcBanner' {

    BeforeEach { $global:IcTest.Session = New-IcTestSession 'icbanner' }
    AfterEach  { Remove-IcTestSession $global:IcTest.Session }

    It 'shows the title, subtitle and version' {
        $rendered = Get-IcHostLines { InModuleScope 'HorizonMaintenance' { Show-IcBanner } }
        $menu     = Get-IcMenuDefinition
        $text     = $rendered -join "`n"
        $text | Should -Match ([regex]::Escape($menu.Title))
        $text | Should -Match ([regex]::Escape($menu.Subtitle))
        $text | Should -Match ([regex]::Escape((Get-Module HorizonMaintenance).Version.ToString()))
    }

    It 'prints nothing under -Quiet, which is what the launcher -NoBanner does' {
        # The original read $NoBanner out of its caller's scope; that only
        # worked while everything lived in one file.
        $rendered = Get-IcHostLines { InModuleScope 'HorizonMaintenance' { Show-IcBanner -Quiet } }
        $rendered.Count | Should -Be 0
    }
}

Describe 'Show-IcSessionSummary' {

    BeforeEach { $global:IcTest.Session = New-IcTestSession 'icsummary' }
    AfterEach  { Remove-IcTestSession $global:IcTest.Session }

    It 'says so plainly when nothing ran' {
        $rendered = Get-IcHostLines { InModuleScope 'HorizonMaintenance' { Show-IcSessionSummary } }
        ($rendered -join "`n") | Should -Match 'No results recorded'
    }

    It 'counts each status and lists only what needs attention' {
        Write-IcResult -Item 'thing one'   -Status Pass -Detail 'fine'          6>$null
        Write-IcResult -Item 'thing two'   -Status Pass -Detail 'fine'          6>$null
        Write-IcResult -Item 'thing three' -Status Fail -Detail 'needs a human' 6>$null
        Write-IcResult -Item 'thing four'  -Status Warn -Detail 'look at this'  6>$null

        $text = (Get-IcHostLines { InModuleScope 'HorizonMaintenance' { Show-IcSessionSummary } }) -join "`n"
        $text | Should -Match 'Pass\s+2'
        $text | Should -Match 'Fail\s+1'
        $text | Should -Match 'Warn\s+1'
        $text | Should -Match 'Needs attention'
        $text | Should -Match 'thing three'
        $text | Should -Match 'thing four'
        $text | Should -Not -Match 'thing one'
    }

    It 'always ends with where the logs are' {
        $text = (Get-IcHostLines { InModuleScope 'HorizonMaintenance' { Show-IcSessionSummary } }) -join "`n"
        $text | Should -Match 'session :'
        $text | Should -Match 'results :'
        $text | Should -Match 'errors  :'
        $text | Should -Match 'process :'
    }
}
