function Invoke-IcCleanupScripted {
    <#
      Drive iccleanup.cmd unattended: the password and a command sequence are
      piped to its stdin and the whole conversation is captured. Useful for a
      repeatable "list only" inventory; the utility may still insist on a real
      console for the password, in which case fall back to the interactive mode.
    #>
    [CmdletBinding()]
    param([switch]$ListOnly)

    $taskName = if ($ListOnly) { 'IcCleanup-List' } else { 'IcCleanup-Scripted' }

    Invoke-IcTask -Name $taskName -Body {
        if (-not $script:Ctx.Tools.ContainsKey('iccleanup.cmd')) {
            Write-IcLog 'iccleanup.cmd not found in the tools folder.' -Level ERROR
            return
        }

        $argList = Get-IcVcArgumentList -ToolName 'iccleanup.cmd'

        $commands = [System.Collections.Generic.List[string]]::new()
        # 'list' moves the utility into the post-list context, which is the only
        # place --index and 'output' are valid. --detect narrows the listing to
        # the groups whose priming tag or snapshot is missing - the orphan shortlist.
        $detect = Read-IcYesNo -Prompt 'Use --detect (list ONLY groups with a missing priming tag or snapshot)?' -Default $false
        $commands.Add($(if ($detect) { 'list --detect' } else { 'list' }))

        # Have the utility write its own group listing to disk - more reliable
        # than scraping the console conversation.
        $groupFile = Join-Path $script:Ctx.Dirs.Results ('iccleanup-groups_{0}.txt' -f $script:Ctx.Stamp)
        $commands.Add('output -F "' + $groupFile + '"')

        if (-not $ListOnly) {
            Write-IcLog 'Enter the utility commands to send, one per line. Blank line ends input.' -Level INFO
            Write-IcLog 'You will be in the post-list context, so: delete -I <index> / unprotect -I <index> / -all' -Level INFO
            $destructive = $false
            while (Test-IcInteractive) {
                $cmd = Read-IcLine -Prompt 'command (blank to finish)' -AllowEmpty
                if (-not $cmd) { break }
                $commands.Add($cmd)
                if ($cmd -match (Get-IcPattern -Name 'DestructiveCleanupCommand')) { $destructive = $true }
                if ($cmd -match (Get-IcPattern -Name 'AllSwitch')) {
                    Write-IcLog 'That command targets EVERY listed object. On a pod with live pools this destroys working objects.' -Level WARN
                }
            }

            if ($destructive) {
                $summary = ($commands | Where-Object { $_ -match (Get-IcPattern -Name 'DestructiveCleanupCommand') }) -join ' ; '
                if (-not (Confirm-IcDestructive -Action 'send instant-clone delete/unprotect commands' `
                                                -Target $summary `
                                                -Impact 'Internal instant-clone objects are unprotected and deleted in vCenter. This cannot be undone, and there is no supported way to re-protect a VM afterwards.')) {
                    return
                }
            }
        }

        # 'back' leaves the post-list context; 'exit' logs out of vCenter and quits.
        $commands.Add('back')
        $commands.Add('exit')

        $secure = Read-IcSecret -Prompt 'vCenter password (piped to the utility, never logged)'
        $plain  = ConvertFrom-IcSecureString -Secure $secure

        $stdin = @($plain) + $commands.ToArray()

        Write-IcLog ('Scripted command sequence: ' + ($commands -join ' | ')) -Level INFO
        if ($script:Ctx.DryRun -and -not $ListOnly) {
            Write-IcLog '[DRY-RUN] not sending the sequence.' -Level WARN
            Write-IcResult -Item 'iccleanup scripted' -Status DryRun -Detail ($commands -join ' | ') | Out-Null
            return
        }

        $res = Invoke-IcTool -Label $taskName -FilePath $script:Ctx.Tools['iccleanup.cmd'] `
                             -ArgumentList $argList -StdInLines $stdin
        $plain = $null
        $stdin = $null

        if ($res.OutputText -match (Get-IcPattern -Name 'AuthFailure')) {
            Write-IcLog 'Authentication failed. Some builds read the password from the console only - use the interactive mode instead.' -Level ERROR
            Write-IcResult -Item 'iccleanup scripted' -Status Fail -Detail 'authentication failure with piped password' | Out-Null
            return
        }
        if ([string]::IsNullOrWhiteSpace($res.OutputText)) {
            Write-IcLog 'The utility produced no output with redirected input - use the interactive mode instead.' -Level WARN
            Write-IcResult -Item 'iccleanup scripted' -Status Warn -Detail 'no output with redirected stdin' | Out-Null
            return
        }

        # Preferred: the file the utility itself wrote via 'output -F'.
        if (Test-Path -LiteralPath $groupFile) {
            $groupLines = @(Get-Content -LiteralPath $groupFile -ErrorAction SilentlyContinue)
            Write-IcLog "Internal VM group listing written by the utility: $groupFile ($($groupLines.Count) line(s))" -Level OK
            Write-IcResult -Item 'iccleanup group listing' -Status Info -Detail "$($groupLines.Count) line(s) -> $groupFile" | Out-Null
        } else {
            Write-IcLog "The utility did not create $groupFile - 'output -F' may not accept a quoted path on this build; using the captured console output instead." -Level DEBUG
        }

        # Fallback: pull the object listing out of the captured conversation.
        $objects = @($res.Output | Where-Object { $_ -match (Get-IcPattern -Name 'InternalVmName') })
        if ($objects.Count -gt 0) {
            $txt = Join-Path $script:Ctx.Dirs.Results ('iccleanup-objects_{0}.txt' -f $script:Ctx.Stamp)
            $objects | Set-Content -LiteralPath $txt -Encoding utf8
            Write-IcLog "$($objects.Count) internal instant-clone object line(s) captured -> $txt" -Level OK
            Write-IcResult -Item 'instant-clone objects listed' -Status Info -Detail "$($objects.Count) line(s) -> $txt" | Out-Null
        } else {
            Write-IcLog 'No cp-* object lines in the output - either nothing is protected or the listing format differs.' -Level INFO
        }

        $status = if ($res.Succeeded) { 'Pass' } else { 'Fail' }
        Write-IcResult -Item "$taskName session" -Status $status -Detail "exit $($res.ExitCode); log $($res.LogPath)" | Out-Null
    }
}
