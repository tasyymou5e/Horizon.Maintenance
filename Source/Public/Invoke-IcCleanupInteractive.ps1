function Invoke-IcCleanupInteractive {
    <#
      Launch iccleanup.cmd with stdin still attached to the console, so the
      password prompt and the interactive list/delete session work normally
      while every line of output is captured to a process log.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'IcCleanup-Interactive' -Body {
        if (-not $script:Ctx.Tools.ContainsKey('iccleanup.cmd')) {
            Write-IcLog 'iccleanup.cmd not found in the tools folder.' -Level ERROR
            Write-IcResult -Item 'iccleanup' -Status Fail -Detail 'utility missing' | Out-Null
            return
        }

        Show-IcCleanupGuidance
        $argList = Get-IcVcArgumentList -ToolName 'iccleanup.cmd'

        Write-Host ''
        Write-IcLog 'In-session commands (Omnissa Instant-Clone Maintenance Utilities guide):' -Level INFO
        Write-IcLog '  list                  internal VM groups with index numbers' -Level INFO
        Write-IcLog '  list --detect         only groups with a missing priming tag or snapshot' -Level INFO
        Write-IcLog '  delete -I <n>         unprotect and delete the group at that index' -Level INFO
        Write-IcLog '  unprotect -I <n>      clear protection without deleting' -Level INFO
        Write-IcLog '  output -F <file>      write the listing to a disk file' -Level INFO
        Write-IcLog '  back                  leave the post-list context' -Level INFO
        Write-IcLog '  exit                  log out of vCenter and quit the utility' -Level INFO
        Write-IcLog 'Run list BEFORE using -I: at the top level -I means --includeFolders, not --index.' -Level WARN
        Write-IcLog 'Each command also accepts -h / --help for its own options.' -Level INFO
        Write-Host ''
        Write-IcLog 'The vCenter password prompt comes from the utility itself; type it at the prompt.' -Level INFO
        Write-IcLog 'Output is buffered through PowerShell, so a prompt can appear a moment late - type anyway.' -Level WARN

        if ($script:Ctx.DryRun) {
            Write-IcLog ('[DRY-RUN] would run: iccleanup.cmd ' + ($argList -join ' ')) -Level WARN
            Write-IcResult -Item 'iccleanup interactive' -Status DryRun -Detail ($argList -join ' ') | Out-Null
            return
        }

        if (-not (Read-IcYesNo -Prompt 'Launch iccleanup.cmd now?' -Default $true)) { return }

        $res = Invoke-IcTool -Label 'iccleanup_interactive' -FilePath $script:Ctx.Tools['iccleanup.cmd'] -ArgumentList $argList

        $status = if ($res.Succeeded) { 'Pass' } else { 'Fail' }
        Write-IcResult -Item 'iccleanup interactive session' -Status $status -Detail "exit $($res.ExitCode); log $($res.LogPath)" | Out-Null

        if ($res.OutputText -match (Get-IcPattern -Name 'AuthFailure')) {
            Write-IcLog 'The utility reported an authentication failure - check the vCenter user, domain form and password.' -Level ERROR
        }
        if ($res.OutputText -match (Get-IcPattern -Name 'CertFailure')) {
            Write-IcLog 'Certificate validation failed - re-run and answer yes to skipping certificate verification.' -Level WARN
        }
        if ($res.OutputText -match '(?i)delete') {
            Write-IcLog 'Deletions appear in the process log. Verify in vCenter that the objects are gone.' -Level INFO
        }
    }
}
