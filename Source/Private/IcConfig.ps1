<#
  Load and save config.json. Never holds a secret.
#>

function Import-IcConfig {
    [CmdletBinding()] param()
    $cfg = [ordered]@{}
    foreach ($k in $script:DefaultConfig.Keys) { $cfg[$k] = $script:DefaultConfig[$k] }

    if (Test-Path -LiteralPath $script:Ctx.ConfigPath) {
        try {
            $loaded = Get-Content -LiteralPath $script:Ctx.ConfigPath -Raw -ErrorAction Stop |
                      ConvertFrom-Json -ErrorAction Stop
            foreach ($p in $loaded.PSObject.Properties) {
                if ($cfg.Contains($p.Name)) { $cfg[$p.Name] = $p.Value }
            }
            Write-IcLog "Loaded settings from $($script:Ctx.ConfigPath)" -Level DEBUG
        } catch {
            Write-IcLog "config.json is unreadable ($($_.Exception.Message)); using defaults." -Level WARN
        }
    } else {
        Write-IcLog 'No config.json yet - defaults in use (written on exit).' -Level DEBUG
    }

    $script:Ctx.Config = $cfg
}

function Export-IcConfig {
    [CmdletBinding()] param()
    try {
        $script:Ctx.Config['LastRun']        = (Get-Date).ToString('s')
        $script:Ctx.Config['LastRunVersion'] = $script:ScriptVersion
        $script:Ctx.Config['ToolsPath']      = [string]$script:Ctx.ToolsPath
        [pscustomobject]$script:Ctx.Config |
            ConvertTo-Json -Depth 5 |
            Set-Content -LiteralPath $script:Ctx.ConfigPath -Encoding utf8 -ErrorAction Stop
        Write-IcLog "Settings saved to $($script:Ctx.ConfigPath)" -Level DEBUG
    } catch {
        Write-IcLog "Could not save config.json: $($_.Exception.Message)" -Level WARN
    }
}
