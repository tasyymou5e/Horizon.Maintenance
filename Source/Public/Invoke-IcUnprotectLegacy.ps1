function Invoke-IcUnprotectLegacy {
    <# IcUnprotect.cmd: the non-interactive predecessor, still shipped on many builds. #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'IcUnprotect' -Body {
        if (-not $script:Ctx.Tools.ContainsKey('IcUnprotect.cmd')) {
            Write-IcLog 'IcUnprotect.cmd is not present on this build - use iccleanup.cmd instead.' -Level WARN
            return
        }

        Get-IcToolHelp -ToolName 'IcUnprotect.cmd' -Show | Out-Null

        $argList = Get-IcVcArgumentList -ToolName 'IcUnprotect.cmd'

        Write-Host ''
        Write-Host '    -action values (the utility defaults to unprotect if you omit it)' -ForegroundColor White
        Write-Host '      detect      report the internal VMs that are missing a priming tag or' -ForegroundColor Gray
        Write-Host '                  snapshot - report only, changes nothing. Start here.' -ForegroundColor Green
        Write-Host '      unprotect   clear delete protection, leave the VM in place' -ForegroundColor Gray
        Write-Host '      delete      unprotect and then delete the VM' -ForegroundColor Gray
        Write-Host ''
        Write-Host '    Every filter below is optional, and omitting them all means EVERY internal' -ForegroundColor Gray
        Write-Host '    instant-clone VM this vCenter can see. Multiple values go in one string,' -ForegroundColor Gray
        Write-Host '    comma-separated with no spaces:  -vmType template,replica' -ForegroundColor Gray
        Write-Host ''

        $action = Read-IcLine -Prompt 'Action (detect, unprotect or delete)' -Default 'detect' `
                              -Pattern '^(detect|unprotect|delete)$' -PatternHelp 'Enter detect, unprotect or delete.'
        $argList += @('-action', $action)

        $filters = [System.Collections.Generic.List[string]]::new()

        $vmName = Read-IcLine -Prompt 'Optional -vmName (VM name(s), comma-separated, blank to skip)' -AllowEmpty
        if ($vmName) { $argList += @('-vmName', $vmName); $filters.Add("vmName=$vmName") }

        $vmType = Read-IcLine -Prompt 'Optional -vmType (template|replica|parent, comma-separated, blank to skip)' `
                              -AllowEmpty -Pattern '^(template|replica|parent)(,(template|replica|parent))*$' `
                              -PatternHelp 'Use template, replica and/or parent, comma-separated with no spaces.'
        if ($vmType) { $argList += @('-vmType', $vmType); $filters.Add("vmType=$vmType") }

        $esxHost = Read-IcLine -Prompt 'Optional -host (ESXi host name(s), comma-separated, blank to skip)' -AllowEmpty
        if ($esxHost) { $argList += @('-host', $esxHost); $filters.Add("host=$esxHost") }

        $datastore = Read-IcLine -Prompt 'Optional -datastore (datastore name(s), comma-separated, blank to skip)' -AllowEmpty
        if ($datastore) { $argList += @('-datastore', $datastore); $filters.Add("datastore=$datastore") }

        $domain = Read-IcLine -Prompt 'Optional -domain (AD domain of the clones, blank to skip)' -AllowEmpty
        if ($domain) { $argList += @('-domain', $domain); $filters.Add("domain=$domain") }

        if (Read-IcYesNo -Prompt 'Add -includeFolders (also act on the internal ClonePrep VM folders)?' -Default $false) {
            $argList += '-includeFolders'
            $filters.Add('includeFolders')
        }

        if (-not (Test-IcToolFlag -ToolName 'IcUnprotect.cmd' -Flag @('-action'))) { return }

        $target = if ($filters.Count -gt 0) { $filters -join '; ' } else { 'ALL internal instant-clone VMs (no filters given)' }
        if ($action -eq 'detect') {
            Write-IcLog "Detect only - nothing is changed. Scope: $target" -Level INFO
        }
        if ($action -eq 'delete') {
            if (-not (Confirm-IcDestructive -Action 'delete internal instant-clone VMs' -Target $target `
                                            -Impact 'The VMs are unprotected and removed from vCenter. This cannot be undone.')) { return }
        } elseif ($action -eq 'unprotect') {
            Write-IcLog "Unprotect only - objects stay in vCenter but lose delete protection ($target)." -Level INFO
            Write-IcLog 'There is no supported way to re-protect a VM afterwards.' -Level WARN
            if (-not (Read-IcYesNo -Prompt 'Proceed?' -Default $false)) { return }
        }

        $res = Invoke-IcTool -Label "icunprotect_$action" -FilePath $script:Ctx.Tools['IcUnprotect.cmd'] -ArgumentList $argList
        $status = if ($res.Succeeded) { if ($action -eq 'detect') { 'Pass' } else { 'Changed' } } else { 'Fail' }
        Write-IcResult -Item "IcUnprotect -action $action" -Status $status -Detail "target=$target; exit $($res.ExitCode); log $($res.LogPath)" | Out-Null
    }
}
