function Invoke-IcAdamBackup {
    <#
      Export the Horizon ADAM/LDAP configuration with vdmexport.exe.
      Always do this before any repair or delete operation.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'AdamBackup' -Body {
        if (-not $script:Ctx.Tools.ContainsKey('vdmexport.exe')) {
            Write-IcLog 'vdmexport.exe not found - cannot back up the ADAM database.' -Level ERROR
            Write-IcResult -Item 'ADAM backup' -Status Fail -Detail 'vdmexport.exe missing' | Out-Null
            return
        }

        $file = Join-Path $script:Ctx.Dirs.Exports ('adam-backup_{0}_{1}.ldf' -f $env:COMPUTERNAME, $script:Ctx.Stamp)
        Write-IcLog "Exporting the Horizon LDAP (ADAM) configuration to:" -Level INFO
        Write-IcLog "  $file" -Level INFO

        if ($script:Ctx.DryRun) {
            Write-IcLog "[DRY-RUN] would run vdmexport.exe -f `"$file`"" -Level WARN
            Write-IcResult -Item 'ADAM backup' -Status DryRun -Detail $file | Out-Null
            return
        }

        $res = Invoke-IcTool -Label 'vdmexport' -FilePath $script:Ctx.Tools['vdmexport.exe'] -ArgumentList @('-f', $file)

        if ($res.Succeeded -and (Test-Path -LiteralPath $file)) {
            $sizeKb = [math]::Round((Get-Item -LiteralPath $file).Length / 1KB, 1)
            if ($sizeKb -lt 1) {
                Write-IcLog "Backup file is suspiciously small ($sizeKb KB) - check $($res.LogPath)" -Level WARN
                Write-IcResult -Item 'ADAM backup' -Status Warn -Detail "$file ($sizeKb KB)" | Out-Null
            } else {
                Write-IcLog "ADAM backup written: $sizeKb KB" -Level OK
                Write-IcResult -Item 'ADAM backup' -Status Pass -Detail "$file ($sizeKb KB)" | Out-Null
            }
            Write-IcLog 'The export is encrypted with the data recovery password (vdmexport default).' -Level INFO
            Write-IcLog 'Restore is a full LDAP restore: vdmimport -d -p <data recovery password> -f <file> > <decrypted>.LDF, then vdmimport -f <decrypted>.LDF, inside the Omnissa restore procedure (see RUNNING.md).' -Level INFO
        } else {
            Write-IcLog "vdmexport failed (exit $($res.ExitCode)). vdmexport needs the Administrators or Administrators (Read only) role on the root access group; see $($res.LogPath)." -Level ERROR
            Write-IcResult -Item 'ADAM backup' -Status Fail -Detail "exit $($res.ExitCode); log $($res.LogPath)" | Out-Null
        }
    }
}
