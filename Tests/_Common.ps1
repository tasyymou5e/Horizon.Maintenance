<#
  Shared bootstrap for every *.Tests.ps1 in this folder.

  Dot-source it from BeforeAll (and from BeforeDiscovery where a test file
  generates cases from menu.psd1). It is idempotent.

  Everything here is deliberately global: paths in $global:IcTest and the two
  helpers as global functions. Pester 5 runs InModuleScope blocks in the
  MODULE's session state, where the test file's own variables and functions
  are not visible - and most of this suite has to reach module-private
  commands. Global is the one scope both sides can see.
#>

$global:IcTest = @{
    TestRoot = $PSScriptRoot
    Root     = (Split-Path -Parent $PSScriptRoot)
    Fixtures = (Join-Path $PSScriptRoot 'Fixtures')
}
$global:IcTest.Source    = Join-Path $global:IcTest.Root 'Source'
$global:IcTest.Manifest  = Join-Path $global:IcTest.Source 'HorizonMaintenance.psd1'
$global:IcTest.Data      = Join-Path $global:IcTest.Source 'Data'
$global:IcTest.Generated = Join-Path $global:IcTest.Root 'Invoke-HorizonMaintenance.ps1'

if (-not (Test-Path -LiteralPath $global:IcTest.Manifest)) {
    throw "Cannot find the module manifest at $($global:IcTest.Manifest)"
}

Import-Module -Name $global:IcTest.Manifest -Force -ErrorAction Stop

function global:Get-IcFixture {
    <# Raw text of a file in Tests\Fixtures. #>
    param([Parameter(Mandatory)][string]$Name)
    $path = Join-Path $global:IcTest.Fixtures $Name
    if (-not (Test-Path -LiteralPath $path)) {
        throw "No fixture named '$Name' in $($global:IcTest.Fixtures)"
    }
    return (Get-Content -LiteralPath $path -Raw)
}

function global:New-IcTestRoot {
    <#
      A throwaway folder under TEMP for tests that touch the file system.
      Returns the full path; the caller removes it in AfterAll/AfterEach.
    #>
    param([string]$Prefix = 'ictest')
    $leaf = '{0}-{1}' -f $Prefix, [guid]::NewGuid().ToString('n').Substring(0, 8)
    $path = Join-Path ([System.IO.Path]::GetTempPath()) $leaf
    New-Item -ItemType Directory -Path $path -Force | Out-Null
    return $path
}

function global:New-IcTestSession {
    <#
      Fresh context + log tree under a new temp folder, for tests that need
      somewhere real to write. Returns the temp folder so the caller can
      remove it; the log root is <temp>\instantclonelogs, matching what the
      script does beside itself in production.
    #>
    param([string]$Prefix = 'icsession', [switch]$DryRun)
    $temp = New-IcTestRoot $Prefix
    $null = & (Get-Module HorizonMaintenance) {
        param($ScriptRoot, $DryRun)
        $null = Initialize-IcContext -ScriptRoot $ScriptRoot -DryRun:$DryRun
        Initialize-IcLogging -Root (Join-Path $ScriptRoot 'instantclonelogs')
    } $temp $DryRun
    return $temp
}
