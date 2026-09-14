function Start-IcMaintenanceConsole {
    <#
    .SYNOPSIS
        Run a Horizon maintenance session: set up logging, discover the
        utilities, then either show the menu or run one task headless.

    .DESCRIPTION
        This is the single entry point. It replaces the old Start-IcSession,
        with three deliberate differences:

          * Everything it needs arrives as a parameter. Start-IcSession read
            $Task, $LogRoot, $ToolsPath and $NoBanner out of its caller's
            scope, which worked only because the whole toolkit was one file.
          * It RETURNS an exit code instead of calling exit, so it is safe to
            call from another script, from a scheduled-task wrapper, or from
            a test. Pass -ExitWithCode to get the old behaviour.
          * The task list comes from Data\menu.psd1, so -Task and the menu
            can never disagree about what exists.

        Exit code is 0 when the session logged no errors, 1 when it did, and
        2 when logging itself could not be set up.

    .PARAMETER ToolsPath
        Full path to <HorizonRoot>\Server\tools\bin. Omit to auto-discover.

    .PARAMETER LogRoot
        Where to write instantclonelogs. Defaults to a folder of that name
        beside the script, or beside the current directory when the module is
        imported rather than run from the generated single file.

    .PARAMETER Task
        A task name from menu.psd1. 'Menu' (the default) is interactive;
        every other value runs one task and returns.

    .PARAMETER DryRun
        Reporting runs for real; anything destructive is logged and skipped.

    .PARAMETER NoBanner
        Suppress the title block.

    .PARAMETER ScriptRoot
        The folder the session should consider "where I live" - used for the
        default log root. The generated launcher passes its own $PSScriptRoot.

    .PARAMETER ExitWithCode
        Call exit with the session's exit code instead of returning it. The
        generated single-file script uses this; nothing else should.

    .EXAMPLE
        Start-IcMaintenanceConsole

    .EXAMPLE
        Start-IcMaintenanceConsole -Task DbChkScan -DryRun

    .EXAMPLE
        $code = Start-IcMaintenanceConsole -Task PrereqCheck -NoBanner
        if ($code -ne 0) { 'prerequisites failed' }
    #>
    [OutputType([int])]
    [CmdletBinding()]
    param(
        [string]$ToolsPath,

        [string]$LogRoot,

        # Validated at run time against menu.psd1 rather than with a literal
        # ValidateSet, so adding a task is a data change. build.ps1 does
        # generate a literal ValidateSet for the single-file launcher, where
        # the operator wants the error before anything runs.
        [ArgumentCompleter({ Get-IcTaskNameCompletion @args })]
        [string]$Task = 'Menu',

        [switch]$DryRun,

        [switch]$NoBanner,

        [string]$ScriptRoot,

        [switch]$ExitWithCode
    )

    # Data first: the menu, the config template, the tool list and every
    # pattern come from Data\*.psd1, and a bad data file should fail here
    # rather than half way through a cleanup.
    Initialize-IcData
    $menu = Get-IcMenuDefinition

    if (-not $menu.Tasks.Contains($Task)) {
        throw ("Unknown task '{0}'. Valid tasks: {1}" -f $Task, ($menu.TaskNames -join ', '))
    }

    if (-not $ScriptRoot) {
        $ScriptRoot = if ($script:ScriptRoot) { $script:ScriptRoot } else { (Get-Location).Path }
    }

    $ctx = Initialize-IcContext -ScriptRoot $ScriptRoot -DryRun:$DryRun

    $root = if ($LogRoot) { $LogRoot } else { Join-Path $ScriptRoot 'instantclonelogs' }

    try {
        Initialize-IcLogging -Root $root
    } catch {
        Write-Host "FATAL: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host 'Pick a writable folder with -LogRoot, or run from a writable location.' -ForegroundColor Yellow
        if ($ExitWithCode) { exit 2 }
        return 2
    }

    Show-IcBanner -Quiet:$NoBanner

    $ctx.Interactive = ($Task -eq 'Menu') -and [System.Environment]::UserInteractive
    Write-IcLog ("Interactive: {0}   Requested task: {1}   Dry run: {2}" -f $ctx.Interactive, $Task, $ctx.DryRun) -Level DEBUG

    Import-IcConfig

    if (-not (Test-IcElevated)) {
        Write-IcLog 'This session is NOT elevated. The Horizon utilities, service control and ADAM access will fail.' -Level WARN
        Write-IcLog 'Close this window and start PowerShell 7 with "Run as administrator".' -Level WARN
    }

    if (Resolve-IcToolsPath -Override $ToolsPath) {
        Update-IcToolInventory
    } else {
        Write-IcLog 'Continuing without the Horizon utilities: only the reporting and log tasks will work.' -Level WARN
    }

    if ($ctx.DryRun) {
        Write-IcLog 'DRY-RUN mode: reporting runs for real, destructive actions are logged and skipped.' -Level WARN
    }

    $command = $menu.Tasks[$Task].Command

    try {
        if (-not (Get-Command -Name $command -CommandType Function -ErrorAction Ignore)) {
            throw "Task '$Task' maps to '$command', which does not exist in this build."
        }
        & $command
    } finally {
        Export-IcConfig
        Export-IcResults
        Show-IcSessionSummary
        Write-IcLog 'Session ended.' -Level INFO -NoConsole
    }

    $code = if ($ctx.ErrorCount -gt 0) { 1 } else { 0 }
    if ($ExitWithCode) { exit $code }
    return $code
}
