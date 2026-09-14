function Invoke-IcLmvUtilMenu {
    <#
      Sub-menu for lmvutil.cmd, the Cloud Pod Architecture utility: pod
      federation, sites, global entitlements, pool associations, user and
      group entitlements, home sites and the Global Data Layer certificate.
      lmvutil prompts for the administrator password itself, so every run is
      console-attached. --join is not offered (it needs a password argument).
    #>
    [CmdletBinding()] param()

    $tool = 'lmvutil.cmd'
    if (-not $script:Ctx.Tools.ContainsKey($tool)) {
        Write-IcLog "$tool is not present in the tools folder on this server." -Level ERROR
        Wait-IcKey
        return
    }

    $auth = @()
    while ($true) {
        $account = if ($auth.Count -eq 6) { "$($auth[3])\$($auth[1])" } else { 'not set' }
        Write-Host ''
        Write-Host '  Cloud Pod Architecture administration (lmvutil)' -ForegroundColor White
        Write-Host "  Account: $account" -ForegroundColor DarkGray
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '    F  Pod federation: initialize, unjoin, eject      [changes state]' -ForegroundColor Yellow
        Write-Host '    S  Sites                                          [changes state]' -ForegroundColor Yellow
        Write-Host '    G  Global desktop and application entitlements    [changes state]' -ForegroundColor Yellow
        Write-Host '    P  Pool associations                              [changes state]' -ForegroundColor Yellow
        Write-Host '    U  Users and groups                               [changes state]' -ForegroundColor Yellow
        Write-Host '    H  Home sites                                     [changes state]' -ForegroundColor Yellow
        Write-Host '    L  Listings: pods, sites, entitlements, assignments'
        Write-Host '    C  Global Data Layer certificate                  [changes state]' -ForegroundColor Yellow
        Write-Host '    K  Change the sign-in account'
        Write-Host '    ?  Authentication, safety and what is not offered'
        Write-Host '    0  Back'
        Write-Host ''

        $choice = Read-IcLine -Prompt 'Selection' -Default '0'
        if ($choice -eq '0') { return }
        if ($choice -eq '?') { Show-IcLmvUtilNotes; Wait-IcKey; continue }
        if ($choice -notin @('F', 'S', 'G', 'P', 'U', 'H', 'L', 'C', 'K')) {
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
            'F' { Invoke-IcLmvUtilFederation -AuthArgument $auth; Wait-IcKey }
            'S' { Invoke-IcLmvUtilSite -AuthArgument $auth; Wait-IcKey }
            'G' { Invoke-IcLmvUtilEntitlement -AuthArgument $auth; Wait-IcKey }
            'P' { Invoke-IcLmvUtilPool -AuthArgument $auth; Wait-IcKey }
            'U' { Invoke-IcLmvUtilMember -AuthArgument $auth; Wait-IcKey }
            'H' { Invoke-IcLmvUtilHomeSite -AuthArgument $auth; Wait-IcKey }
            'L' { Invoke-IcLmvUtilListing -AuthArgument $auth; Wait-IcKey }
            'C' { Invoke-IcLmvUtilCertificate -AuthArgument $auth; Wait-IcKey }
        }
    }
}
