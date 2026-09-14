function Invoke-IcVdmUtilMenu {
    <#
      Sub-menu for vdmutil.cmd: True SSO enrollment servers, connectors and
      SAML authenticators, and URL content redirection settings. vdmutil
      prompts for the administrator password itself, so every run is
      console-attached.
    #>
    [CmdletBinding()] param()

    $tool = 'vdmutil.cmd'
    if (-not $script:Ctx.Tools.ContainsKey($tool)) {
        Write-IcLog "$tool is not present in the tools folder on this server." -Level ERROR
        Wait-IcKey
        return
    }

    $auth = @()
    while ($true) {
        $account = if ($auth.Count -eq 6) { "$($auth[3])\$($auth[1])" } else { 'not set' }
        Write-Host ''
        Write-Host '  True SSO and URL content redirection (vdmutil)' -ForegroundColor White
        Write-Host "  Account: $account" -ForegroundColor DarkGray
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '    E  True SSO enrollment servers                    [changes state]' -ForegroundColor Yellow
        Write-Host '    C  True SSO connectors                            [changes state]' -ForegroundColor Yellow
        Write-Host '    A  True SSO authenticators                        [changes state]' -ForegroundColor Yellow
        Write-Host '    U  URL content redirection settings               [changes state]' -ForegroundColor Yellow
        Write-Host '    K  Change the sign-in account'
        Write-Host '    ?  Authentication, safety and documentation notes'
        Write-Host '    0  Back'
        Write-Host ''

        $choice = Read-IcLine -Prompt 'Selection' -Default '0'
        if ($choice -eq '0') { return }
        if ($choice -eq '?') { Show-IcVdmUtilNotes; Wait-IcKey; continue }
        if ($choice -notin @('E', 'C', 'A', 'U', 'K')) {
            Write-IcLog "Not a valid selection: '$choice'" -Level WARN
            continue
        }

        if ($choice -eq 'K' -or $auth.Count -eq 0) {
            try {
                $auth = @(Read-IcAdminCliAuth -Tool $tool)
            } catch {
                Write-IcLog $_.Exception.Message -Level ERROR
                $auth = @()
                Wait-IcKey
                continue
            }
            if ($choice -eq 'K') { continue }
        }

        switch ($choice) {
            'E' { Invoke-IcVdmUtilEnrollment -AuthArgument $auth; Wait-IcKey }
            'C' { Invoke-IcVdmUtilConnector -AuthArgument $auth; Wait-IcKey }
            'A' { Invoke-IcVdmUtilAuthenticator -AuthArgument $auth; Wait-IcKey }
            'U' { Invoke-IcVdmUtilUrlSetting -AuthArgument $auth; Wait-IcKey }
        }
    }
}
