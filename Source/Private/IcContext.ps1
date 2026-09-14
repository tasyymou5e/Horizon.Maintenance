<#
  The session context.

  One mutable hashtable holds everything a run accumulates: where the logs
  went, which utilities were found, the loaded config, the result rows and
  the error/warning tallies. It lives in $script:Ctx - module scope when
  these files are dot-sourced into the .psm1, script scope in the single-file
  build - so every function reads the same object without it being threaded
  through 60 signatures.

  New-IcContext exists so tests can build a throwaway context and assert on
  it; Initialize-IcContext installs one as the live session; Get-IcContext is
  the read accessor. Nothing outside this file should create the hashtable
  by hand.
#>

# Single source of truth for the version. build.ps1 FAILS if this does not
# match ModuleVersion in HorizonMaintenance.psd1, and stamps it into the
# generated single file's .NOTES block.
$script:ScriptVersion = '1.2.0'
$script:ScriptName    = 'Invoke-HorizonMaintenance.ps1'

function New-IcContext {
    <#
      A fresh, empty session context. Does not touch the file system.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [string]$ScriptRoot,
        [switch]$DryRun
    )

    if (-not $ScriptRoot) { $ScriptRoot = (Get-Location).Path }

    return @{
        Stamp       = (Get-Date).ToString('yyyyMMdd-HHmmss')
        StartTime   = Get-Date
        ScriptRoot  = $ScriptRoot
        LogRoot     = $null
        Dirs        = $null
        SessionLog  = $null
        ErrorLog    = $null
        ResultLog   = $null
        ConfigPath  = $null
        Config      = $null
        ToolsPath   = $null
        HorizonRoot = $null
        Tools       = @{}       # tool name -> full path
        HelpCache   = @{}       # tool name -> captured usage/help text
        Results     = [System.Collections.Generic.List[object]]::new()
        ErrorCount  = 0
        WarnCount   = 0
        TaskName    = $null
        DryRun      = [bool]$DryRun
        Interactive = $false
        Api         = $null     # active REST session
        LogSeq      = 0
    }
}

function Initialize-IcContext {
    <#
      Install a new context as the live session and return it.
      $script:ScriptRoot is kept in step because the logging header and the
      default log-root both read it.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [string]$ScriptRoot,
        [switch]$DryRun
    )

    if (-not $ScriptRoot) {
        $ScriptRoot = if ($script:ScriptRoot) { $script:ScriptRoot } else { (Get-Location).Path }
    }

    $script:ScriptRoot = $ScriptRoot
    $script:Ctx = New-IcContext -ScriptRoot $ScriptRoot -DryRun:$DryRun
    return $script:Ctx
}

function Get-IcContext {
    <#
      The live session context. Throws rather than returning $null, so a
      command called before the session was set up says so instead of
      failing later with a null-property error.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()] param()

    if (-not $script:Ctx) {
        throw 'No session context. Call Start-IcMaintenanceConsole, or Initialize-IcContext in a test.'
    }
    return $script:Ctx
}
