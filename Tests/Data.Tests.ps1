<#
  Data\*.psd1 loading, and the menu flattening/validation in
  Get-IcMenuDefinition. These are the files an operator is most likely to
  hand-edit, so the failure modes that matter are: a data file that no longer
  parses, a duplicate menu key that silently shadows an item, and a task that
  points at a function nobody wrote.

  Several checks run InModuleScope because the commands they resolve
  (Start-IcMenuLoop, Show-IcSessionSummary) are module-private by design -
  they are menu targets, not part of the public surface.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '_Common.ps1')
}

Describe 'Data files' {

    It 'ships exactly the four data sets the loader requires' {
        $names = Get-ChildItem -LiteralPath $global:IcTest.Data -Filter '*.psd1' -File |
            ForEach-Object BaseName |
            Sort-Object
        @($names) | Should -Be @('defaults', 'menu', 'patterns', 'tools')
    }

    It 'parses <Name>.psd1 as pure data' -ForEach @(
        @{ Name = 'defaults' }
        @{ Name = 'menu' }
        @{ Name = 'patterns' }
        @{ Name = 'tools' }
    ) {
        $table = Get-IcData -Name $Name
        $table | Should -BeOfType ([hashtable])
        $table.Keys.Count | Should -BeGreaterThan 0
    }

    It 'never contains a line that would close an embedded here-string' {
        # build.ps1 embeds each file between @' and '@. A line whose first
        # non-space characters are '@ would truncate the generated script.
        foreach ($file in (Get-ChildItem -LiteralPath $global:IcTest.Data -Filter '*.psd1' -File)) {
            $bad = @(Get-Content -LiteralPath $file.FullName | Where-Object { $_ -match "^\s*'@" })
            $bad.Count | Should -Be 0 -Because "$($file.Name) must stay embeddable"
        }
    }
}

Describe 'defaults.psd1' {

    BeforeAll { $defaults = Get-IcData -Name 'defaults' }

    It 'declares at least one setting' {
        @($defaults.Settings).Count | Should -BeGreaterThan 0
    }

    It 'gives every setting a name and a description' {
        foreach ($s in @($defaults.Settings)) {
            [string]$s.Name        | Should -Not -BeNullOrEmpty
            [string]$s.Description | Should -Not -BeNullOrEmpty
        }
    }

    It 'has no setting that looks like a place to keep a secret' {
        # The toolkit prompts for credentials and holds them in memory only.
        # A password key in the config template would invite someone to fill
        # it in, and config.json is written in clear text.
        $names = @(@($defaults.Settings) | ForEach-Object { [string]$_.Name })
        ($names | Where-Object { $_ -match '(?i)(password|secret|token|apikey|pwd)' }) | Should -BeNullOrEmpty
    }

    It 'becomes the ordered config template' {
        InModuleScope 'HorizonMaintenance' {
            Initialize-IcData -Force
            $script:DefaultConfig.Count | Should -BeGreaterThan 0
            @($script:DefaultConfig.Keys)[0] | Should -Be 'ToolsPath'
            $script:DefaultConfig['LogRetentionDays'] | Should -BeOfType ([int])
        }
    }
}

Describe 'tools.psd1' {

    BeforeAll { $tools = @((Get-IcData -Name 'tools').Tools) }

    It 'lists the utilities the documented procedure needs' {
        $names = @($tools | ForEach-Object { [string]$_.Name })
        $names | Should -Contain 'iccleanup.cmd'
        $names | Should -Contain 'horizondbchk.cmd'
        $names | Should -Contain 'viewdbchk.cmd'
    }

    It 'has an entry for every name Get-IcDbChkTool looks for' {
        # A name missing here is never put in the inventory, so the utility
        # would read as NOT FOUND even when it is sitting in tools\bin.
        InModuleScope 'HorizonMaintenance' {
            $known = @($script:KnownTools | ForEach-Object { [string]$_.Name })
            foreach ($name in (Get-IcDbChkToolName)) {
                $known | Should -Contain $name
            }
        }
    }

    It 'gives iccleanup.cmd no help switch' {
        # iccleanup.cmd has no non-interactive help mode. Guessing one makes
        # it connect to vCenter with an argument list it did not expect.
        $ic = $tools | Where-Object { $_.Name -eq 'iccleanup.cmd' }
        @($ic.HelpArgs).Count | Should -Be 0
    }

    It 'publishes the help-argument map keyed by tool name' {
        InModuleScope 'HorizonMaintenance' {
            Initialize-IcData -Force
            $script:ToolHelpArgs.ContainsKey('horizondbchk.cmd') | Should -BeTrue
            @($script:ToolHelpArgs['horizondbchk.cmd']) | Should -Contain '--help'
        }
    }

    It 'marks vdmexport.exe and vdmimport.exe as never launched for help' {
        # Neither has a documented help switch, and a bare run is not documented
        # as harmless, so -? is not guessed.
        foreach ($name in 'vdmexport.exe', 'vdmimport.exe') {
            $t = $tools | Where-Object { $_.Name -eq $name }
            $t.NoHelp | Should -BeTrue
            @($t.HelpArgs).Count | Should -Be 0
        }
        InModuleScope 'HorizonMaintenance' {
            Initialize-IcData -Force
            $script:ToolNoHelp.Contains('vdmexport.exe') | Should -BeTrue
            $script:ToolNoHelp.Contains('VDMIMPORT.EXE') | Should -BeTrue
            $script:ToolNoHelp.Contains('horizondbchk.cmd') | Should -BeFalse
        }
    }
}

Describe 'ConvertFrom-IcDataText' {

    It 'reads a hashtable literal' {
        InModuleScope 'HorizonMaintenance' {
            $t = ConvertFrom-IcDataText -Text "@{ A = 1; B = 'two' }" -Source 'test'
            $t.A | Should -Be 1
            $t.B | Should -Be 'two'
        }
    }

    It 'rejects empty text' {
        InModuleScope 'HorizonMaintenance' {
            { ConvertFrom-IcDataText -Text '  ' -Source 'test' } | Should -Throw '*is empty*'
        }
    }

    It 'rejects text that does not parse' {
        InModuleScope 'HorizonMaintenance' {
            { ConvertFrom-IcDataText -Text '@{ A = ' -Source 'test' } | Should -Throw '*does not parse*'
        }
    }

    It 'rejects text with no hashtable' {
        InModuleScope 'HorizonMaintenance' {
            { ConvertFrom-IcDataText -Text "'just a string'" -Source 'test' } | Should -Throw '*no hashtable*'
        }
    }

    It 'refuses to evaluate an expression' {
        # SafeGetValue yields literals only. This is what makes the embedded
        # copies in the single-file build safe to parse.
        InModuleScope 'HorizonMaintenance' {
            { ConvertFrom-IcDataText -Text '@{ A = (Get-Date) }' -Source 'test' } |
                Should -Throw '*not pure data*'
        }
    }
}

Describe 'Get-IcMenuDefinition' {

    BeforeAll { $menu = Get-IcMenuDefinition }

    It 'flattens every group into Items in display order' {
        $fromSections = @($menu.Sections | ForEach-Object { $_.Items } | ForEach-Object { $_.Key })
        $fromItems    = @($menu.Items | ForEach-Object { $_.Key })
        $fromItems | Should -Be $fromSections
    }

    It 'indexes items by upper-cased key' {
        foreach ($item in $menu.Items) {
            $menu.Keys[$item.Key.ToUpperInvariant()].Text | Should -Be $item.Text
        }
    }

    It 'does not let the quit key collide with an item' {
        $menu.Keys.Contains($menu.QuitKey) | Should -BeFalse
    }

    It 'puts Menu first in the task list' {
        @($menu.TaskNames)[0] | Should -Be 'Menu'
    }

    It 'gives every item with a Task a distinct task name' {
        $taskItems = @($menu.Items | Where-Object { $_.Task } | ForEach-Object { $_.Task })
        @($taskItems | Sort-Object -Unique).Count | Should -Be $taskItems.Count
    }

    It 'aligns the note column against annotated labels only' {
        $annotated = @($menu.Items | Where-Object { $_.Note })
        $widest = (($annotated | ForEach-Object { $_.Text.Length }) | Measure-Object -Maximum).Maximum
        $menu.NoteColumn | Should -Be ($widest + 1)
    }

    It 'caches, and rebuilds on -Force' {
        $again = Get-IcMenuDefinition
        [object]::ReferenceEquals($again, $menu) | Should -BeTrue
        $forced = Get-IcMenuDefinition -Force
        [object]::ReferenceEquals($forced, $menu) | Should -BeFalse
        $forced.Items.Count | Should -Be $menu.Items.Count
    }
}

Describe 'Menu and task commands resolve' {

    # Inside the module, so private menu targets count as resolvable.

    It 'maps every task to a function that exists' {
        InModuleScope 'HorizonMaintenance' {
            $menu = Get-IcMenuDefinition
            foreach ($name in $menu.TaskNames) {
                $command = $menu.Tasks[$name].Command
                Get-Command -Name $command -CommandType Function -ErrorAction Ignore |
                    Should -Not -BeNullOrEmpty -Because "task '$name' calls $command"
            }
        }
    }

    It 'maps every menu item to a function that exists' {
        InModuleScope 'HorizonMaintenance' {
            foreach ($item in (Get-IcMenuDefinition).Items) {
                Get-Command -Name $item.Command -CommandType Function -ErrorAction Ignore |
                    Should -Not -BeNullOrEmpty -Because "menu item $($item.Key) calls $($item.Command)"
            }
        }
    }

    It 'only splats Arguments a command actually accepts' {
        InModuleScope 'HorizonMaintenance' {
            $withArgs = @((Get-IcMenuDefinition).Items | Where-Object { $_.Arguments.Count -gt 0 })
            $withArgs.Count | Should -BeGreaterThan 0 -Because 'item 6 passes -ListOnly'
            foreach ($item in $withArgs) {
                $cmd = Get-Command -Name $item.Command -CommandType Function
                foreach ($key in $item.Arguments.Keys) {
                    $cmd.Parameters.ContainsKey($key) |
                        Should -BeTrue -Because "menu item $($item.Key) splats -$key onto $($item.Command)"
                }
            }
        }
    }
}

Describe 'Get-IcMenuDefinition rejects bad menu data' {

    AfterEach {
        # Every case below replaces $script:IcMenuData in place, so put the
        # real data back before the next test reads it.
        InModuleScope 'HorizonMaintenance' {
            Initialize-IcData -Force
            $null = Get-IcMenuDefinition -Force
        }
    }

    It 'rejects a duplicate key' {
        InModuleScope 'HorizonMaintenance' {
            $script:IcMenuData = @{
                Title = 't'; QuitKey = 'Q'
                Groups = @(
                    @{
                        Title = 'g'
                        Items = @(
                            @{ Key = '1'; Text = 'first';  Command = 'Get-Date' }
                            @{ Key = '1'; Text = 'second'; Command = 'Get-Date' }
                        )
                    }
                )
                Tasks = @(@{ Name = 'Menu'; Command = 'Get-Date' })
            }
            { Get-IcMenuDefinition -Force } | Should -Throw '*is used twice*'
        }
    }

    It 'rejects a key that collides with the quit key' {
        InModuleScope 'HorizonMaintenance' {
            $script:IcMenuData = @{
                Title = 't'; QuitKey = 'Q'
                Groups = @(@{ Title = 'g'; Items = @(@{ Key = 'q'; Text = 'oops'; Command = 'Get-Date' }) })
                Tasks = @(@{ Name = 'Menu'; Command = 'Get-Date' })
            }
            { Get-IcMenuDefinition -Force } | Should -Throw '*collides*'
        }
    }

    It 'rejects an item with no command' {
        InModuleScope 'HorizonMaintenance' {
            $script:IcMenuData = @{
                Title = 't'; QuitKey = 'Q'
                Groups = @(@{ Title = 'g'; Items = @(@{ Key = '1'; Text = 'no command' }) })
                Tasks = @(@{ Name = 'Menu'; Command = 'Get-Date' })
            }
            { Get-IcMenuDefinition -Force } | Should -Throw '*has no Command*'
        }
    }

    It 'rejects a menu with no Menu task' {
        InModuleScope 'HorizonMaintenance' {
            $script:IcMenuData = @{
                Title = 't'; QuitKey = 'Q'
                Groups = @(@{ Title = 'g'; Items = @(@{ Key = '1'; Text = 'x'; Command = 'Get-Date' }) })
                Tasks = @(@{ Name = 'Other'; Command = 'Get-Date' })
            }
            { Get-IcMenuDefinition -Force } | Should -Throw "*no task named 'Menu'*"
        }
    }

    It 'rejects a duplicate task name' {
        InModuleScope 'HorizonMaintenance' {
            $script:IcMenuData = @{
                Title = 't'; QuitKey = 'Q'
                Groups = @(
                    @{
                        Title = 'g'
                        Items = @(
                            @{ Key = '1'; Text = 'x'; Command = 'Get-Date'; Task = 'Twice' }
                        )
                    }
                )
                Tasks = @(
                    @{ Name = 'Menu';  Command = 'Get-Date' }
                    @{ Name = 'Twice'; Command = 'Get-Date' }
                )
            }
            { Get-IcMenuDefinition -Force } | Should -Throw '*declared twice*'
        }
    }

    It 'rejects a menu with no groups' {
        InModuleScope 'HorizonMaintenance' {
            $script:IcMenuData = @{ Title = 't'; QuitKey = 'Q'; Groups = @(); Tasks = @() }
            { Get-IcMenuDefinition -Force } | Should -Throw '*no groups*'
        }
    }
}

Describe 'Get-IcTaskNameCompletion' {

    It 'completes from the task list' {
        InModuleScope 'HorizonMaintenance' {
            Get-IcTaskNameCompletion -WordToComplete 'Db' | Should -Be @('DbChkScan')
        }
    }

    It 'returns every task for an empty word' {
        InModuleScope 'HorizonMaintenance' {
            $all = Get-IcTaskNameCompletion -WordToComplete ''
            $all.Count | Should -Be (Get-IcMenuDefinition).TaskNames.Count
        }
    }

    It 'returns nothing rather than throwing for a word that matches nothing' {
        InModuleScope 'HorizonMaintenance' {
            Get-IcTaskNameCompletion -WordToComplete 'zzz' | Should -BeNullOrEmpty
        }
    }
}
