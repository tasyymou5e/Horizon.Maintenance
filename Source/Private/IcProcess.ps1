<#
  Invoke-IcTool: run an external Horizon utility with full stdout/stderr
  capture, optional scripted stdin, and a per-invocation process log.
#>

function ConvertTo-IcCommandLine {
    <#
      Join arguments into one command-line string, quoting the ones that need
      it (MSVCRT rules), for Start-Process -ArgumentList.

      Wildcards are quoted too: the Java launcher on Windows expands an
      unquoted * or ? into file names, so lmvutil/vdmutil --authPassword *
      must arrive as "*". MSVCRT strips the quotes again for native tools.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param([string[]]$ArgumentList = @())

    $parts = foreach ($a in $ArgumentList) {
        if ($null -eq $a) { continue }
        if ($a -ne '' -and $a -notmatch '[\s"*?]') { $a; continue }
        $escaped = $a -replace '(\\*)"', '$1$1\"'
        $escaped = $escaped -replace '(\\+)$', '$1$1'
        '"' + $escaped + '"'
    }
    return (@($parts) -join ' ')
}

function Start-IcExternalProcess {
    <#
      Start a process that shares this console - stdin, stdout and stderr are
      NOT redirected - wait for it and return its exit code.

      This is the only way a Java utility that reads a password through
      System.console() can work: Java returns a null console as soon as its
      output is piped, and the utility stops with "console required to read
      passwords". Kept separate so tests can mock it.
    #>
    [OutputType([int])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string]$ArgumentLine = '',
        [string]$WorkingDirectory
    )

    $startParams = @{
        FilePath    = $FilePath
        NoNewWindow = $true
        PassThru    = $true
    }
    if ($ArgumentLine)     { $startParams['ArgumentList'] = $ArgumentLine }
    if ($WorkingDirectory) { $startParams['WorkingDirectory'] = $WorkingDirectory }

    $proc = Start-Process @startParams
    # Touching Handle keeps it open, so ExitCode is still readable after exit.
    $null = $proc.Handle
    $proc.WaitForExit()
    return [int]$proc.ExitCode
}

function Invoke-IcTool {
    <#
      Run an external Horizon utility, streaming stdout+stderr live to the
      console and capturing every line to a per-invocation process log.

      stdin is left attached to the console unless -StdInLines is supplied, so
      utilities that prompt (password, "are you sure?") still work
      interactively. Supply -StdInLines to drive one fully unattended.

      -Console runs the utility attached to this console with nothing
      captured. Use it for IcMaint.cmd and any other utility that reads its
      password through Java's System.console(), which is null under capture.
      The process log then holds the command, exit code and timing only.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string[]]$StdInLines,
        [string]$DisplayOverride,
        [switch]$Quiet,
        [switch]$Console,
        [string]$WorkingDirectory
    )

    $logPath = New-IcProcessLogPath -Label $Label
    $display = if ($DisplayOverride) { $DisplayOverride }
               else { '"{0}" {1}' -f $FilePath, ($ArgumentList -join ' ') }

    if (-not (Test-Path -LiteralPath $FilePath)) {
        Write-IcLog "Utility not found: $FilePath" -Level ERROR
        return [pscustomobject]@{
            Label = $Label; Command = $display; ExitCode = -2; Succeeded = $false
            Output = @(); OutputText = ''; LogPath = $null; Seconds = 0
        }
    }

    Write-IcLog "Running: $display" -Level INFO
    Write-IcLog "Process log: $logPath" -Level DEBUG

    $lines  = [System.Collections.Generic.List[string]]::new()
    $writer = $null
    $exit   = $null
    $sw     = [System.Diagnostics.Stopwatch]::StartNew()

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'

    try {
        $writer = [System.IO.StreamWriter]::new($logPath, $true, [System.Text.UTF8Encoding]::new($false))
        $writer.AutoFlush = $true
        $writer.WriteLine('=' * 100)
        $writer.WriteLine("Label     : $Label")
        $writer.WriteLine("Command   : $display")
        $writer.WriteLine("Directory : $(Get-Location)")
        $writer.WriteLine("Started   : $((Get-Date).ToString('u'))")
        $stdinText = if ($Console) { 'console (attached)' }
                     elseif ($StdInLines) { "$($StdInLines.Count) scripted line(s)" }
                     else { 'console (interactive)' }
        $writer.WriteLine("Stdin     : $stdinText")
        $writer.WriteLine('=' * 100)

        if ($Console) {
            # Nothing is captured, so there is nothing secret to keep out of the log.
            if ($StdInLines) { Write-IcLog 'Scripted stdin is ignored for a console-attached run.' -Level WARN }
            $writer.WriteLine('Output    : not captured (console-attached run; the utility reads its prompts from the console)')
            Write-IcLog 'Console-attached run: answer the utility''s own prompts below. Its output is not captured to the log.' -Level INFO
            $wd = if ($WorkingDirectory) { $WorkingDirectory } else { Split-Path -Parent $FilePath }
            $exit = Start-IcExternalProcess -FilePath $FilePath -ArgumentLine (ConvertTo-IcCommandLine -ArgumentList $ArgumentList) `
                                            -WorkingDirectory $wd
        } else {
            $handler = {
                $text = if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.ToString() } else { [string]$_ }
                $lines.Add($text)
                $writer.WriteLine($text)
                Write-IcLog $text -Level TOOL -NoConsole:$Quiet
            }

            if ($StdInLines -and $StdInLines.Count -gt 0) {
                $StdInLines | & $FilePath @ArgumentList 2>&1 | ForEach-Object $handler
            } else {
                & $FilePath @ArgumentList 2>&1 | ForEach-Object $handler
            }
            $exit = $LASTEXITCODE
        }
    } catch {
        Write-IcLog "Failed to launch '$FilePath': $($_.Exception.Message)" -Level ERROR
        if ($writer) { $writer.WriteLine("LAUNCH FAILURE: $($_.Exception.Message)") }
        $exit = -1
    } finally {
        $ErrorActionPreference = $prevEap
        $sw.Stop()
        if ($writer) {
            $writer.WriteLine('=' * 100)
            $writer.WriteLine("Exit code : $exit")
            $writer.WriteLine("Duration  : $([math]::Round($sw.Elapsed.TotalSeconds,1))s")
            $writer.WriteLine("Finished  : $((Get-Date).ToString('u'))")
            $writer.Dispose()
        }
    }

    if ($null -eq $exit) { $exit = 0 }
    $ok = ($exit -eq 0)

    if ($ok) { Write-IcLog ('Exit code 0 after {0:n1}s' -f $sw.Elapsed.TotalSeconds) -Level OK }
    else     { Write-IcLog ('Exit code {0} after {1:n1}s - see {2}' -f $exit, $sw.Elapsed.TotalSeconds, $logPath) -Level ERROR }

    [pscustomobject]@{
        Label      = $Label
        Command    = $display
        ExitCode   = $exit
        Succeeded  = $ok
        Output     = $lines.ToArray()
        OutputText = ($lines -join [Environment]::NewLine)
        LogPath    = $logPath
        Seconds    = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    }
}
