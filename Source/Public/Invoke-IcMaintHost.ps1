function Invoke-IcMaintHost {
    <#
      IcMaint.cmd for one ESXi host: drain the instant-clone parent VMs before
      the host is patched (ON), or return it to service (OFF). For several
      hosts, or the Disable ParentVMs guidance, use Invoke-IcParentVmMenu.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'IcMaint' -Body {
        if (-not (Test-IcIcMaintPresent)) { return }

        Show-IcIcMaintSummary
        Get-IcToolHelp -ToolName 'IcMaint.cmd' -Show | Out-Null

        # IcMaint takes -vc, -uid, -hostName, -maintenance and the optional
        # -skipCertVeri. It has no -clientId and no password option.
        $conn = Read-IcIcMaintConnection

        $esxHost = Read-IcLine -Prompt 'ESXi host name exactly as vCenter shows it (not an IP address)' `
                               -Default ([string]$script:Ctx.Config.EsxiHost) `
                               -Pattern '^[A-Za-z0-9][A-Za-z0-9\.\-_]*$' -PatternHelp 'Enter the host name vCenter displays, no scheme or path.' `
                               -Validate { param($v) $v -notmatch '^\d{1,3}(\.\d{1,3}){3}$' } `
                               -ValidateHelp 'IcMaint needs the host name vCenter shows, not an IP address.'
        $script:Ctx.Config.EsxiHost = $esxHost

        $mode = Read-IcLine -Prompt 'Maintenance (ON or OFF)' -Default 'ON' `
                            -Pattern '^(?i)(ON|OFF)$' -PatternHelp 'Enter ON or OFF.'
        $mode = $mode.ToUpperInvariant()

        if ($mode -eq 'ON') {
            if (-not (Confirm-IcDestructive -Action 'IcMaint.cmd -maintenance ON (remove instant-clone parent VMs)' `
                                            -Target "$esxHost (via $($conn.VCenter))" `
                                            -Impact 'Horizon removes the cp-parent VMs from that host and places no new ones there. Pools that need a parent there re-create one after maintenance is turned OFF.')) { return }
        } else {
            Write-IcLog "Clearing InstantClone.Maintenance on $esxHost so it accepts instant clones again." -Level INFO
            if (-not (Read-IcYesNo -Prompt 'Proceed?' -Default $true)) { return }
        }

        $summary = Invoke-IcIcMaintBatch -VCenter $conn.VCenter -User $conn.User -HostName @($esxHost) `
                                         -Mode $mode -SkipCertVeri:$conn.SkipCertVeri

        if ($summary.Succeeded -gt 0 -and $mode -eq 'ON') {
            Write-IcLog "Check the $esxHost annotation in vCenter: InstantClone.Maintenance should be set, and the cp-parent VMs gone." -Level INFO
            Write-IcLog 'Run this again with OFF once the host is back in service.' -Level WARN
        }
    }
}
