function Invoke-IcSettings {
    [CmdletBinding()] param()

    while ($true) {
        Write-Host ''
        Write-Host '  Settings' -ForegroundColor White
        Write-Host '  --------' -ForegroundColor DarkGray
        Write-Host ('    1  Tools folder            : {0}' -f $script:Ctx.ToolsPath)
        Write-Host ('    2  Dry-run mode            : {0}' -f $script:Ctx.DryRun)
        Write-Host ('    3  Default vCenter         : {0}' -f $script:Ctx.Config.VCenterServer)
        Write-Host ('    4  Default vCenter user    : {0}' -f $script:Ctx.Config.VCenterUser)
        Write-Host ('    5  Default API server      : {0}' -f $script:Ctx.Config.ApiServer)
        Write-Host ('    6  Default API domain      : {0}' -f $script:Ctx.Config.ApiDomain)
        Write-Host ('    7  Log retention (days)    : {0}' -f $script:Ctx.Config.LogRetentionDays)
        Write-Host ('    8  New-VM grace (days)     : {0}' -f $script:Ctx.Config.OrphanAgeDays)
        Write-Host  '    9  Re-run tool discovery'
        Write-Host ('    A  Horizon Advisor path    : {0}' -f $script:Ctx.Config.HorizonAdvisorPath)
        Write-Host  '    0  Back'
        Write-Host ''
        Write-IcLog 'Settings are saved to instantclonelogs\config.json on exit. Passwords are never stored.' -Level DEBUG

        switch (Read-IcLine -Prompt 'Selection' -Default '0') {
            '1' {
                $p = Read-IcLine -Prompt 'Full path to the tools\bin folder' -Default ([string]$script:Ctx.ToolsPath)
                if (Test-Path -LiteralPath $p) {
                    $script:Ctx.ToolsPath   = (Resolve-Path -LiteralPath $p).Path
                    $script:Ctx.HorizonRoot = Get-IcRootFromToolsPath -ToolsPath $script:Ctx.ToolsPath
                    $script:Ctx.HelpCache   = @{}
                    Update-IcToolInventory
                } else { Write-IcLog "Path not found: $p" -Level ERROR }
            }
            '2' {
                $script:Ctx.DryRun = -not $script:Ctx.DryRun
                Write-IcLog "Dry-run mode is now $($script:Ctx.DryRun)" -Level WARN
            }
            '3' { $script:Ctx.Config.VCenterServer    = Read-IcLine -Prompt 'Default vCenter FQDN' -AllowEmpty -Default ([string]$script:Ctx.Config.VCenterServer) }
            '4' { $script:Ctx.Config.VCenterUser      = Read-IcLine -Prompt 'Default vCenter user' -AllowEmpty -Default ([string]$script:Ctx.Config.VCenterUser) }
            '5' { $script:Ctx.Config.ApiServer        = Read-IcLine -Prompt 'Default Connection Server for the API' -AllowEmpty -Default ([string]$script:Ctx.Config.ApiServer) }
            '6' { $script:Ctx.Config.ApiDomain        = Read-IcLine -Prompt 'Default Horizon admin domain' -AllowEmpty -Default ([string]$script:Ctx.Config.ApiDomain) }
            '7' { $script:Ctx.Config.LogRetentionDays = [int](Read-IcLine -Prompt 'Log retention in days' -Default ([string]$script:Ctx.Config.LogRetentionDays) -Pattern '^\d+$') }
            '8' { $script:Ctx.Config.OrphanAgeDays    = [int](Read-IcLine -Prompt 'Ignore VMs newer than N days in the orphan report' -Default ([string]$script:Ctx.Config.OrphanAgeDays) -Pattern '^\d+$') }
            '9' {
                $script:Ctx.HelpCache = @{}
                if (Resolve-IcToolsPath) { Update-IcToolInventory }
            }
            'A' {
                $p = Read-IcLine -Prompt 'Start-HorizonAdvisor.ps1 or the folder holding it (blank = search)' -AllowEmpty `
                                 -Default ([string]$script:Ctx.Config.HorizonAdvisorPath)
                if ($p -and -not (Test-Path -LiteralPath $p)) { Write-IcLog "Path not found: $p" -Level ERROR }
                else { $script:Ctx.Config.HorizonAdvisorPath = $p }
            }
            '0' { Export-IcConfig; return }
            default { Write-IcLog 'Not a valid selection.' -Level WARN }
        }
    }
}
