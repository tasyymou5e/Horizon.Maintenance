function Invoke-IcLogMaintenance {
    <# Inspect, archive and prune the instantclonelogs folder. #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'LogMaintenance' -Body {
        $retention = [int]$script:Ctx.Config.LogRetentionDays

        Write-Host ''
        Write-Host ('    {0,-12} {1,7} {2,12}' -f 'FOLDER','FILES','SIZE (MB)') -ForegroundColor White
        Write-Host ('    ' + ('-' * 34)) -ForegroundColor DarkGray
        foreach ($key in $script:Ctx.Dirs.Keys) {
            if ($key -eq 'Root') { continue }
            $dir = $script:Ctx.Dirs[$key]
            $files = @(Get-ChildItem -LiteralPath $dir -File -Recurse -ErrorAction SilentlyContinue)
            $mb = if ($files.Count) { [math]::Round((($files | Measure-Object Length -Sum).Sum) / 1MB, 2) } else { 0 }
            Write-Host ('    {0,-12} {1,7} {2,12}' -f $key, $files.Count, $mb)
            Write-IcResult -Item "log folder: $key" -Status Info -Detail "$($files.Count) file(s), $mb MB" | Out-Null
        }

        Write-Host ''
        Write-IcLog "Current retention setting: $retention day(s)" -Level INFO

        $newRetention = Read-IcLine -Prompt 'Retention in days (blank to keep)' -AllowEmpty -Pattern '^\d*$'
        if ($newRetention) {
            $retention = [int]$newRetention
            $script:Ctx.Config.LogRetentionDays = $retention
            Write-IcLog "Retention set to $retention day(s)." -Level OK
        }

        $cutoff = (Get-Date).AddDays(-$retention)
        $old = @(
            foreach ($key in 'Sessions','Process','Results','Errors') {
                Get-ChildItem -LiteralPath $script:Ctx.Dirs[$key] -File -ErrorAction SilentlyContinue |
                    Where-Object { $_.LastWriteTime -lt $cutoff }
            }
        )

        if ($old.Count -eq 0) {
            Write-IcLog "No log files older than $retention day(s)." -Level OK
        } else {
            $mb = [math]::Round((($old | Measure-Object Length -Sum).Sum) / 1MB, 2)
            Write-IcLog "$($old.Count) log file(s) older than $retention day(s), $mb MB" -Level INFO

            if (Read-IcYesNo -Prompt 'Archive them to a zip and delete the originals?' -Default $false) {
                if (-not $script:Ctx.DryRun) {
                    $zip = Join-Path $script:Ctx.Dirs.Archive ('logs-archived_{0}.zip' -f $script:Ctx.Stamp)
                    try {
                        Compress-Archive -LiteralPath ($old.FullName) -DestinationPath $zip -CompressionLevel Optimal -ErrorAction Stop
                        Write-IcLog "Archived to $zip" -Level OK
                        $old | Remove-Item -Force -ErrorAction SilentlyContinue
                        Write-IcLog "Removed $($old.Count) archived original(s)." -Level OK
                        Write-IcResult -Item 'log archive' -Status Changed -Detail "$($old.Count) file(s) -> $zip" | Out-Null
                    } catch {
                        Write-IcLog "Archiving failed: $($_.Exception.Message)" -Level ERROR
                        Write-IcResult -Item 'log archive' -Status Fail -Detail $_.Exception.Message | Out-Null
                    }
                } else {
                    Write-IcLog "[DRY-RUN] would archive and delete $($old.Count) file(s)" -Level WARN
                }
            }
        }

        $oldZips = @(Get-ChildItem -LiteralPath $script:Ctx.Dirs.Archive -Filter '*.zip' -ErrorAction SilentlyContinue |
                     Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-[int]$retention * 4) })
        if ($oldZips.Count -gt 0) {
            Write-IcLog "$($oldZips.Count) archive(s) older than $([int]$retention * 4) day(s) could be deleted." -Level INFO
            if ((Read-IcYesNo -Prompt 'Delete those archives?' -Default $false) -and -not $script:Ctx.DryRun) {
                $oldZips | Remove-Item -Force -ErrorAction SilentlyContinue
                Write-IcLog "Deleted $($oldZips.Count) old archive(s)." -Level OK
                Write-IcResult -Item 'archive prune' -Status Changed -Detail "$($oldZips.Count) zip(s) deleted" | Out-Null
            }
        }

        if (Read-IcYesNo -Prompt 'Open the log folder in Explorer?' -Default $false) {
            try { Start-Process explorer.exe -ArgumentList $script:Ctx.LogRoot } catch {
                Write-IcLog "Could not open Explorer: $($_.Exception.Message)" -Level WARN
            }
        }
    }
}
