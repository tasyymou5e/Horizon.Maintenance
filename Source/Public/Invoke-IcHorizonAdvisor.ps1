function Invoke-IcHorizonAdvisor {
    <#
      Launch Omnissa Horizon Advisor (Start-HorizonAdvisor.ps1) from the
      toolkit: its own interactive menu, an unattended pre-check, its help,
      or a list of the pre-check reports it has written.

      Advisor runs attached to this console so it can show its certificate
      and password prompts. Its output is not captured; the process log keeps
      the command line and exit code, and new reports are listed afterwards.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'HorizonAdvisor' -Body {
        $found = Find-IcAdvisorScript -Candidate (Get-IcAdvisorCandidatePath)
        if (-not $found.Path) {
            if ($found.Zip) {
                Write-IcLog "Found the Advisor download but not the extracted script: $($found.Zip)" -Level WARN
                Write-IcLog 'Extract the zip yourself (the toolkit does not), then point it at Start-HorizonAdvisor.ps1.' -Level INFO
            }
            $entered = Read-IcLine -Prompt 'Path to Start-HorizonAdvisor.ps1 or its folder (blank to cancel)' -AllowEmpty
            if ($entered) { $found = Find-IcAdvisorScript -Candidate @($entered) }
        }
        if (-not $found.Path) {
            Write-IcLog 'Start-HorizonAdvisor.ps1 not found.' -Level ERROR
            Write-IcResult -Item 'Horizon Advisor' -Status Skipped -Detail 'script not found' | Out-Null
            return
        }

        $script:Ctx.Config.HorizonAdvisorPath = $found.Path
        Write-IcLog "Horizon Advisor: $($found.Path)" -Level INFO
        Test-IcAdvisorDownloadMark -Path $found.Path | Out-Null

        $shell = Get-IcAdvisorShell
        $reportDir = Get-IcAdvisorReportDir

        Write-Host ''
        Write-Host '  Horizon Advisor' -ForegroundColor White
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '    1  Open the Advisor menu (Pre-Check, AD LDS Ops, Secure Gateway)'
        Write-Host '    2  Unattended pre-check    -Flow precheck -Validation ...'
        Write-Host '    3  Advisor help            -Help'
        Write-Host '    4  List pre-check reports'
        Write-Host '    0  Back'
        Write-Host ''
        Write-Host '    Advisor shows its certificate prompt on every run and asks for any password' -ForegroundColor Gray
        Write-Host '    it needs itself. Pre-checks need the ActiveDirectory module on this server.' -ForegroundColor Gray
        Write-Host ''

        $choice = Read-IcLine -Prompt 'Selection' -Default '0'
        $advisorArgs = $null
        switch ($choice) {
            '1' {
                if ($script:Ctx.DryRun) {
                    Write-IcLog '[DRY-RUN] the Advisor menu can change AD LDS and Secure Gateway settings, so it is not opened.' -Level WARN
                    Write-IcResult -Item 'Horizon Advisor menu' -Status DryRun -Detail 'not opened' | Out-Null
                    return
                }
                Write-IcLog 'The Advisor menu includes AD LDS and Secure Gateway operations that change settings. Advisor asks before it changes anything.' -Level WARN
                $advisorArgs = @()
            }
            '2' {
                $validation = Read-IcLine -Prompt 'Validation (server, activedirectory, vcenter, ldap, all)' -Default 'server' `
                                          -Pattern '^(?i)(server|activedirectory|vcenter|ldap|all)$' -PatternHelp 'Enter server, activedirectory, vcenter, ldap or all.'
                $validation = $validation.ToLowerInvariant()
                $p = @{ Validation = $validation }
                if ($validation -ne 'ldap') {
                    $p['TargetHorizonVersion'] = Read-IcLine -Prompt 'Target Horizon version' -Default '2603' `
                                                             -Pattern (Get-IcPattern -Name 'VersionNumber') -PatternHelp 'Enter a version such as 2603.'
                }
                if ($validation -in @('activedirectory', 'all')) {
                    $p['AdFqdn'] = Read-IcLine -Prompt 'Active Directory domain FQDN'
                    if (-not (Get-Module -ListAvailable -Name 'ActiveDirectory' -ErrorAction SilentlyContinue)) {
                        Write-IcLog 'The ActiveDirectory module is not visible to this session. Advisor needs it for this validation; the toolkit will not install RSAT.' -Level WARN
                    }
                }
                if ($validation -in @('vcenter', 'all')) {
                    $p['VCenterFqdn']    = Read-IcLine -Prompt 'vCenter Server FQDN' -Default ([string]$script:Ctx.Config.VCenterServer)
                    $p['VCenterVersion'] = Read-IcLine -Prompt 'vCenter version (e.g. 8.0.3)' `
                                                       -Pattern (Get-IcPattern -Name 'VersionNumber') -PatternHelp 'Enter a version such as 8.0.3.'
                }
                $user = Read-IcLine -Prompt 'Horizon admin user name (blank = Advisor asks)' -AllowEmpty -Default ([string]$script:Ctx.Config.ApiUser)
                if ($user) {
                    $p['HorizonAdminUsername'] = $user
                    $p['HorizonDomain'] = Read-IcLine -Prompt 'Horizon admin domain' -Default ([string]$script:Ctx.Config.ApiDomain)
                }
                $p['AcceptSelfSignedCertificate'] = [bool](Read-IcYesNo -Prompt 'Pass -AcceptSelfSignedCertificate?' -Default $false)
                try {
                    $advisorArgs = Get-IcAdvisorArgumentList @p
                } catch {
                    Write-IcLog $_.Exception.Message -Level ERROR
                    Write-IcResult -Item 'Horizon Advisor pre-check' -Status Fail -Detail $_.Exception.Message | Out-Null
                    return
                }
                if ($script:Ctx.DryRun) {
                    Write-IcLog '[DRY-RUN] a pre-check only reads, so it still runs.' -Level DEBUG
                }
            }
            '3' { $advisorArgs = Get-IcAdvisorArgumentList -Help }
            '4' {
                $reports = @(Get-IcAdvisorReport -Path $reportDir)
                if ($reports.Count -eq 0) {
                    Write-IcLog "No pre-check reports in $reportDir" -Level INFO
                } else {
                    $reports | Select-Object LastWriteTime, Length, FullName | Format-Table -AutoSize | Out-String | Write-Host
                }
                Write-IcResult -Item 'Horizon Advisor reports' -Status Info -Detail "$($reports.Count) report(s) in $reportDir" | Out-Null
                return
            }
            '0' { return }
            default {
                Write-IcLog "Not a valid selection: '$choice'" -Level WARN
                return
            }
        }

        if (-not (Test-IcInteractive)) {
            Write-IcLog 'Horizon Advisor prompts on the console, so it is not run unattended.' -Level WARN
            Write-IcResult -Item 'Horizon Advisor' -Status Skipped -Detail 'needs an interactive console' | Out-Null
            return
        }

        $started = Get-Date
        $shellArgs = Get-IcAdvisorShellArgument -ScriptPath $found.Path -ArgumentList $advisorArgs
        Write-IcLog ("Command: Start-HorizonAdvisor.ps1 " + ($advisorArgs -join ' ')).Trim() -Level INFO
        $res = Invoke-IcTool -Console -Label 'horizon_advisor' -FilePath $shell -ArgumentList $shellArgs `
                             -WorkingDirectory (Split-Path -Parent $found.Path)

        $new = @(Get-IcAdvisorReport -Path $reportDir -Since $started.AddSeconds(-5))
        foreach ($r in $new) { Write-IcLog "Report: $($r.FullName)" -Level OK }

        $item = if ($choice -eq '2') { 'Horizon Advisor pre-check' } elseif ($choice -eq '3') { 'Horizon Advisor help' } else { 'Horizon Advisor menu' }
        $status = if ($res.Succeeded) { if ($choice -eq '2') { 'Pass' } else { 'Info' } } else { 'Fail' }
        $detail = "exit $($res.ExitCode); $($new.Count) new report(s); log $($res.LogPath)"
        if (-not $res.Succeeded -and $choice -eq '2') { $detail = "Advisor reported errors ($detail)" }
        Write-IcResult -Item $item -Status $status -Detail $detail | Out-Null
    }
}
