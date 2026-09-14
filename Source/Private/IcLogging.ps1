<#
  Session, process, result and error logging, plus the task wrapper that
  tags, times and error-counts every unit of work.
#>

function Add-IcFileLine {
    <# Append one line to a log file, tolerating transient sharing violations. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Line
    )
    if ([string]::IsNullOrEmpty($Path)) { return }
    for ($attempt = 0; $attempt -lt 4; $attempt++) {
        try {
            Add-Content -LiteralPath $Path -Value $Line -Encoding utf8 -ErrorAction Stop
            return
        } catch {
            Start-Sleep -Milliseconds (60 * ($attempt + 1))
        }
    }
    Write-Host "  [log write failed] $Line" -ForegroundColor DarkYellow
}

function Write-IcLog {
    <# Central logger: session log always, error log for WARN/ERROR, console unless suppressed. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][AllowEmptyString()][string]$Message,
        [ValidateSet('INFO','STEP','OK','WARN','ERROR','DEBUG','INPUT','TOOL')]
        [string]$Level = 'INFO',
        [string]$TaskName,
        [switch]$NoConsole
    )

    $tag = if ($PSBoundParameters.ContainsKey('TaskName') -and $TaskName) { $TaskName }
           elseif ($script:Ctx.TaskName)                                  { $script:Ctx.TaskName }
           else                                                           { 'session' }

    $line = '{0} [{1,-5}] [{2}] {3}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff'), $Level, $tag, $Message

    Add-IcFileLine -Path $script:Ctx.SessionLog -Line $line
    if ($Level -eq 'ERROR') {
        $script:Ctx.ErrorCount++
        Add-IcFileLine -Path $script:Ctx.ErrorLog -Line $line
    } elseif ($Level -eq 'WARN') {
        $script:Ctx.WarnCount++
        Add-IcFileLine -Path $script:Ctx.ErrorLog -Line $line
    }

    if ($NoConsole) { return }

    $color  = 'Gray'
    $prefix = '  [-] '
    switch ($Level) {
        'STEP'  { $color = 'Cyan';     $prefix = ''       }
        'OK'    { $color = 'Green';    $prefix = '  [+] ' }
        'WARN'  { $color = 'Yellow';   $prefix = '  [!] ' }
        'ERROR' { $color = 'Red';      $prefix = '  [x] ' }
        'DEBUG' { $color = 'DarkGray'; $prefix = '  ... ' }
        'TOOL'  { $color = 'DarkGray'; $prefix = '   |  ' }
        'INPUT' { $color = 'DarkCyan'; $prefix = '  >   ' }
    }
    Write-Host ($prefix + $Message) -ForegroundColor $color
}

function Write-IcResult {
    <# Record a structured result row: written to the results log now, exported at exit. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Item,
        [Parameter(Mandatory)][ValidateSet('Pass','Fail','Warn','Info','Skipped','Changed','DryRun')][string]$Status,
        [string]$Detail = '',
        [string]$TaskName,
        [hashtable]$Data
    )

    $tag = if ($PSBoundParameters.ContainsKey('TaskName') -and $TaskName) { $TaskName }
           elseif ($script:Ctx.TaskName)                                  { $script:Ctx.TaskName }
           else                                                           { 'session' }

    $row = [ordered]@{
        Time   = (Get-Date).ToString('s')
        Task   = $tag
        Item   = $Item
        Status = $Status
        Detail = $Detail
    }
    if ($Data) { foreach ($k in $Data.Keys) { $row[$k] = $Data[$k] } }

    $obj = [pscustomobject]$row
    $script:Ctx.Results.Add($obj)
    Add-IcFileLine -Path $script:Ctx.ResultLog -Line ('{0,-9} {1,-20} {2,-44} {3}' -f $Status, $tag, $Item, $Detail)
    return $obj
}

function New-IcProcessLogPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Label)
    $script:Ctx.LogSeq++
    $safe = ($Label -replace '[^\w\.\-]', '_')
    Join-Path $script:Ctx.Dirs.Process ('{0}_{1:d3}_{2}.log' -f $script:Ctx.Stamp, $script:Ctx.LogSeq, $safe)
}

function Initialize-IcLogging {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $dirs = [ordered]@{
        Root     = $Root
        Sessions = Join-Path $Root 'Sessions'
        Process  = Join-Path $Root 'Process'
        Results  = Join-Path $Root 'Results'
        Errors   = Join-Path $Root 'Errors'
        Exports  = Join-Path $Root 'Exports'
        Archive  = Join-Path $Root 'Archive'
    }

    foreach ($d in $dirs.Values) {
        if (-not (Test-Path -LiteralPath $d)) {
            New-Item -ItemType Directory -Path $d -Force -ErrorAction Stop | Out-Null
        }
    }

    # Prove writability before anything else relies on it.
    $probe = Join-Path $Root ('.write-probe-{0}' -f $PID)
    try {
        Set-Content -LiteralPath $probe -Value 'ok' -Encoding utf8 -ErrorAction Stop
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
    } catch {
        throw "Log folder '$Root' is not writable: $($_.Exception.Message)"
    }

    $script:Ctx.LogRoot    = $Root
    $script:Ctx.Dirs       = $dirs
    $script:Ctx.SessionLog = Join-Path $dirs.Sessions ('session_{0}_{1}.log' -f $script:Ctx.Stamp, $env:COMPUTERNAME)
    $script:Ctx.ErrorLog   = Join-Path $dirs.Errors   ('errors_{0}_{1}.log'  -f $script:Ctx.Stamp, $env:COMPUTERNAME)
    $script:Ctx.ResultLog  = Join-Path $dirs.Results  ('results_{0}_{1}.log' -f $script:Ctx.Stamp, $env:COMPUTERNAME)
    $script:Ctx.ConfigPath = Join-Path $Root 'config.json'

    $header = @(
        ('=' * 100)
        'Omnissa Horizon maintenance session'
        "  Script        : $script:ScriptName v$script:ScriptVersion"
        "  Script folder : $script:ScriptRoot"
        "  Started       : $($script:Ctx.StartTime.ToString('u'))"
        "  Host          : $env:COMPUTERNAME   User: $env:USERDOMAIN\$env:USERNAME   PID: $PID"
        "  PowerShell    : $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition))"
        "  OS            : $([System.Environment]::OSVersion.VersionString)"
        "  Dry run       : $($script:Ctx.DryRun)"
        ('=' * 100)
    )
    foreach ($h in $header) { Add-IcFileLine -Path $script:Ctx.SessionLog -Line $h }
    Add-IcFileLine -Path $script:Ctx.ResultLog -Line ('{0,-9} {1,-20} {2,-44} {3}' -f 'STATUS','TASK','ITEM','DETAIL')
    Add-IcFileLine -Path $script:Ctx.ResultLog -Line ('{0,-9} {1,-20} {2,-44} {3}' -f ('-'*9),('-'*20),('-'*44),('-'*40))
}

function Invoke-IcTask {
    <# Run a task body with task tagging, timing and a catch-all error handler. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Body
    )

    $previous = $script:Ctx.TaskName
    $script:Ctx.TaskName = $Name
    $errorsBefore = $script:Ctx.ErrorCount
    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    Write-Host ''
    Write-IcLog ('--- ' + $Name + ' ' + ('-' * [math]::Max(4, 70 - $Name.Length))) -Level STEP

    try {
        & $Body
    } catch {
        Write-IcLog "Unhandled error: $($_.Exception.GetType().Name): $($_.Exception.Message)" -Level ERROR
        if ($_.InvocationInfo) {
            Write-IcLog ('  at ' + ($_.InvocationInfo.PositionMessage -replace "`r?`n", ' | ')) -Level ERROR -NoConsole
        }
        if ($_.ScriptStackTrace) {
            Write-IcLog ('  stack: ' + ($_.ScriptStackTrace -replace "`r?`n", ' | ')) -Level ERROR -NoConsole
        }
        Write-IcResult -Item $Name -Status Fail -Detail $_.Exception.Message | Out-Null
    } finally {
        $sw.Stop()
        Write-IcLog ('Task finished in {0:n1}s ({1} new error(s))' -f $sw.Elapsed.TotalSeconds, ($script:Ctx.ErrorCount - $errorsBefore)) -Level DEBUG
        $script:Ctx.TaskName = $previous
    }
}
