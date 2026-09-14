function Invoke-IcServiceHealth {
    <# Report Horizon service state; optionally restart a selected service. #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'ServiceHealth' -Body {
        $svcs = @(Get-IcHorizonServices)
        if (-not $svcs) {
            Write-IcLog 'No Horizon-related services found on this host.' -Level WARN
            Write-IcResult -Item 'Horizon services' -Status Warn -Detail 'none found' | Out-Null
            return
        }

        Write-Host ''
        Write-Host ('    {0,-3} {1,-34} {2,-11} {3,-10} {4}' -f '#','SERVICE','STATE','STARTUP','DISPLAY NAME') -ForegroundColor White
        Write-Host ('    {0}' -f ('-' * 104)) -ForegroundColor DarkGray

        $i = 0
        foreach ($s in $svcs) {
            $i++
            $color = if ($s.State -eq 'Running') { 'Green' }
                     elseif ($s.StartMode -eq 'Disabled') { 'DarkGray' }
                     else { 'Yellow' }
            Write-Host ('    {0,-3} {1,-34} {2,-11} {3,-10} {4}' -f $i, $s.Name, $s.State, $s.StartMode, $s.DisplayName) -ForegroundColor $color
            Write-IcLog ('service {0} state={1} startup={2} path={3}' -f $s.Name, $s.State, $s.StartMode, $s.PathName) -Level DEBUG
            $status = if ($s.State -eq 'Running') { 'Pass' } elseif ($s.StartMode -eq 'Disabled') { 'Info' } else { 'Warn' }
            Write-IcResult -Item "service: $($s.Name)" -Status $status -Detail "$($s.State) | $($s.StartMode) | $($s.DisplayName)" | Out-Null
        }

        $problem = @($svcs | Where-Object { $_.State -ne 'Running' -and $_.StartMode -eq 'Auto' })
        if ($problem) {
            Write-IcLog ("Automatic services not running: " + (($problem | ForEach-Object { $_.Name }) -join ', ')) -Level WARN
        } else {
            Write-IcLog 'All automatic Horizon services are running.' -Level OK
        }

        if (-not (Test-IcInteractive)) { return }
        if (-not (Read-IcYesNo -Prompt 'Start or restart one of these services?' -Default $false)) { return }

        $pick = Read-IcLine -Prompt "Service number (1-$($svcs.Count))" -Pattern '^\d+$' -PatternHelp 'Enter a number from the list.'
        $idx = [int]$pick
        if ($idx -lt 1 -or $idx -gt $svcs.Count) { Write-IcLog 'Number out of range.' -Level WARN; return }
        $target = $svcs[$idx - 1]

        $impact = 'Restarting a Connection Server service disconnects administrators and can briefly interrupt brokering for users.'
        if (-not (Confirm-IcDestructive -Action 'restart service' -Target $target.Name -Impact $impact)) { return }

        try {
            if ($target.State -eq 'Running') {
                Write-IcLog "Restarting $($target.Name)..." -Level INFO
                Restart-Service -Name $target.Name -Force -ErrorAction Stop
            } else {
                Write-IcLog "Starting $($target.Name)..." -Level INFO
                Start-Service -Name $target.Name -ErrorAction Stop
            }
            Start-Sleep -Seconds 3
            $now = Get-Service -Name $target.Name -ErrorAction Stop
            Write-IcLog "$($target.Name) is now $($now.Status)" -Level $(if ($now.Status -eq 'Running') { 'OK' } else { 'WARN' })
            Write-IcResult -Item "service restart: $($target.Name)" -Status Changed -Detail "now $($now.Status)" | Out-Null
        } catch {
            Write-IcLog "Service operation failed: $($_.Exception.Message)" -Level ERROR
            Write-IcResult -Item "service restart: $($target.Name)" -Status Fail -Detail $_.Exception.Message | Out-Null
        }
    }
}
