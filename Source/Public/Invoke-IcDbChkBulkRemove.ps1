function Invoke-IcDbChkBulkRemove {
    <# Remove many machine records, from a file or a pasted list, one invocation each. #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'DbChkBulkRemove' -Body {
        Write-IcLog 'Provide the machine names either as a text file (one name per line) or pasted on one line.' -Level INFO

        $names = @()
        $file = Read-IcLine -Prompt 'Path to a machine list file (blank to type the names instead)' -AllowEmpty
        if ($file) {
            if (-not (Test-Path -LiteralPath $file)) {
                Write-IcLog "File not found: $file" -Level ERROR
                return
            }
            $names = @(Get-Content -LiteralPath $file |
                       ForEach-Object { $_.Trim() } |
                       Where-Object { $_ -and $_ -notmatch '^#' })
            Write-IcLog "Read $($names.Count) name(s) from $file" -Level INFO
        } else {
            $typed = Read-IcLine -Prompt 'Machine names (comma or space separated)'
            $names = @($typed -split '[,;\s]+' | Where-Object { $_ })
        }

        if ($names.Count -eq 0) { Write-IcLog 'No machine names supplied.' -Level WARN; return }

        $pool = Read-IcLine -Prompt 'Owning pool / farm for all of them (blank to let the utility find each)' -AllowEmpty

        Write-Host ''
        Write-IcLog "About to remove $($names.Count) machine record(s):" -Level WARN
        foreach ($n in $names) { Write-IcLog "  $n" -Level INFO }

        if (-not (Confirm-IcDestructive -Action "remove $($names.Count) machine record(s) from the Horizon database" `
                                        -Target ($names -join ', ') `
                                        -Impact 'Database records only; the VMs remain in vCenter. Verify the list before confirming.' `
                                        -Phrase 'REMOVE')) { return }

        $removed = 0; $failed = 0
        $i = 0
        foreach ($n in $names) {
            $i++
            Write-Host ''
            Write-IcLog "[$i/$($names.Count)] $n" -Level STEP
            $extra = @('--machineName', $n)
            if ($pool) { $extra += @('--desktopName', $pool) }
            $extra += '--force'

            $res = Invoke-IcDbChk -Operation '--removeMachine' -ExtraArgs $extra -Label "dbchk_removeMachine_$n" -Target $n -AutoAnswerYes
            if ($res -and $res.Succeeded) { $removed++ } else { $failed++ }
        }

        Write-IcLog "Bulk removal finished: $removed succeeded, $failed failed." -Level $(if ($failed) { 'WARN' } else { 'OK' })
        Write-IcResult -Item 'bulk machine removal' -Status $(if ($failed) { 'Warn' } else { 'Changed' }) `
                       -Detail "$removed removed, $failed failed, of $($names.Count)" | Out-Null
    }
}
