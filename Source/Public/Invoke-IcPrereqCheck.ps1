function Invoke-IcPrereqCheck {
    <# Validate everything the other tasks depend on; pure reporting, no changes. #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'PrereqCheck' -Body {

        # --- PowerShell / OS -------------------------------------------------
        $psv = $PSVersionTable.PSVersion
        if ($psv.Major -ge 7) {
            Write-IcResult -Item 'PowerShell 7.x' -Status Pass -Detail "$psv ($($PSVersionTable.PSEdition))" | Out-Null
            Write-IcLog "PowerShell $psv" -Level OK
        } else {
            Write-IcResult -Item 'PowerShell 7.x' -Status Fail -Detail "$psv" | Out-Null
            Write-IcLog "PowerShell 7 required, running $psv" -Level ERROR
        }

        $os = try { (Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).Caption } catch { [System.Environment]::OSVersion.VersionString }
        Write-IcResult -Item 'Operating system' -Status Info -Detail $os | Out-Null
        Write-IcLog "OS: $os" -Level INFO

        # --- Elevation -------------------------------------------------------
        if (Test-IcElevated) {
            Write-IcResult -Item 'Elevated session' -Status Pass -Detail "$env:USERDOMAIN\$env:USERNAME" | Out-Null
            Write-IcLog 'Running elevated' -Level OK
        } else {
            Write-IcResult -Item 'Elevated session' -Status Fail -Detail 'not an administrator' | Out-Null
            Write-IcLog 'NOT elevated - the Horizon utilities and service control will fail. Restart PowerShell as administrator.' -Level ERROR
        }

        # --- Horizon install / role -----------------------------------------
        $versions = Get-IcHorizonVersion
        if ($versions) {
            foreach ($v in $versions) {
                Write-IcResult -Item 'Installed product' -Status Info -Detail "$($v.DisplayName) $($v.DisplayVersion)" | Out-Null
                Write-IcLog "$($v.DisplayName) $($v.DisplayVersion)" -Level OK
            }
        } else {
            Write-IcResult -Item 'Installed product' -Status Warn -Detail 'no Horizon Connection Server product found in the uninstall registry' | Out-Null
            Write-IcLog 'No Horizon Connection Server product registered on this host - are you on a Connection Server?' -Level WARN
        }

        # --- Tools folder and utilities -------------------------------------
        if ($script:Ctx.ToolsPath) {
            Write-IcResult -Item 'Tools folder' -Status Pass -Detail $script:Ctx.ToolsPath | Out-Null
        } else {
            Write-IcResult -Item 'Tools folder' -Status Fail -Detail 'not found' | Out-Null
        }

        foreach ($t in $script:KnownTools) {
            if ($script:Ctx.Tools.ContainsKey($t.Name)) {
                Write-IcResult -Item $t.Name -Status Pass -Detail $t.Purpose | Out-Null
                Write-IcLog ('{0,-18} present  - {1}' -f $t.Name, $t.Purpose) -Level INFO
            } else {
                Write-IcResult -Item $t.Name -Status Info -Detail "not present ($($t.Purpose))" | Out-Null
                Write-IcLog ('{0,-18} absent' -f $t.Name) -Level DEBUG
            }
        }

        $dbchk = Get-IcDbChkTool
        if ($dbchk) {
            Write-IcResult -Item 'Database check utility' -Status Pass -Detail $dbchk | Out-Null
            Write-IcLog "Database check utility: $dbchk" -Level OK
        } else {
            $lookedFor = (Get-IcDbChkToolName) -join ', '
            Write-IcResult -Item 'Database check utility' -Status Fail -Detail "none found (looked for $lookedFor)" | Out-Null
            Write-IcLog "No database check utility found (looked for $lookedFor) - pool/machine repair is unavailable." -Level ERROR
        }

        # --- Java runtime used by the .cmd wrappers -------------------------
        if ($script:Ctx.HorizonRoot) {
            $jre = Join-Path $script:Ctx.HorizonRoot 'Server\jre\bin\java.exe'
            if (Test-Path -LiteralPath $jre) {
                Write-IcResult -Item 'Bundled JRE' -Status Pass -Detail $jre | Out-Null
            } else {
                Write-IcResult -Item 'Bundled JRE' -Status Warn -Detail "not at $jre" | Out-Null
                Write-IcLog "Bundled JRE not found at $jre - the .cmd wrappers may fail." -Level WARN
            }
        }

        # --- Services --------------------------------------------------------
        $svcs = Get-IcHorizonServices
        if ($svcs) {
            foreach ($s in $svcs) {
                $status = if ($s.State -eq 'Running') { 'Pass' }
                          elseif ($s.StartMode -eq 'Disabled') { 'Info' }
                          else { 'Warn' }
                Write-IcResult -Item "service: $($s.Name)" -Status $status -Detail "$($s.DisplayName) | $($s.State) | $($s.StartMode)" | Out-Null
            }
            $stopped = $svcs | Where-Object { $_.State -ne 'Running' -and $_.StartMode -eq 'Auto' }
            if ($stopped) {
                Write-IcLog ("Automatic services not running: " + (($stopped | ForEach-Object { $_.Name }) -join ', ')) -Level WARN
            } else {
                Write-IcLog "$($svcs.Count) Horizon-related service(s) found, all automatic ones running" -Level OK
            }
        } else {
            Write-IcResult -Item 'Horizon services' -Status Warn -Detail 'none found' | Out-Null
            Write-IcLog 'No Horizon-related services found on this host.' -Level WARN
        }

        # --- Disk space ------------------------------------------------------
        $driveLetters = [System.Collections.Generic.List[string]]::new()
        foreach ($path in @($env:SystemDrive, $script:Ctx.LogRoot) | Where-Object { $_ }) {
            try   { $q = (Split-Path -Qualifier (Resolve-Path -LiteralPath $path).Path) }
            catch { Write-IcLog "Could not resolve '$path' to a drive: $($_.Exception.Message)" -Level DEBUG; continue }
            if ($q -and -not $driveLetters.Contains($q)) { $driveLetters.Add($q) }
        }
        foreach ($qualifier in $driveLetters) {
            try {
                $drive = Get-PSDrive -Name $qualifier.TrimEnd(':') -ErrorAction Stop
                $freeGb = [math]::Round($drive.Free / 1GB, 1)
                $status = if ($freeGb -lt 2) { 'Fail' } elseif ($freeGb -lt 10) { 'Warn' } else { 'Pass' }
                Write-IcResult -Item "free space $qualifier" -Status $status -Detail "$freeGb GB free" | Out-Null
                Write-IcLog "Free space on $qualifier : $freeGb GB" -Level $(if ($status -eq 'Pass') { 'OK' } else { 'WARN' })
            } catch {
                Write-IcLog "Could not read free space for '$qualifier': $($_.Exception.Message)" -Level DEBUG
            }
        }

        # --- Logging ---------------------------------------------------------
        Write-IcResult -Item 'Log folder' -Status Pass -Detail $script:Ctx.LogRoot | Out-Null
        Write-IcLog "Logs: $($script:Ctx.LogRoot)" -Level OK

        # --- Optional PowerCLI ----------------------------------------------
        $powerCli = Get-Module -ListAvailable -Name 'VMware.VimAutomation.Core','VCF.PowerCLI.VimAutomation.Core' -ErrorAction SilentlyContinue |
                    Select-Object -First 1
        if ($powerCli) {
            Write-IcResult -Item 'PowerCLI' -Status Pass -Detail "$($powerCli.Name) $($powerCli.Version)" | Out-Null
            Write-IcLog "PowerCLI available: $($powerCli.Name) $($powerCli.Version)" -Level OK
        } else {
            Write-IcResult -Item 'PowerCLI' -Status Info -Detail 'not installed (only needed for the vCenter orphan report)' | Out-Null
            Write-IcLog 'PowerCLI not installed - the vCenter orphan cross-reference report will be unavailable.' -Level DEBUG
        }

        Write-IcLog 'Prerequisite check complete.' -Level OK
    }
}
