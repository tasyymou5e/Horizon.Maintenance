<#
  Tool discovery and inventory.

  These run on a build machine, not a Connection Server, so the tests build a
  fake <root>\Server\tools\bin and point the toolkit at it with -Override.
  That covers the code an operator actually depends on: the override wins,
  HorizonRoot is derived from it, the inventory reports only what is really
  there, and Get-IcDbChkTool picks the Omnissa name before the VMware one.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '_Common.ps1')

    function global:New-IcFakeToolsTree {
        <#
          <temp>\Horizon\Server\tools\bin containing the named stubs.
          Returns the temp folder.
        #>
        param([string[]]$Tool = @('iccleanup.cmd', 'horizondbchk.cmd'))
        $temp = New-IcTestRoot 'ictools'
        $bin  = Join-Path $temp 'Horizon\Server\tools\bin'
        New-Item -ItemType Directory -Path $bin -Force | Out-Null
        foreach ($t in $Tool) {
            Set-Content -LiteralPath (Join-Path $bin $t) -Value '@echo off' -Encoding ascii
        }
        return $temp
    }
}

Describe 'Test-IcElevated' {

    It 'answers with a boolean and never throws' {
        InModuleScope 'HorizonMaintenance' {
            # Should -Not -Throw runs its scriptblock in a scope of its own, so
            # an assignment inside it never reaches this line. Assert the two
            # properties with two separate calls instead.
            { Test-IcElevated } | Should -Not -Throw
            Test-IcElevated | Should -BeOfType ([bool])
        }
    }
}

Describe 'Get-IcRootFromToolsPath' {

    # This arithmetic was wrong once: two Split-Path -Parent calls land on
    # <root>\Server, and Invoke-IcPrereqCheck then looks for the bundled JRE
    # one level too deep. Find-IcHorizonRoot defines HorizonRoot as the folder
    # that contains Server, and this has to match it.
    It 'strips Server\tools\bin to leave the install root' -ForEach @(
        @{
            Bin  = 'C:\Program Files\Omnissa\Horizon\Server\tools\bin'
            Root = 'C:\Program Files\Omnissa\Horizon'
        }
        @{
            Bin  = 'C:\Program Files\VMware\VMware View\Server\tools\bin'
            Root = 'C:\Program Files\VMware\VMware View'
        }
        @{ Bin = 'D:\Horizon\Server\tools\bin'; Root = 'D:\Horizon' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Bin = $Bin; Root = $Root } {
            param($Bin, $Root)
            Get-IcRootFromToolsPath -ToolsPath $Bin | Should -Be $Root
        }
    }
}

Describe 'Resolve-IcToolsPath' {

    BeforeEach {
        $global:IcTest.Session = New-IcTestSession 'icdisc'
        $global:IcTest.Fake    = New-IcFakeToolsTree
        InModuleScope 'HorizonMaintenance' { Import-IcConfig 6>$null }
    }

    AfterEach {
        foreach ($key in 'Session', 'Fake') {
            $path = $global:IcTest[$key]
            if ($path -and (Test-Path -LiteralPath $path)) {
                Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'takes the override and derives the install root that owns it' {
        InModuleScope 'HorizonMaintenance' {
            $bin = Join-Path $global:IcTest.Fake 'Horizon\Server\tools\bin'
            Resolve-IcToolsPath -Override $bin 6>$null | Should -BeTrue

            $ctx = Get-IcContext
            $ctx.ToolsPath   | Should -Be $bin
            $ctx.HorizonRoot | Should -Be (Join-Path $global:IcTest.Fake 'Horizon')
        }
    }

    It 'prefers the override over a stale path in the saved config' {
        InModuleScope 'HorizonMaintenance' {
            $bin = Join-Path $global:IcTest.Fake 'Horizon\Server\tools\bin'
            (Get-IcContext).Config['ToolsPath'] = 'C:\does\not\exist'
            Resolve-IcToolsPath -Override $bin 6>$null | Should -BeTrue
            (Get-IcContext).ToolsPath | Should -Be $bin
        }
    }

    It 'falls back to the saved config path when there is no override' {
        InModuleScope 'HorizonMaintenance' {
            $bin = Join-Path $global:IcTest.Fake 'Horizon\Server\tools\bin'
            (Get-IcContext).Config['ToolsPath'] = $bin
            Resolve-IcToolsPath 6>$null | Should -BeTrue
            (Get-IcContext).ToolsPath | Should -Be $bin
        }
    }

    It 'reports failure rather than prompting when nothing is found and nobody is watching' {
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Config['ToolsPath'] = 'C:\does\not\exist'
            $ctx.Interactive = $false

            Mock -ModuleName HorizonMaintenance Find-IcHorizonRoot { $null }
            Mock -ModuleName HorizonMaintenance Test-IcInteractive { $false }

            Resolve-IcToolsPath 6>$null | Should -BeFalse
            $ctx.ErrorCount | Should -BeGreaterThan 0
        }
    }
}

Describe 'Update-IcToolInventory' {

    AfterEach {
        foreach ($key in 'Session', 'Fake') {
            $path = $global:IcTest[$key]
            if ($path -and (Test-Path -LiteralPath $path)) {
                Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'records only the utilities that are really present' {
        $global:IcTest.Session = New-IcTestSession 'icinv'
        $global:IcTest.Fake    = New-IcFakeToolsTree -Tool @('iccleanup.cmd', 'horizondbchk.cmd')

        InModuleScope 'HorizonMaintenance' {
            Import-IcConfig 6>$null
            $bin = Join-Path $global:IcTest.Fake 'Horizon\Server\tools\bin'
            Resolve-IcToolsPath -Override $bin 6>$null | Should -BeTrue
            Update-IcToolInventory 6>$null

            $tools = (Get-IcContext).Tools
            $tools.Count | Should -Be 2
            $tools.ContainsKey('iccleanup.cmd')    | Should -BeTrue
            $tools.ContainsKey('horizondbchk.cmd') | Should -BeTrue
            $tools.ContainsKey('viewdbchk.cmd')    | Should -BeFalse
            Test-Path -LiteralPath $tools['iccleanup.cmd'] | Should -BeTrue
        }
    }

    It 'finds horizonDbcheck.cmd in Server\Tools\Bin, whatever the casing' {
        # The name and casing reported for a 2603 Connection Server.
        $global:IcTest.Session = New-IcTestSession 'icinv3'
        $global:IcTest.Fake    = New-IcFakeToolsTree -Tool @('horizonDbcheck.cmd')

        InModuleScope 'HorizonMaintenance' {
            Import-IcConfig 6>$null
            $bin = Join-Path $global:IcTest.Fake 'Horizon\Server\Tools\Bin'
            Resolve-IcToolsPath -Override $bin 6>$null | Should -BeTrue
            Update-IcToolInventory 6>$null

            (Get-IcContext).Tools.ContainsKey('horizondbcheck.cmd') | Should -BeTrue
            Get-IcDbChkTool | Should -Be 'horizondbcheck.cmd'
        }
    }

    It 'empties the inventory when there is no tools path at all' {
        $global:IcTest.Session = New-IcTestSession 'icinv2'
        $global:IcTest.Fake    = $null

        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.ToolsPath = $null
            $ctx.Tools     = @{ 'stale.cmd' = 'C:\old\stale.cmd' }
            Update-IcToolInventory 6>$null
            $ctx.Tools.Count | Should -Be 0
        }
    }
}

Describe 'Get-IcDbChkTool' {

    AfterEach {
        $path = $global:IcTest.Session
        if ($path -and (Test-Path -LiteralPath $path)) {
            Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'prefers the Omnissa name when both are installed' {
        $global:IcTest.Session = New-IcTestSession 'icdbchk'
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{
                'viewdbchk.cmd'    = 'C:\x\viewdbchk.cmd'
                'horizondbchk.cmd' = 'C:\x\horizondbchk.cmd'
            }
            Get-IcDbChkTool | Should -Be 'horizondbchk.cmd'
        }
    }

    It 'prefers the documented horizondbchk.cmd over the alternate name' {
        $global:IcTest.Session = New-IcTestSession 'icdbchk4'
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{
                'horizondbcheck.cmd' = 'C:\x\horizondbcheck.cmd'
                'horizondbchk.cmd'   = 'C:\x\horizondbchk.cmd'
            }
            Get-IcDbChkTool | Should -Be 'horizondbchk.cmd'
        }
    }

    It 'prefers the alternate Omnissa name over the VMware one' {
        $global:IcTest.Session = New-IcTestSession 'icdbchk5'
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{
                'viewdbchk.cmd'      = 'C:\x\viewdbchk.cmd'
                'horizondbcheck.cmd' = 'C:\x\horizondbcheck.cmd'
            }
            Get-IcDbChkTool | Should -Be 'horizondbcheck.cmd'
        }
    }

    It 'accepts the VMware name on an upgraded system' {
        $global:IcTest.Session = New-IcTestSession 'icdbchk2'
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{ 'viewdbchk.cmd' = 'C:\x\viewdbchk.cmd' }
            Get-IcDbChkTool | Should -Be 'viewdbchk.cmd'
        }
    }

    It 'returns null when neither is installed, so callers can say so' {
        $global:IcTest.Session = New-IcTestSession 'icdbchk3'
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{ 'iccleanup.cmd' = 'C:\x\iccleanup.cmd' }
            Get-IcDbChkTool | Should -BeNullOrEmpty
        }
    }
}

Describe 'Find-IcHorizonRoot' {

    AfterEach {
        foreach ($key in 'Session', 'Fake') {
            $path = $global:IcTest[$key]
            if ($path -and (Test-Path -LiteralPath $path)) {
                Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
            }
        }
    }

    It 'accepts a root whose Server\tools\bin exists' {
        $global:IcTest.Session = New-IcTestSession 'icroot'
        $global:IcTest.Fake    = New-IcFakeToolsTree

        InModuleScope 'HorizonMaintenance' {
            # Stand in for the registry hints: the candidate list is what is
            # under test, not where the candidates came from. The registry is
            # silenced as well, so a real Horizon install on the build machine
            # cannot win the ordering and answer for the fake one.
            $fakeRoot = Join-Path $global:IcTest.Fake 'Horizon'
            Mock -ModuleName HorizonMaintenance Get-ItemProperty { throw 'no such key' }
            Mock -ModuleName HorizonMaintenance Get-IcHorizonServices {
                $service = [pscustomobject]@{
                    Name     = 'FakeBroker'
                    PathName = '"{0}\Server\bin\ws_TomcatService.exe" -service' -f $fakeRoot
                }
                return @($service)
            }
            Find-IcHorizonRoot 6>$null | Should -Be $fakeRoot
        }
    }

    It 'finds the Omnissa default under Program Files with no other hints' {
        # C:\Program Files\Omnissa\Horizon\Server\tools\bin is where a 2603
        # Connection Server installs the utilities. With the registry and the
        # services silenced, the well-known defaults alone must find it.
        $global:IcTest.Session = New-IcTestSession 'icroot3'
        $global:IcTest.Fake    = $null

        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcHorizonServices { @() }
            Mock -ModuleName HorizonMaintenance Get-ItemProperty { throw 'no such key' }
            Mock -ModuleName HorizonMaintenance Get-ChildItem { @() }
            $filter = { $LiteralPath -like '*\Server\tools\bin' }
            Mock -ModuleName HorizonMaintenance Test-Path -ParameterFilter $filter {
                $LiteralPath -eq (Join-Path $env:ProgramFiles 'Omnissa\Horizon\Server\tools\bin')
            }
            Find-IcHorizonRoot 6>$null | Should -Be (Join-Path $env:ProgramFiles 'Omnissa\Horizon')
        }
    }

    It 'returns null rather than a guess when nothing matches' {
        $global:IcTest.Session = New-IcTestSession 'icroot2'
        $global:IcTest.Fake    = $null

        InModuleScope 'HorizonMaintenance' {
            # Every source of candidates is silenced, Test-Path included: the
            # well-known defaults list holds C:\Program Files\VMware\VMware
            # View, so a real install would otherwise answer this test.
            Mock -ModuleName HorizonMaintenance Get-IcHorizonServices { @() }
            Mock -ModuleName HorizonMaintenance Get-ItemProperty { throw 'no such key' }
            Mock -ModuleName HorizonMaintenance Get-ChildItem { @() }
            Mock -ModuleName HorizonMaintenance Test-Path { $false }
            Find-IcHorizonRoot 6>$null | Should -BeNullOrEmpty
        }
    }
}

Describe 'Get-IcHorizonServices' {

    AfterEach {
        $path = $global:IcTest.Session
        if ($path -and (Test-Path -LiteralPath $path)) {
            Remove-Item -LiteralPath $path -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    It 'keeps Horizon services and drops everything else' {
        $global:IcTest.Session = New-IcTestSession 'icsvc'
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-CimInstance {
                @(
                    [pscustomobject]@{ Name = 'wsbroker';   DisplayName = 'Omnissa Horizon Connection Server' }
                    [pscustomobject]@{ Name = 'VMwareVDMDS'; DisplayName = 'VMware VDMDS' }
                    [pscustomobject]@{ Name = 'Spooler';     DisplayName = 'Print Spooler' }
                    [pscustomobject]@{ Name = 'MSSQLSERVER'; DisplayName = 'SQL Server' }
                )
            }
            $names = @(Get-IcHorizonServices | ForEach-Object Name)
            $names | Should -Contain 'wsbroker'
            $names | Should -Contain 'VMwareVDMDS'
            $names | Should -Not -Contain 'Spooler'
            $names | Should -Not -Contain 'MSSQLSERVER'
        }
    }

    It 'returns an empty list rather than throwing when CIM is unavailable' {
        $global:IcTest.Session = New-IcTestSession 'icsvc2'
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-CimInstance { throw 'RPC server is unavailable' }
            { Get-IcHorizonServices 6>$null } | Should -Not -Throw
            # The catch path emits @(), which puts nothing on the pipeline, so
            # the count has to be taken from the call - @($null) counts 1.
            @(Get-IcHorizonServices 6>$null).Count | Should -Be 0
            (Get-IcContext).WarnCount | Should -BeGreaterThan 0
        }
    }
}
