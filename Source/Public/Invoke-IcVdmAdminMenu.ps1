function Invoke-IcVdmAdminMenu {
    <#
      Sub-menu for vdmadmin.exe, covering every command option in the Horizon
      8 Administration guide (-A -F -H -I -L -M -N -O -P -Q -R -S -T -U -V -X).
      Read-only forms run straight away and save their output; state-changing
      forms need a typed confirmation. Forms that put a password on the
      command line are not offered.
    #>
    [CmdletBinding()] param()

    if (-not $script:Ctx.Tools.ContainsKey('vdmadmin.exe')) {
        Write-IcLog 'vdmadmin.exe is not present in the tools folder on this server.' -Level ERROR
        Wait-IcKey
        return
    }

    while ($true) {
        Write-Host ''
        Write-Host '  vdmadmin command-line administration' -ForegroundColor White
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '    A  Agent logging and IP address override'
        Write-Host '    F  Update foreign security principals            [changes AD]' -ForegroundColor Yellow
        Write-Host '    H  Health monitors'
        Write-Host '    I  Reports and Syslog-format event logging'
        Write-Host '    L  Assign or unassign dedicated machines         [changes state]' -ForegroundColor Yellow
        Write-Host '    M  Machine information and space reclamation'
        Write-Host '    N  Domain filters'
        Write-Host '    O  Machines of unentitled users'
        Write-Host '    P  Policies of unentitled users'
        Write-Host '    Q  Clients in kiosk mode'
        Write-Host '    R  First user of a machine (agents before 5.1)'
        Write-Host '    S  Remove a Connection Server entry              [destructive]' -ForegroundColor Yellow
        Write-Host '    T  Secondary credentials for administrators'
        Write-Host '    U  Information about a user'
        Write-Host '    V  Unlock or lock machines                       [changes state]' -ForegroundColor Yellow
        Write-Host '    X  LDAP collisions and schema master'
        Write-Host '    ?  Authentication, safety and what is not offered'
        Write-Host '    0  Back'
        Write-Host ''

        $choice = Read-IcLine -Prompt 'Selection' -Default '0'
        switch ($choice) {
            'A' { Invoke-IcVdmAdminAgent; Wait-IcKey }
            'F' { Invoke-IcVdmAdminFsp; Wait-IcKey }
            'H' { Invoke-IcVdmAdminHealth; Wait-IcKey }
            'I' { Invoke-IcVdmAdminReport; Wait-IcKey }
            'L' { Invoke-IcVdmAdminAssign; Wait-IcKey }
            'M' { Invoke-IcVdmAdminMachine; Wait-IcKey }
            'N' { Invoke-IcVdmAdminDomainFilter; Wait-IcKey }
            'O' { Invoke-IcVdmAdminUnentitled -Option O; Wait-IcKey }
            'P' { Invoke-IcVdmAdminUnentitled -Option P; Wait-IcKey }
            'Q' { Invoke-IcVdmAdminKiosk; Wait-IcKey }
            'R' { Invoke-IcVdmAdminFirstUser; Wait-IcKey }
            'S' { Invoke-IcVdmAdminServerRemove; Wait-IcKey }
            'T' { Invoke-IcVdmAdminDomainAuth; Wait-IcKey }
            'U' { Invoke-IcVdmAdminUserInfo; Wait-IcKey }
            'V' { Invoke-IcVdmAdminLock; Wait-IcKey }
            'X' { Invoke-IcVdmAdminCollision; Wait-IcKey }
            '?' { Show-IcVdmAdminNotes; Wait-IcKey }
            '0' { return }
            default { Write-IcLog "Not a valid selection: '$choice'" -Level WARN }
        }
    }
}
