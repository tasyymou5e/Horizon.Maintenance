<#
  Read each utility's own usage text once per run and validate switch
  spellings against it, so a renamed flag is caught before it is sent.
#>

function Get-IcToolHelp {
    <# Capture (once per session) a utility's own usage text, for switch validation. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ToolName,
        [switch]$Show,
        [switch]$Refresh
    )

    if ($script:ToolNoHelp -and $script:ToolNoHelp.Contains($ToolName)) {
        $level = if ($Show) { 'INFO' } else { 'DEBUG' }
        Write-IcLog "$ToolName has no documented help switch, so it is not launched to read usage text; switch validation is skipped for it." -Level $level
        $script:Ctx.HelpCache[$ToolName] = ''
        return ''
    }

    if (-not $Refresh -and $script:Ctx.HelpCache.ContainsKey($ToolName)) {
        $cached = $script:Ctx.HelpCache[$ToolName]
        if ($Show -and $cached) { $cached -split "`r?`n" | ForEach-Object { Write-IcLog $_ -Level TOOL } }
        return $cached
    }

    $path = $script:Ctx.Tools[$ToolName]
    if (-not $path) {
        Write-IcLog "$ToolName is not present in $($script:Ctx.ToolsPath) - cannot read its help." -Level WARN
        $script:Ctx.HelpCache[$ToolName] = ''
        return ''
    }

    $helpArgs = if ($script:ToolHelpArgs.ContainsKey($ToolName)) { $script:ToolHelpArgs[$ToolName] } else { @('--help') }
    $res = Invoke-IcTool -Label "help_$ToolName" -FilePath $path -ArgumentList $helpArgs -Quiet:(-not $Show)
    $text = $res.OutputText
    $script:Ctx.HelpCache[$ToolName] = $text

    if ([string]::IsNullOrWhiteSpace($text)) {
        Write-IcLog "$ToolName produced no usage text; switch validation will be skipped for it." -Level WARN
    } else {
        Write-IcLog "Captured $($res.Output.Count) line(s) of usage text for $ToolName ($($res.LogPath))" -Level DEBUG
    }
    return $text
}

function Test-IcToolFlag {
    <#
      Warn (and let the operator decide) when a switch this script wants to pass
      does not appear in the utility's own usage text. Switch names differ
      between Horizon builds, so this is a guard rail, not a hard gate.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ToolName,
        [Parameter(Mandatory)][string[]]$Flag
    )

    $help = Get-IcToolHelp -ToolName $ToolName
    if ([string]::IsNullOrWhiteSpace($help)) { return $true }

    $missing = @()
    foreach ($f in $Flag) {
        $token = [regex]::Escape($f.TrimStart('-'))
        if ($help -notmatch "(?i)-{1,2}$token\b") { $missing += $f }
    }

    if ($missing.Count -eq 0) { return $true }

    Write-IcLog ("$ToolName usage text does not mention: " + ($missing -join ', ')) -Level WARN
    Write-IcLog 'This build may spell the switch differently. Review the captured help before continuing.' -Level WARN
    if (-not (Test-IcInteractive)) { return $false }
    return (Read-IcYesNo -Prompt 'Send the command anyway?' -Default $false)
}

function Resolve-IcFlagSpelling {
    <#
      Pull a switch's exact spelling out of a utility's own usage text, so this
      script does not care whether the build wants -skipCertVeri,
      -skipcertverification or something else again.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ToolName,
        [Parameter(Mandatory)][string]$Regex,
        [Parameter(Mandatory)][string]$Fallback
    )
    $help = Get-IcToolHelp -ToolName $ToolName
    if ($help) {
        $m = [regex]::Match($help, $Regex)
        if ($m.Success) {
            $found = $m.Groups[1].Value
            Write-IcLog "Using '$found' (spelling taken from $ToolName usage text)" -Level DEBUG
            return $found
        }
    }
    Write-IcLog "Falling back to documented spelling '$Fallback' for $ToolName" -Level DEBUG
    return $Fallback
}
