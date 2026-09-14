function Invoke-IcRawTool {
    <#
      Escape hatch: run any discovered utility with arbitrary arguments, still
      fully logged and still gated if the arguments look destructive.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'RawTool' -Body {
        if ($script:Ctx.Tools.Count -eq 0) {
            Write-IcLog 'No Horizon utilities were found in the tools folder.' -Level ERROR
            return
        }

        $tools = @($script:KnownTools | Where-Object { $script:Ctx.Tools.ContainsKey($_.Name) })

        Write-Host ''
        Write-Host '    Available utilities' -ForegroundColor White
        Write-Host ('    ' + ('-' * 96)) -ForegroundColor DarkGray
        for ($i = 0; $i -lt $tools.Count; $i++) {
            Write-Host ('    {0,-3} {1,-18} {2}' -f ($i + 1), $tools[$i].Name, $tools[$i].Purpose)
        }
        Write-Host ''

        $pick = Read-IcLine -Prompt "Utility number (1-$($tools.Count))" -Pattern '^\d+$'
        $idx = [int]$pick
        if ($idx -lt 1 -or $idx -gt $tools.Count) { Write-IcLog 'Number out of range.' -Level WARN; return }
        $tool = $tools[$idx - 1].Name

        if (Read-IcYesNo -Prompt "Show $tool help first?" -Default $true) {
            Get-IcToolHelp -ToolName $tool -Show | Out-Null
        }

        $argString = Read-IcLine -Prompt "Arguments for $tool (blank for none)" -AllowEmpty
        $argList = @()
        if ($argString) {
            # Respect quoted arguments.
            $argList = @([regex]::Matches($argString, '(?:[^\s"]+|"[^"]*")+') |
                         ForEach-Object { $_.Value.Trim('"') })
        }

        Write-IcLog ("Command: $tool " + ($argList -join ' ')) -Level INFO

        if ($argString -match (Get-IcPattern -Name 'DestructiveArgument')) {
            if (-not (Confirm-IcDestructive -Action "run $tool with those arguments" `
                                            -Target ($argList -join ' ') `
                                            -Impact 'The arguments look like they change or delete state. Be certain they are correct.')) { return }
        }

        $res = Invoke-IcTool -Label ('raw_' + ($tool -replace '\.\w+$','')) -FilePath $script:Ctx.Tools[$tool] -ArgumentList $argList
        Write-IcResult -Item "$tool $($argList -join ' ')" -Status $(if ($res.Succeeded) { 'Pass' } else { 'Fail' }) `
                       -Detail "exit $($res.ExitCode); log $($res.LogPath)" | Out-Null
    }
}
