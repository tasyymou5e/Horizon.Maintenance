function Invoke-IcDbChk {
    <#
      Single entry point for every horizondbchk / viewdbchk operation: validates
      the switch against the utility's own help, gates destructive operations,
      runs it with full capture, and classifies the outcome.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Operation,          # e.g. --scanMachines
        [string[]]$ExtraArgs = @(),
        [string]$Label,
        [switch]$Destructive,
        [string]$Target = '',
        [string]$Impact = '',
        [string]$Phrase = 'YES',
        [switch]$AutoAnswerYes
    )

    $toolName = Get-IcDbChkTool
    if (-not $toolName) {
        Write-IcLog "No database check utility found (looked for $((Get-IcDbChkToolName) -join ', ')) - cannot run database operations." -Level ERROR
        return $null
    }

    $argList = @($Operation) + $ExtraArgs
    Write-IcLog ("Command: $toolName " + ($argList -join ' ')) -Level INFO
    $flags   = @($argList | Where-Object { $_ -like '-*' })
    if (-not (Test-IcToolFlag -ToolName $toolName -Flag $flags)) {
        Write-IcLog 'Command not sent.' -Level INFO
        return $null
    }

    if ($Destructive) {
        $action     = "$toolName " + ($argList -join ' ')
        # Confirm-IcDestructive refuses an empty target; a call without one acts on every pool.
        $confirmFor = if ($Target) { $Target } else { 'all pools' }
        if (-not (Confirm-IcDestructive -Action $action -Target $confirmFor -Impact $Impact -Phrase $Phrase)) { return $null }
    } elseif ($script:Ctx.DryRun) {
        Write-IcLog ("[DRY-RUN] read-only operation still runs: $toolName " + ($argList -join ' ')) -Level DEBUG
    }

    $lbl = if ($Label) { $Label } else { 'dbchk' + ($Operation -replace '^-+','_') }

    $invokeParams = @{
        Label        = $lbl
        FilePath     = $script:Ctx.Tools[$toolName]
        ArgumentList = $argList
    }
    if ($AutoAnswerYes) {
        # The utility asks "(yes/no):" per change and compares the answer to
        # the whole word "yes" (horizondbchk 8.18.0), so a bare "y" is a no.
        $invokeParams['StdInLines'] = @('yes','yes','yes','yes','yes')
        Write-IcLog 'Confirmation prompts will be auto-answered with yes (already confirmed above).' -Level WARN
    }

    $res = Invoke-IcTool @invokeParams

    # Classify what came back. --help legitimately prints usage text, so it
    # must not fall into the "rejected command line" branch below.
    $text = $res.OutputText
    if ($Operation -eq '--help') {
        $status = if ($res.Succeeded -or $text) { 'Info' } else { 'Fail' }
        Write-IcResult -Item "$toolName --help $Target".Trim() -Status $status -Detail "log $($res.LogPath)" | Out-Null
        return $res
    }
    if ($text -match (Get-IcPattern -Name 'DbChkNoProblems')) {
        Write-IcLog 'The utility reports no problems.' -Level OK
        Write-IcResult -Item "$toolName $Operation $Target".Trim() -Status Pass -Detail "no problems found; log $($res.LogPath)" | Out-Null
    } elseif ($text -match (Get-IcPattern -Name 'ToolRejectedInput')) {
        Write-IcLog 'The utility rejected the command line (usage text returned). Check the switch spelling for this build.' -Level ERROR
        Write-IcResult -Item "$toolName $Operation $Target".Trim() -Status Fail -Detail "rejected command line; log $($res.LogPath)" | Out-Null
    } elseif (-not $res.Succeeded) {
        Write-IcResult -Item "$toolName $Operation $Target".Trim() -Status Fail -Detail "exit $($res.ExitCode); log $($res.LogPath)" | Out-Null
    } else {
        $problems = @($res.Output | Where-Object { $_ -match (Get-IcPattern -Name 'DbChkProblemLine') })
        if ($problems.Count -gt 0) {
            Write-IcLog "$($problems.Count) line(s) mention problems - review $($res.LogPath)" -Level WARN
            $findings = Join-Path $script:Ctx.Dirs.Results ('dbchk-findings_{0}_{1}.txt' -f $script:Ctx.Stamp, ($Operation -replace '^-+',''))
            $problems | Add-Content -LiteralPath $findings -Encoding utf8
            Write-IcResult -Item "$toolName $Operation $Target".Trim() -Status Warn -Detail "$($problems.Count) finding line(s) -> $findings" | Out-Null
        } else {
            Write-IcResult -Item "$toolName $Operation $Target".Trim() -Status Pass -Detail "exit 0; log $($res.LogPath)" | Out-Null
        }
    }

    return $res
}
