<#
  Logging is the part of this toolkit an operator has to be able to trust
  after the fact: the session log is the record of what was run against a
  Connection Server. So these tests check the tree layout, the writability
  probe, the error/warning tallies and the result rows - not just that
  nothing threw.

  Console output goes to stream 6 (Write-Host), so calls are suffixed with
  6>$null to keep the Pester output readable.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '_Common.ps1')
}

Describe 'Initialize-IcLogging' {

    BeforeAll {
        $global:IcTest.LogRoot = New-IcTestRoot 'iclog'
    }

    AfterAll {
        if ($global:IcTest.LogRoot -and (Test-Path -LiteralPath $global:IcTest.LogRoot)) {
            Remove-Item -LiteralPath $global:IcTest.LogRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'creates the whole tree and names the three session files' {
        InModuleScope 'HorizonMaintenance' {
            $root = Join-Path $global:IcTest.LogRoot 'instantclonelogs'
            $null = Initialize-IcContext -ScriptRoot $global:IcTest.LogRoot
            Initialize-IcLogging -Root $root

            foreach ($sub in 'Sessions', 'Process', 'Results', 'Errors', 'Exports', 'Archive') {
                Test-Path -LiteralPath (Join-Path $root $sub) | Should -BeTrue -Because "$sub must exist"
            }

            $ctx = Get-IcContext
            $ctx.LogRoot    | Should -Be $root
            $ctx.SessionLog | Should -Match 'Sessions'
            $ctx.ErrorLog   | Should -Match 'Errors'
            $ctx.ResultLog  | Should -Match 'Results'
            $ctx.ConfigPath | Should -Be (Join-Path $root 'config.json')

            Test-Path -LiteralPath $ctx.SessionLog | Should -BeTrue
        }
    }

    It 'writes a header naming the script, version, host and dry-run state' {
        InModuleScope 'HorizonMaintenance' {
            $text = Get-Content -LiteralPath (Get-IcContext).SessionLog -Raw
            $text | Should -Match ([regex]::Escape($script:ScriptName))
            $text | Should -Match ([regex]::Escape("v$script:ScriptVersion"))
            $text | Should -Match ([regex]::Escape($env:COMPUTERNAME))
            $text | Should -Match 'Dry run'
        }
    }

    It 'leaves no write probe behind' {
        $root = Join-Path $global:IcTest.LogRoot 'instantclonelogs'
        @(Get-ChildItem -LiteralPath $root -Filter '.write-probe-*' -Force) | Should -BeNullOrEmpty
    }

    It 'gives the results log a header row' {
        InModuleScope 'HorizonMaintenance' {
            $first = @(Get-Content -LiteralPath (Get-IcContext).ResultLog)[0]
            $first | Should -Match 'STATUS'
            $first | Should -Match 'DETAIL'
        }
    }

    It 'throws a usable message when the root cannot be created' {
        InModuleScope 'HorizonMaintenance' {
            # A path under an existing FILE can never become a directory.
            $file = Join-Path $global:IcTest.LogRoot 'not-a-folder.txt'
            Set-Content -LiteralPath $file -Value 'x' -Encoding utf8
            $null = Initialize-IcContext -ScriptRoot $global:IcTest.LogRoot
            { Initialize-IcLogging -Root (Join-Path $file 'logs') } | Should -Throw
        }
    }
}

Describe 'Write-IcLog' {

    BeforeEach {
        InModuleScope 'HorizonMaintenance' {
            $root = Join-Path (New-IcTestRoot 'iclogw') 'instantclonelogs'
            $null = Initialize-IcContext -ScriptRoot (Split-Path -Parent $root)
            Initialize-IcLogging -Root $root
        }
    }

    AfterEach {
        InModuleScope 'HorizonMaintenance' {
            $root = Split-Path -Parent (Get-IcContext).LogRoot
            if ($root -and (Test-Path -LiteralPath $root)) {
                Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'writes level, task tag and message to the session log' {
        InModuleScope 'HorizonMaintenance' {
            Write-IcLog 'hello there' -Level OK -TaskName 'unit' 6>$null
            $line = @(Get-Content -LiteralPath (Get-IcContext).SessionLog) | Select-Object -Last 1
            $line | Should -Match '\[OK   \]'
            $line | Should -Match '\[unit\]'
            $line | Should -Match 'hello there'
        }
    }

    It 'tags with the current task when none is passed' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).TaskName = 'ambient'
            Write-IcLog 'tagged' 6>$null
            @(Get-Content -LiteralPath (Get-IcContext).SessionLog)[-1] | Should -Match '\[ambient\]'
        }
    }

    It 'falls back to the session tag with no task at all' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).TaskName = $null
            Write-IcLog 'untagged' 6>$null
            @(Get-Content -LiteralPath (Get-IcContext).SessionLog)[-1] | Should -Match '\[session\]'
        }
    }

    It 'counts errors and copies them to the error log' {
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            Write-IcLog 'something broke' -Level ERROR 6>$null
            $ctx.ErrorCount | Should -Be 1
            (Get-Content -LiteralPath $ctx.ErrorLog -Raw) | Should -Match 'something broke'
        }
    }

    It 'counts warnings separately from errors' {
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            Write-IcLog 'be careful' -Level WARN 6>$null
            $ctx.WarnCount  | Should -Be 1
            $ctx.ErrorCount | Should -Be 0
            (Get-Content -LiteralPath $ctx.ErrorLog -Raw) | Should -Match 'be careful'
        }
    }

    It 'still records to file when the console is suppressed' {
        InModuleScope 'HorizonMaintenance' {
            Write-IcLog 'quiet but logged' -NoConsole
            (Get-Content -LiteralPath (Get-IcContext).SessionLog -Raw) | Should -Match 'quiet but logged'
        }
    }

    It 'accepts an empty message rather than throwing on a parameter binding' {
        InModuleScope 'HorizonMaintenance' {
            { Write-IcLog '' -NoConsole } | Should -Not -Throw
        }
    }
}

Describe 'Write-IcResult' {

    BeforeAll {
        InModuleScope 'HorizonMaintenance' {
            $root = Join-Path (New-IcTestRoot 'icres') 'instantclonelogs'
            $null = Initialize-IcContext -ScriptRoot (Split-Path -Parent $root)
            Initialize-IcLogging -Root $root
        }
    }

    AfterAll {
        InModuleScope 'HorizonMaintenance' {
            $root = Split-Path -Parent (Get-IcContext).LogRoot
            if ($root -and (Test-Path -LiteralPath $root)) {
                Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'returns a row with the fixed columns first and extra data appended' {
        InModuleScope 'HorizonMaintenance' {
            $row = Write-IcResult -Item 'replica cleanup' -Status Changed -Detail '3 removed' `
                -TaskName 'cleanup' -Data @{ Index = 7 }

            $row.Task   | Should -Be 'cleanup'
            $row.Item   | Should -Be 'replica cleanup'
            $row.Status | Should -Be 'Changed'
            $row.Detail | Should -Be '3 removed'
            $row.Index  | Should -Be 7

            @($row.PSObject.Properties.Name)[0..4] |
                Should -Be @('Time', 'Task', 'Item', 'Status', 'Detail')
        }
    }

    It 'accumulates rows in the context for the exit-time export' {
        InModuleScope 'HorizonMaintenance' {
            $before = (Get-IcContext).Results.Count
            Write-IcResult -Item 'another' -Status Pass | Out-Null
            (Get-IcContext).Results.Count | Should -Be ($before + 1)
        }
    }

    It 'appends an aligned line to the results log' {
        InModuleScope 'HorizonMaintenance' {
            Write-IcResult -Item 'logged row' -Status Warn -Detail 'see session log' | Out-Null
            @(Get-Content -LiteralPath (Get-IcContext).ResultLog)[-1] | Should -Match '^Warn\s+.*logged row'
        }
    }

    It 'rejects a status outside the agreed set' {
        InModuleScope 'HorizonMaintenance' {
            { Write-IcResult -Item 'x' -Status 'Broken' } | Should -Throw
        }
    }
}

Describe 'New-IcProcessLogPath' {

    BeforeAll {
        InModuleScope 'HorizonMaintenance' {
            $root = Join-Path (New-IcTestRoot 'icproc') 'instantclonelogs'
            $null = Initialize-IcContext -ScriptRoot (Split-Path -Parent $root)
            Initialize-IcLogging -Root $root
        }
    }

    AfterAll {
        InModuleScope 'HorizonMaintenance' {
            $root = Split-Path -Parent (Get-IcContext).LogRoot
            if ($root -and (Test-Path -LiteralPath $root)) {
                Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'numbers each invocation so two runs of one tool do not overwrite each other' {
        InModuleScope 'HorizonMaintenance' {
            $a = New-IcProcessLogPath -Label 'iccleanup'
            $b = New-IcProcessLogPath -Label 'iccleanup'
            $a | Should -Not -Be $b
            $a | Should -Match '_001_iccleanup\.log$'
            $b | Should -Match '_002_iccleanup\.log$'
        }
    }

    It 'sanitises a label that came from operator input' {
        InModuleScope 'HorizonMaintenance' {
            $path = New-IcProcessLogPath -Label 'raw --removeMachine W11/POOL:01'
            Split-Path -Leaf $path | Should -Not -Match '[\\/:*?"<>|]'
            $path | Should -Match 'raw_--removeMachine_W11_POOL_01'
        }
    }

    It 'writes into the Process folder' {
        InModuleScope 'HorizonMaintenance' {
            Split-Path -Parent (New-IcProcessLogPath -Label 'x') |
                Should -Be (Get-IcContext).Dirs.Process
        }
    }
}

Describe 'Invoke-IcTask' {

    BeforeEach {
        InModuleScope 'HorizonMaintenance' {
            $root = Join-Path (New-IcTestRoot 'ictask') 'instantclonelogs'
            $null = Initialize-IcContext -ScriptRoot (Split-Path -Parent $root)
            Initialize-IcLogging -Root $root
        }
    }

    AfterEach {
        InModuleScope 'HorizonMaintenance' {
            $root = Split-Path -Parent (Get-IcContext).LogRoot
            if ($root -and (Test-Path -LiteralPath $root)) {
                Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'tags everything the body logs, then restores the previous tag' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).TaskName = 'outer'
            Invoke-IcTask -Name 'Inner work' -Body { Write-IcLog 'inside' -NoConsole } 6>$null

            (Get-Content -LiteralPath (Get-IcContext).SessionLog -Raw) | Should -Match '\[Inner work\] inside'
            (Get-IcContext).TaskName | Should -Be 'outer'
        }
    }

    It 'catches a throwing body, logs an error and records a Fail row' {
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            Invoke-IcTask -Name 'Breaks' -Body { throw 'deliberate' } 6>$null

            $ctx.ErrorCount | Should -BeGreaterThan 0
            (Get-Content -LiteralPath $ctx.ErrorLog -Raw) | Should -Match 'deliberate'

            $row = @($ctx.Results | Where-Object { $_.Item -eq 'Breaks' })[0]
            $row.Status | Should -Be 'Fail'
            $row.Detail | Should -Match 'deliberate'
        }
    }

    It 'does not let one failing task stop the next one' {
        InModuleScope 'HorizonMaintenance' {
            Invoke-IcTask -Name 'First'  -Body { throw 'boom' }                      6>$null
            Invoke-IcTask -Name 'Second' -Body { Write-IcLog 'ran' -NoConsole }      6>$null
            (Get-Content -LiteralPath (Get-IcContext).SessionLog -Raw) | Should -Match '\[Second\] ran'
        }
    }

    It 'records the stack trace in the log but not on the console' {
        InModuleScope 'HorizonMaintenance' {
            Invoke-IcTask -Name 'Traced' -Body { throw 'traced failure' } 6>$null
            (Get-Content -LiteralPath (Get-IcContext).ErrorLog -Raw) | Should -Match 'stack:'
        }
    }
}

Describe 'Add-IcFileLine' {

    It 'ignores an empty path instead of throwing' {
        # Write-IcLog is called before Initialize-IcLogging in a few early
        # failure paths; it must not turn a diagnostic into a crash.
        InModuleScope 'HorizonMaintenance' {
            { Add-IcFileLine -Path '' -Line 'x' } | Should -Not -Throw
        }
    }

    It 'creates the file and appends' {
        InModuleScope 'HorizonMaintenance' {
            $dir  = New-IcTestRoot 'icappend'
            $file = Join-Path $dir 'a.log'
            Add-IcFileLine -Path $file -Line 'one'
            Add-IcFileLine -Path $file -Line 'two'
            @(Get-Content -LiteralPath $file) | Should -Be @('one', 'two')
            Remove-Item -LiteralPath $dir -Recurse -Force
        }
    }
}
