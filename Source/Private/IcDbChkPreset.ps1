<#
  Fixed horizondbchk presets: command lines that are run exactly as written,
  with no prompts that could change them.
#>

function Get-IcDbChkScanPresetArgument {
    <#
      Arguments after --scanMachines for the "scan all pools, remove up to 1000"
      preset. The full command line is:

        horizondbchk.cmd --scanMachines --limit 1000 --force --verbose

      Checked against horizondbchk 8.18.0 (Horizon 2603): --scanMachines reads
      --desktopName, --limit and --force; --verbose is a global option. There
      is no --desktopName, so every pool is scanned.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param()

    return @('--limit', '1000', '--force', '--verbose')
}

function Invoke-IcDbChkScanPreset {
    <#
      Run the preset scan. --force means the utility itself never asks before
      it removes a machine, so the typed confirmation here is the only gate.
    #>
    [CmdletBinding()]
    param()

    Invoke-IcTask -Name 'DbChkScanPreset' -Body {
        Write-IcLog 'Preset: scan every pool and remove up to 1000 inconsistent machine records without per-machine prompts.' -Level WARN
        Write-IcLog 'Back up ADAM first (menu item 2). Machines in the Deleting state are not removed by this command.' -Level INFO

        Invoke-IcDbChk -Operation '--scanMachines' -ExtraArgs @(Get-IcDbChkScanPresetArgument) `
                       -Label 'dbchk_scanMachines_preset' -Destructive -Target 'all pools' `
                       -Impact 'Up to 1000 machine(s) are removed from the Horizon database with no further confirmation. Restore needs the ADAM backup from menu item 2.' | Out-Null
    }
}
