<#
  vdmadmin sub-menus: one function per command option, each collecting the
  answers for one documented form and handing them to Invoke-IcVdmAdmin.
  Builders throw on an invalid combination; Invoke-IcTask catches that and
  records a Fail result, so nothing half-built is ever sent.
#>

function Read-IcVdmAdminPick {
    <# Print one option's numbered forms and return the selection. #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string[]]$Lines
    )

    Write-Host ''
    Write-Host ('  vdmadmin ' + $Title) -ForegroundColor White
    Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
    foreach ($l in $Lines) {
        $color = if ($l -match '\[(changes|destructive)') { 'Yellow' } else { 'Gray' }
        Write-Host ('    ' + $l) -ForegroundColor $color
    }
    Write-Host '     0  Back'
    Write-Host ''
    return (Read-IcLine -Prompt 'Selection' -Default '0')
}

function Read-IcVdmAdminAuth {
    <#
      Offer "-b user *". vdmadmin then prompts for the password itself, so it
      never passes through the toolkit. Not offered for -R, -T, or where the
      documented syntax omits -b (-NotOffered).
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Option,
        [switch]$NotOffered
    )

    if ($NotOffered -or $Option.ToUpperInvariant() -in @('R', 'T')) { return @() }
    if (-not (Read-IcYesNo -Prompt 'Run as another Administrators-role user (-b user *, vdmadmin asks for the password)?' -Default $false)) {
        return @()
    }
    $user = Read-IcLine -Prompt 'Administrator (DOMAIN\user or user@domain)' `
                        -Pattern (Get-IcPattern -Name 'DomainUserOrUpn') -PatternHelp 'Enter DOMAIN\user or user@domain.'
    return @(Get-IcVdmAdminAuthArgument -Option $Option -UserName $user)
}

function Read-IcVdmAdminFormat {
    <# Ask for an output format out of the ones a form accepts. #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$Allowed,
        [string]$Default = 'text'
    )

    $list = $Allowed -join ', '
    $answer = Read-IcLine -Prompt "Output format ($list)" -Default $Default `
                          -Pattern ('^(?i)(' + ($Allowed -join '|') + ')$') -PatternHelp "Enter one of: $list."
    return $answer.ToLowerInvariant()
}

function Read-IcVdmAdminUser {
    <# A DOMAIN\user answer. #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [string]$Prompt = 'User (DOMAIN\user)',
        [switch]$AllowEmpty
    )

    return (Read-IcLine -Prompt $Prompt -AllowEmpty:$AllowEmpty `
                        -Pattern (Get-IcPattern -Name 'DomainUser') -PatternHelp 'Enter DOMAIN\user.')
}

function Show-IcVdmAdminNotes {
    <# Who can run vdmadmin, how authentication works, and what the toolkit leaves out. #>
    [CmdletBinding()]
    param()

    $lines = @(
        '    vdmadmin runs only as a user in the Horizon Administrators role. "-b user *" runs a'
        '    command as another such user; vdmadmin prompts for that password and nothing is captured.'
        '    -b is never offered for -R or -T, or for -I -eventSyslog (its syntax omits -b).'
        ''
        '    Read-only forms run straight away, even under -DryRun, and their output is saved to'
        '    the results folder. Every state-changing form asks for a typed confirmation first.'
        ''
        '    Not built, because each puts a password on the command line:'
        '      -Q -clientauth -add/-update -password     (the toolkit always uses -genpassword)'
        '      -T -domainauth -add/-update -password'
        '      -I -eventSyslog -enable -path ... -user ... -password ...'
        '    Run those yourself, or use Horizon Console.'
        ''
        '    Kiosk -add/-update print the generated password, so they run attached to the'
        '    console and their output is not logged.'
    )
    Write-Host ''
    foreach ($l in $lines) { Write-Host $l -ForegroundColor Gray }
    Write-Host ''
}

function Invoke-IcVdmAdminAgent {
    <# -A: agent logging and IP address override. #>
    [CmdletBinding()]
    param()

    $choice = Read-IcVdmAdminPick -Title '-A  Horizon Agent logging and IP address override' -Lines @(
        ' 1  Agent status                        -getstatus'
        ' 2  Agent version                       -getversion'
        ' 3  Agent log level                     -getloglevel'
        ' 4  List agent log files                -list'
        ' 5  Copy an agent log file here         -getlogfile -outfile'
        ' 6  Collect a DCT support bundle        -getDCT -outfile'
        ' 7  Show the IP address override        -override -list'
        ' 8  Set the agent log level             -setloglevel     [changes state]'
        ' 9  Set an IP address override          -override -i     [changes state]'
        '10  Remove IP address override(s)       -override -r     [changes state]'
    )
    $ops = @{
        '1'  = 'getstatus'
        '2'  = 'getversion'
        '3'  = 'getloglevel'
        '4'  = 'list'
        '5'  = 'getlogfile'
        '6'  = 'getDCT'
        '7'  = 'overrideList'
        '8'  = 'setloglevel'
        '9'  = 'overrideSet'
        '10' = 'overrideRemove'
    }
    if (-not $ops.ContainsKey($choice)) { return }
    $op = $ops[$choice]

    Invoke-IcTask -Name "VdmAdminA_$op" -Body {
        $p = @{
            Operation = $op
            Desktop   = (Read-IcLine -Prompt 'Desktop pool name (pool ID)')
        }
        $machineOptional = $op -in @('getstatus', 'getversion', 'getloglevel', 'setloglevel', 'overrideRemove')
        $prompt = if ($machineOptional) { 'Machine name (blank = the whole pool)' } else { 'Machine name' }
        $machine = Read-IcLine -Prompt $prompt -AllowEmpty:$machineOptional
        if ($machine) { $p['Machine'] = $machine }

        $impact = ''
        switch ($op) {
            'getlogfile' {
                $p['LogFile'] = Read-IcLine -Prompt 'Agent log file name (see form 4)'
                $p['OutFile'] = Read-IcLine -Prompt 'Save the copy as' `
                                            -Default (Join-Path $script:Ctx.Dirs.Results ('{0}_{1}' -f $machine, $p['LogFile']))
            }
            'getDCT' {
                $p['OutFile'] = Read-IcLine -Prompt 'Save the bundle as' `
                                            -Default (Join-Path $script:Ctx.Dirs.Results ('vdmadmin-dct_{0}_{1}.zip' -f $machine, $script:Ctx.Stamp))
            }
            'setloglevel' {
                $p['Level'] = (Read-IcLine -Prompt 'Log level (normal, debug, trace)' -Default 'debug' `
                                           -Pattern '^(?i)(normal|debug|trace)$' -PatternHelp 'Enter normal, debug or trace.').ToLowerInvariant()
                $impact = 'Changes how much the agent logs. Set it back to normal afterwards.'
            }
            'overrideSet' {
                $p['Address'] = Read-IcLine -Prompt 'IP address or DNS name the agent must report'
                $impact = 'If the agent reports a different address, Horizon Client cannot connect to this machine.'
            }
            'overrideRemove' {
                $impact = if ($machine) { 'Removes the IP address override from this machine.' } else { 'Removes the IP address overrides from every machine in the pool.' }
            }
            default {
                if ($op -ne 'overrideList') { $p['Xml'] = [bool](Read-IcYesNo -Prompt 'XML output?' -Default $false) }
            }
        }

        $argList = @(Get-IcVdmAdminAgentArgument @p)
        $target = if ($machine) { "$machine in pool $($p.Desktop)" } else { "pool $($p.Desktop)" }
        Invoke-IcVdmAdmin -Option 'A' -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option 'A') `
                          -Label "vdmadmin_a_$op" -Target $target -Impact $impact | Out-Null
    }
}

function Invoke-IcVdmAdminFsp {
    <# -F: update foreign security principals. #>
    [CmdletBinding()]
    param()

    Invoke-IcTask -Name 'VdmAdminF' -Body {
        Write-Host ''
        Write-Host '    -F updates the foreign security principals (FSPs) of users from trusted external' -ForegroundColor Gray
        Write-Host '    domains in Active Directory. Run it after changing the trusted external domains.' -ForegroundColor Gray
        Write-Host ''
        $user = Read-IcVdmAdminUser -Prompt 'User to update (DOMAIN\user; blank = ALL users)' -AllowEmpty
        $argList = @(Get-IcVdmAdminFspArgument -User $user)
        if ($user) {
            $target = $user
            $phrase = 'YES'
            $impact = 'Updates this user''s foreign security principal in Active Directory.'
        } else {
            $target = 'all users'
            $phrase = 'ALL USERS'
            $impact = 'Updates the foreign security principals of every user in Active Directory.'
        }
        Invoke-IcVdmAdmin -Option 'F' -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option 'F') `
                          -Label 'vdmadmin_f' -Target $target -Impact $impact -Phrase $phrase | Out-Null
    }
}

function Invoke-IcVdmAdminHealth {
    <# -H: health monitors. #>
    [CmdletBinding()]
    param()

    $choice = Read-IcVdmAdminPick -Title '-H  Health monitors (XML)' -Lines @(
        ' 1  List health monitors                -list -xml'
        ' 2  List the instances of a monitor     -list -monitorid -xml'
        ' 3  Show one monitor instance           -monitorid -instanceid -xml'
    )
    if ($choice -notin @('1', '2', '3')) { return }

    Invoke-IcTask -Name "VdmAdminH_$choice" -Body {
        $p = @{}
        if ($choice -in @('2', '3')) {
            $p['MonitorId'] = Read-IcLine -Prompt 'Monitor (CBMonitor, DBMonitor, DomainMonitor, SGMonitor, VCMonitor)' -Default 'VCMonitor' `
                                          -Pattern '^(?i)(CBMonitor|DBMonitor|DomainMonitor|SGMonitor|VCMonitor)$' -PatternHelp 'Enter one of the five monitor IDs.'
        }
        if ($choice -eq '3') { $p['InstanceId'] = Read-IcLine -Prompt 'Instance ID (from form 2)' }
        $argList = @(Get-IcVdmAdminHealthArgument @p)
        Invoke-IcVdmAdmin -Option 'H' -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option 'H') `
                          -Label "vdmadmin_h_$choice" -Target ([string]$p['MonitorId']) | Out-Null
    }
}

function Invoke-IcVdmAdminReport {
    <# -I: reports, and Syslog-format event logging. #>
    [CmdletBinding()]
    param()

    $choice = Read-IcVdmAdminPick -Title '-I  Reports and Syslog-format event logging' -Lines @(
        ' 1  List reports and views              -list'
        ' 2  Run a report                        -report -view -xml|-csv'
        ' 3  Disable Syslog event logging        -eventSyslog -disable            [changes state]'
        ' 4  Enable Syslog events, local only    -eventSyslog -enable -localOnly  [changes state]'
        ' 5  Enable Syslog events to a UNC path  -eventSyslog -enable -path       [changes state]'
    )
    if ($choice -notin @('1', '2', '3', '4', '5')) { return }

    Invoke-IcTask -Name "VdmAdminI_$choice" -Body {
        switch ($choice) {
            '1' {
                $fmt = Read-IcVdmAdminFormat -Allowed @('text', 'xml')
                $argList = @(Get-IcVdmAdminReportArgument -Operation list -Format $fmt)
                Invoke-IcVdmAdmin -Option 'I' -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option 'I') -Label 'vdmadmin_i_list' | Out-Null
            }
            '2' {
                $report = Read-IcLine -Prompt 'Report name (e.g. events)' -Default 'events'
                $view   = Read-IcLine -Prompt 'View name (e.g. user_events)' -Default 'user_events'
                $datePattern = Get-IcPattern -Name 'VdmAdminDate'
                $start = Read-IcLine -Prompt 'Start date yyyy-MM-dd-HH:mm:ss (blank = none)' -AllowEmpty -Pattern $datePattern -PatternHelp 'Use yyyy-MM-dd-HH:mm:ss.'
                $end   = Read-IcLine -Prompt 'End date yyyy-MM-dd-HH:mm:ss (blank = none)' -AllowEmpty -Pattern $datePattern -PatternHelp 'Use yyyy-MM-dd-HH:mm:ss.'
                $fmt   = Read-IcVdmAdminFormat -Allowed @('csv', 'xml') -Default 'csv'
                $argList = @(Get-IcVdmAdminReportArgument -Operation report -Report $report -View $view -StartDate $start -EndDate $end -Format $fmt)
                Invoke-IcVdmAdmin -Option 'I' -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option 'I') `
                                  -Label "vdmadmin_i_report_$report" -Target "$report/$view" | Out-Null
            }
            '3' {
                $argList = @(Get-IcVdmAdminSyslogArgument -Operation disable)
                Invoke-IcVdmAdmin -Option 'I' -ArgumentList $argList -Label 'vdmadmin_i_syslog_disable' -Target 'Syslog event logging' `
                                  -Impact 'Horizon stops writing Syslog-format event log files.' | Out-Null
            }
            '4' {
                $argList = @(Get-IcVdmAdminSyslogArgument -Operation enableLocal)
                Invoke-IcVdmAdmin -Option 'I' -ArgumentList $argList -Label 'vdmadmin_i_syslog_local' -Target 'Syslog event logging' `
                                  -Impact 'Horizon writes Syslog-format event files on this server (%PROGRAMDATA%\Omnissa\Horizon\events on 2512 and later).' | Out-Null
            }
            '5' {
                Write-IcLog 'The toolkit does not build the -user/-password form. If the share needs its own account, run that command yourself or use Horizon Console.' -Level INFO
                $path = Read-IcLine -Prompt 'UNC path (\\server\share\folder)' -Pattern (Get-IcPattern -Name 'UncPath') -PatternHelp 'Enter a UNC path such as \\server\share\events.'
                $argList = @(Get-IcVdmAdminSyslogArgument -Operation enablePath -Path $path)
                Invoke-IcVdmAdmin -Option 'I' -ArgumentList $argList -Label 'vdmadmin_i_syslog_path' -Target $path `
                                  -Impact 'Horizon writes Syslog-format event files to this share.' | Out-Null
            }
        }
    }
}

function Invoke-IcVdmAdminAssign {
    <# -L: assign or unassign dedicated machines. #>
    [CmdletBinding()]
    param()

    $choice = Read-IcVdmAdminPick -Title '-L  Dedicated machine assignment' -Lines @(
        ' 1  Assign a machine to a user          -d -m -u       [changes state]'
        ' 2  Remove all assignments on a machine -d -m -r       [changes state]'
        ' 3  Remove a user''s assignment         -d -u -r       [changes state]'
    )
    if ($choice -notin @('1', '2', '3')) { return }

    Invoke-IcTask -Name "VdmAdminL_$choice" -Body {
        $pool = Read-IcLine -Prompt 'Dedicated pool name (pool ID)'
        switch ($choice) {
            '1' {
                $machine = Read-IcLine -Prompt 'Machine name'
                $user = Read-IcVdmAdminUser
                $argList = @(Get-IcVdmAdminAssignArgument -Operation assign -Desktop $pool -Machine $machine -User $user)
                $target = "$machine -> $user"
                $impact = 'The user owns this machine for the life of the VM. Only entitled users, one machine per user per pool.'
            }
            '2' {
                $machine = Read-IcLine -Prompt 'Machine name'
                $argList = @(Get-IcVdmAdminAssignArgument -Operation unassign -Desktop $pool -Machine $machine)
                $target = $machine
                $impact = 'Every user assignment on this machine is removed.'
            }
            '3' {
                $user = Read-IcVdmAdminUser
                $argList = @(Get-IcVdmAdminAssignArgument -Operation unassign -Desktop $pool -User $user)
                $target = $user
                $impact = 'This user''s machine assignment in the pool is removed.'
            }
        }
        Invoke-IcVdmAdmin -Option 'L' -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option 'L') `
                          -Label "vdmadmin_l_$choice" -Target "$target (pool $pool)" -Impact $impact | Out-Null
    }
}

function Invoke-IcVdmAdminMachine {
    <# -M: machine information, and space reclamation. #>
    [CmdletBinding()]
    param()

    $choice = Read-IcVdmAdminPick -Title '-M  Machine information and space reclamation' -Lines @(
        ' 1  Machine information by machine      -m'
        ' 2  Machine information by user / pool  -u [-d]'
        ' 3  Mark for space reclamation          -d -m -markForSpaceReclamation  [changes state]'
    )
    if ($choice -notin @('1', '2', '3')) { return }

    Invoke-IcTask -Name "VdmAdminM_$choice" -Body {
        switch ($choice) {
            '1' {
                $machine = Read-IcLine -Prompt 'Machine name'
                $fmt = Read-IcVdmAdminFormat -Allowed @('text', 'xml', 'csv')
                $argList = @(Get-IcVdmAdminMachineArgument -Operation info -Machine $machine -Format $fmt)
                $target = $machine
                $impact = ''
            }
            '2' {
                $user = Read-IcVdmAdminUser -Prompt 'User (DOMAIN\user; blank = none)' -AllowEmpty
                $pool = Read-IcLine -Prompt 'Pool name (blank = any)' -AllowEmpty
                $fmt = Read-IcVdmAdminFormat -Allowed @('text', 'xml', 'csv')
                $argList = @(Get-IcVdmAdminMachineArgument -Operation info -User $user -Desktop $pool -Format $fmt)
                $target = (@($user, $pool) | Where-Object { $_ }) -join ' in '
                $impact = ''
            }
            '3' {
                $pool = Read-IcLine -Prompt 'Pool name'
                $machine = Read-IcLine -Prompt 'Instant-clone machine name'
                $argList = @(Get-IcVdmAdminMachineArgument -Operation reclaim -Desktop $pool -Machine $machine)
                $target = "$machine in pool $pool"
                $impact = 'Starts disk space reclamation on the instant clone. Nothing happens during a blackout period; applies to non-vSAN datastores before vSphere 6.7.'
            }
        }
        Invoke-IcVdmAdmin -Option 'M' -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option 'M') `
                          -Label "vdmadmin_m_$choice" -Target $target -Impact $impact | Out-Null
    }
}

function Invoke-IcVdmAdminDomainFilter {
    <# -N: domain filters. #>
    [CmdletBinding()]
    param()

    $choice = Read-IcVdmAdminPick -Title '-N  Domain filters' -Lines @(
        ' 1  Show the domain filter lists        -domains -list'
        ' 2  Show the active domains here        -domains -list -active'
        ' 3  Add a domain to a list              -domains -add        [changes state]'
        ' 4  Remove a domain from a list         -domains -remove     [changes state]'
        ' 5  Clear a list                        -domains -removeall  [changes state]'
    )
    if ($choice -notin @('1', '2', '3', '4', '5')) { return }

    Invoke-IcTask -Name "VdmAdminN_$choice" -Body {
        $label = "vdmadmin_n_$choice"
        if ($choice -in @('1', '2')) {
            $op = if ($choice -eq '1') { 'list' } else { 'listActive' }
            $xml = [bool](Read-IcYesNo -Prompt 'XML output?' -Default $false)
            $argList = @(Get-IcVdmAdminDomainFilterArgument -Operation $op -Xml:$xml)
            Invoke-IcVdmAdmin -Option 'N' -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option 'N') -Label $label | Out-Null
            return
        }

        $list = (Read-IcLine -Prompt 'Which list (exclude, include, search)' -Default 'exclude' `
                             -Pattern '^(?i)(exclude|include|search)$' -PatternHelp 'Enter exclude, include or search.').ToLowerInvariant()
        $server = Read-IcLine -Prompt 'Connection Server name (blank = the whole group)' -AllowEmpty
        $scope = if ($server) { "Connection Server $server" } else { 'every Connection Server in the group' }
        $phrase = 'YES'

        switch ($choice) {
            '3' {
                $domain = Read-IcLine -Prompt 'Domain NetBIOS name' -Pattern (Get-IcPattern -Name 'NetBiosName') -PatternHelp 'Enter the NetBIOS name, not the DNS name.'
                $argList = @(Get-IcVdmAdminDomainFilterArgument -Operation add -List $list -Domain $domain -Server $server)
                $target = "$domain on the $list list"
            }
            '4' {
                $domain = Read-IcLine -Prompt 'Domain NetBIOS name' -Pattern (Get-IcPattern -Name 'NetBiosName') -PatternHelp 'Enter the NetBIOS name, not the DNS name.'
                $argList = @(Get-IcVdmAdminDomainFilterArgument -Operation remove -List $list -Domain $domain -Server $server)
                $target = "$domain on the $list list"
            }
            '5' {
                $argList = @(Get-IcVdmAdminDomainFilterArgument -Operation removeAll -List $list -Server $server)
                $target = "the whole $list list"
                $phrase = 'CLEAR'
            }
        }
        $impact = "Changes which domains Horizon offers, for $scope. Horizon uses only the first non-empty list: server exclusion, group exclusion, server inclusion, group inclusion."
        Invoke-IcVdmAdmin -Option 'N' -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option 'N') `
                          -Label $label -Target $target -Impact $impact -Phrase $phrase | Out-Null
    }
}

function Invoke-IcVdmAdminUnentitled {
    <# -O (machines) or -P (policies) of users who are no longer entitled. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('O', 'P')][string]$Option)

    $what = if ($Option -eq 'O') { 'machines still assigned to' } else { 'policies on the desktops of' }
    Invoke-IcTask -Name "VdmAdmin$Option" -Body {
        Write-IcLog "vdmadmin -${Option}: $what users who are no longer entitled." -Level INFO
        $order = (Read-IcLine -Prompt 'Order by (none, machine, user)' -Default 'machine' `
                              -Pattern '^(?i)(none|machine|user)$' -PatternHelp 'Enter none, machine or user.').ToLowerInvariant()
        $p = @{ Order = $order }
        $fmt = Read-IcVdmAdminFormat -Allowed @('text', 'xml', 'html')
        if ($fmt -eq 'xml') {
            $p['Xml'] = $true
            $p['NoXslt'] = $true
        } elseif ($fmt -eq 'html') {
            $p['Xml'] = $true
            $xslt = Read-IcLine -Prompt 'Your own XSL stylesheet (blank = the Horizon default)' -AllowEmpty `
                                -Validate { param($v) Test-Path -LiteralPath $v -PathType Leaf } -ValidateHelp 'That file does not exist.'
            if ($xslt) { $p['XsltPath'] = $xslt }
        }
        $argList = @(Get-IcVdmAdminUnentitledArgument @p)
        Invoke-IcVdmAdmin -Option $Option -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option $Option) `
                          -Label ('vdmadmin_' + $Option.ToLowerInvariant()) | Out-Null
    }
}

function Invoke-IcVdmAdminKiosk {
    <# -Q: clients in kiosk mode. #>
    [CmdletBinding()]
    param()

    $choice = Read-IcVdmAdminPick -Title '-Q  Clients in kiosk mode' -Lines @(
        ' 1  Show the kiosk account defaults     -clientauth -getdefaults'
        ' 2  List kiosk clients                  -clientauth -list'
        ' 3  Add a kiosk client account          -clientauth -add -genpassword     [changes state]'
        ' 4  Regenerate a client password        -clientauth -update -genpassword  [changes state]'
        ' 5  Remove a kiosk client account       -clientauth -remove               [changes state]'
        ' 6  Remove ALL kiosk client accounts    -clientauth -removeall -force     [destructive]'
        ' 7  Set the kiosk account defaults      -clientauth -setdefaults          [changes state]'
        ' 8  Enable kiosk authentication         -enable -s                        [changes state]'
        ' 9  Disable kiosk authentication        -disable -s                       [changes state]'
    )
    if ($choice -notin @('1', '2', '3', '4', '5', '6', '7', '8', '9')) { return }

    Invoke-IcTask -Name "VdmAdminQ_$choice" -Body {
        $label  = "vdmadmin_q_$choice"
        $target = ''
        $impact = ''
        $phrase = 'YES'
        $console = $false

        switch ($choice) {
            '1' {
                $xml = [bool](Read-IcYesNo -Prompt 'XML output?' -Default $false)
                $argList = @(Get-IcVdmAdminKioskArgument -Operation getDefaults -Xml:$xml)
            }
            '2' {
                $xml = [bool](Read-IcYesNo -Prompt 'XML output?' -Default $false)
                $argList = @(Get-IcVdmAdminKioskArgument -Operation list -Xml:$xml)
            }
            { $_ -in @('3', '4', '5') } {
                $p = @{
                    Domain   = (Read-IcLine -Prompt 'Domain for the client account (e.g. MYORG)')
                    ClientId = (Read-IcLine -Prompt 'Client ID (MAC address, or a custom- name of at most 20 characters)' `
                                            -Pattern (Get-IcPattern -Name 'KioskClientId') -PatternHelp 'Enter a MAC address or a name of at most 20 characters.')
                }
                $target = "$($p.ClientId) in $($p.Domain)"
                if ($choice -eq '3') {
                    $p['Operation'] = 'add'
                    $ou = Read-IcLine -Prompt 'OU distinguished name (blank = the default)' -AllowEmpty
                    if ($ou) { $p['OrganizationalUnit'] = $ou }
                    $group = Read-IcLine -Prompt 'Group, pre-Windows 2000 name (blank = the default)' -AllowEmpty
                    if ($group) { $p['Group'] = $group }
                    $desc = Read-IcLine -Prompt 'Description (blank = none)' -AllowEmpty
                    if ($desc) { $p['Description'] = $desc }
                    $impact = 'Creates an Active Directory user account for this client with a generated 16-character password.'
                    $console = $true
                } elseif ($choice -eq '4') {
                    $p['Operation'] = 'update'
                    $desc = Read-IcLine -Prompt 'New description (blank = unchanged)' -AllowEmpty
                    if ($desc) { $p['Description'] = $desc }
                    $impact = 'Replaces the client account password with a new generated one. The client must be given the new password.'
                    $console = $true
                } else {
                    $p['Operation'] = 'remove'
                    $impact = 'Deletes the kiosk client account. The client can no longer connect.'
                }
                $argList = @(Get-IcVdmAdminKioskArgument @p)
            }
            '6' {
                $argList = @(Get-IcVdmAdminKioskArgument -Operation removeAll)
                $target = 'every kiosk client account in the group'
                $impact = 'Deletes ALL kiosk client accounts. No kiosk client can connect until accounts are re-created.'
                $phrase = 'REMOVE ALL'
            }
            '7' {
                $p = @{ Operation = 'setDefaults' }
                $ou = Read-IcLine -Prompt 'Default OU distinguished name (blank = unchanged)' -AllowEmpty
                if ($ou) { $p['OrganizationalUnit'] = $ou }
                $p['PasswordExpiry'] = (Read-IcLine -Prompt 'Password expiry (unchanged, expire, noexpire)' -Default 'unchanged' `
                                                    -Pattern '^(?i)(unchanged|expire|noexpire)$' -PatternHelp 'Enter unchanged, expire or noexpire.').ToLowerInvariant()
                $group = Read-IcLine -Prompt 'Default group (blank = unchanged, "none" = clear it)' -AllowEmpty
                if ($group -ieq 'none') { $p['NoGroup'] = $true } elseif ($group) { $p['Group'] = $group }
                $argList = @(Get-IcVdmAdminKioskArgument @p)
                $target = 'kiosk account defaults (group-wide)'
                $impact = 'Changes the defaults for new kiosk client accounts across the group. An existing OU default cannot be changed this way.'
            }
            { $_ -in @('8', '9') } {
                $server = Read-IcLine -Prompt 'Connection Server NetBIOS name' -Default $env:COMPUTERNAME `
                                      -Pattern (Get-IcPattern -Name 'NetBiosName') -PatternHelp 'Enter the NetBIOS name.'
                $target = "kiosk authentication on $server"
                if ($choice -eq '8') {
                    $require = [bool](Read-IcYesNo -Prompt 'Require clients to supply a password (-requirepassword)?' -Default $false)
                    $argList = @(Get-IcVdmAdminKioskArgument -Operation enable -Server $server -RequirePassword:$require)
                    $impact = 'Kiosk clients can authenticate to this Connection Server.'
                    if ($require) { $impact += ' Clients with generated passwords fail with "Unknown username or bad password".' }
                } else {
                    $argList = @(Get-IcVdmAdminKioskArgument -Operation disable -Server $server)
                    $impact = 'Kiosk clients can no longer connect to their desktops through this Connection Server.'
                }
            }
        }

        if ($console) {
            Write-IcLog 'vdmadmin prints the generated password. This run is attached to the console and its output is not logged.' -Level WARN
        }
        Invoke-IcVdmAdmin -Option 'Q' -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option 'Q') `
                          -Label $label -Target $target -Impact $impact -Phrase $phrase -Console:$console | Out-Null
    }
}

function Invoke-IcVdmAdminFirstUser {
    <# -R: first user of a machine. #>
    [CmdletBinding()]
    param()

    Invoke-IcTask -Name 'VdmAdminR' -Body {
        Write-IcLog 'vdmadmin -R only works with agents older than View Agent 5.1. For current agents use the Events database.' -Level WARN
        $ip = Read-IcLine -Prompt 'Machine IP address' -Pattern (Get-IcPattern -Name 'IpV4Address') -PatternHelp 'Enter an IPv4 address.'
        $argList = @(Get-IcVdmAdminFirstUserArgument -Address $ip)
        Invoke-IcVdmAdmin -Option 'R' -ArgumentList $argList -Label 'vdmadmin_r' -Target $ip | Out-Null
    }
}

function Invoke-IcVdmAdminServerRemove {
    <# -S: remove a Connection Server entry. #>
    [CmdletBinding()]
    param()

    Invoke-IcTask -Name 'VdmAdminS' -Body {
        $lines = @(
            '    Remove a Connection Server entry - do these first, in order:'
            '      1  Uninstall Connection Server from that host.'
            '      2  Remove "ADAM Instance OmnissaVDMDS" (and OmnissaVDMDSG if it was in a pod federation).'
            '      3  Run this from ANOTHER Connection Server.'
            '      4  If the removed server held the AD LDS schema master role, seize it afterwards'
            '         with -X form 5. Without that, future Connection Server installs and upgrades fail.'
        )
        Write-Host ''
        foreach ($l in $lines) { Write-Host $l -ForegroundColor Yellow }
        Write-Host ''

        $server = Read-IcLine -Prompt 'NetBIOS name of the Connection Server to remove' `
                              -Pattern (Get-IcPattern -Name 'NetBiosName') -PatternHelp 'Enter the NetBIOS name.'
        if ($env:COMPUTERNAME -and $server -ieq $env:COMPUTERNAME) {
            Write-IcLog 'Refusing: run -S from a different Connection Server than the one being removed.' -Level ERROR
            Write-IcResult -Item "vdmadmin -S $server" -Status Skipped -Detail 'target is this server' | Out-Null
            return
        }
        $argList = @(Get-IcVdmAdminServerRemoveArgument -Server $server)
        Invoke-IcVdmAdmin -Option 'S' -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option 'S') `
                          -Label 'vdmadmin_s' -Target $server -Phrase $server.ToUpperInvariant() `
                          -Impact 'Removes this server''s entry from the replicated Horizon configuration. Back up ADAM first (main menu item 2).' | Out-Null
    }
}

function Invoke-IcVdmAdminDomainAuth {
    <# -T: administrator secondary credentials (list and remove only). #>
    [CmdletBinding()]
    param()

    $choice = Read-IcVdmAdminPick -Title '-T  Secondary credentials for administrators' -Lines @(
        ' 1  List an administrator''s credentials   -domainauth -list'
        ' 2  Remove one credential                  -domainauth -remove     [changes state]'
        ' 3  Remove all of an owner''s credentials  -domainauth -removeall  [changes state]'
        '    (-add and -update take a plain-text password and are not offered)'
    )
    if ($choice -notin @('1', '2', '3')) { return }

    Invoke-IcTask -Name "VdmAdminT_$choice" -Body {
        $owner = Read-IcVdmAdminUser -Prompt 'Horizon administrator that owns the credentials (DOMAIN\user)'
        switch ($choice) {
            '1' {
                $argList = @(Get-IcVdmAdminDomainAuthArgument -Operation list -Owner $owner)
                $target = $owner
                $impact = ''
            }
            '2' {
                $user = Read-IcVdmAdminUser -Prompt 'Account in the trusted domain (DOMAIN\user)'
                $argList = @(Get-IcVdmAdminDomainAuthArgument -Operation remove -Owner $owner -User $user)
                $target = "$user for $owner"
                $impact = 'The administrator loses access to users and groups in that one-way trusted domain.'
            }
            '3' {
                $argList = @(Get-IcVdmAdminDomainAuthArgument -Operation removeAll -Owner $owner)
                $target = "all secondary credentials of $owner"
                $impact = 'The administrator loses access to every one-way trusted domain.'
            }
        }
        Invoke-IcVdmAdmin -Option 'T' -ArgumentList $argList -Label "vdmadmin_t_$choice" -Target $target -Impact $impact | Out-Null
    }
}

function Invoke-IcVdmAdminUserInfo {
    <# -U: information about a user. #>
    [CmdletBinding()]
    param()

    Invoke-IcTask -Name 'VdmAdminU' -Body {
        $user = Read-IcVdmAdminUser
        $xml = [bool](Read-IcYesNo -Prompt 'XML output?' -Default $false)
        $argList = @(Get-IcVdmAdminUserArgument -User $user -Xml:$xml)
        Invoke-IcVdmAdmin -Option 'U' -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option 'U') `
                          -Label 'vdmadmin_u' -Target $user | Out-Null
    }
}

function Invoke-IcVdmAdminLock {
    <# -V: unlock or lock machines. #>
    [CmdletBinding()]
    param()

    $choice = Read-IcVdmAdminPick -Title '-V  Unlock or lock machines (only for desktops left in a wrong state)' -Lines @(
        ' 1  Unlock machines in a pool           -e -d -m          [changes state]'
        ' 2  Unlock a VM by vCenter path         -e -vcdn -vmpath  [changes state]'
        ' 3  Lock machines in a pool             -p -d -m          [changes state]'
        ' 4  Lock a VM by vCenter path           -p -vcdn -vmpath  [changes state]'
    )
    if ($choice -notin @('1', '2', '3', '4')) { return }

    Invoke-IcTask -Name "VdmAdminV_$choice" -Body {
        $op = if ($choice -in @('1', '2')) { 'unlock' } else { 'lock' }
        if ($choice -in @('1', '3')) {
            $pool = Read-IcLine -Prompt 'Pool name'
            $names = Read-IcLine -Prompt 'Machine name(s), comma or space separated'
            $machines = @($names -split '[,;\s]+' | Where-Object { $_ })
            $argList = @(Get-IcVdmAdminLockArgument -Operation $op -Desktop $pool -Machine $machines)
            $target = '{0} machine(s) in pool {1}: {2}' -f $machines.Count, $pool, ($machines -join ', ')
        } else {
            Write-IcLog 'Use the path form only when the VM''s ADAM entry no longer exists.' -Level INFO
            $dn = Read-IcLine -Prompt 'vCenter Server DN (ADSI Edit, OU=Properties)'
            $path = Read-IcLine -Prompt 'VM inventory path (vCenter VMs and Templates)'
            $argList = @(Get-IcVdmAdminLockArgument -Operation $op -VCenterDn $dn -VmPath $path)
            $target = $path
        }
        Invoke-IcVdmAdmin -Option 'V' -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option 'V') `
                          -Label "vdmadmin_v_$op" -Target $target `
                          -Impact "Forces the machine(s) to $op. Use only on desktops left in an incorrect state, never on working ones." | Out-Null
    }
}

function Invoke-IcVdmAdminCollision {
    <# -X: LDAP entry and schema collisions, and the schema master role. #>
    [CmdletBinding()]
    param()

    $choice = Read-IcVdmAdminPick -Title '-X  LDAP collisions and schema master' -Lines @(
        ' 1  Detect LDAP entry collisions        -collisions'
        ' 2  Detect LDAP schema collisions       -schemacollisions [-global]'
        ' 3  Resolve LDAP entry collisions       -collisions -resolve                 [changes state]'
        ' 4  Resolve LDAP schema collisions      -schemacollisions -resolve [-global] [changes state]'
        ' 5  Seize the schema master role        -seizeSchemaMaster [-global]         [destructive]'
    )
    if ($choice -notin @('1', '2', '3', '4', '5')) { return }

    Invoke-IcTask -Name "VdmAdminX_$choice" -Body {
        $global = $false
        if ($choice -in @('2', '4', '5')) {
            $global = [bool](Read-IcYesNo -Prompt 'Target the global (Cloud Pod Architecture) LDAP instance (-global)?' -Default $false)
        }
        $scope = if ($global) { 'global LDAP instance' } else { 'local LDAP instance' }
        $impact = ''
        $phrase = 'YES'
        switch ($choice) {
            '1' { $argList = @(Get-IcVdmAdminCollisionArgument -Operation collisions) }
            '2' { $argList = @(Get-IcVdmAdminCollisionArgument -Operation schemaCollisions -Global:$global) }
            '3' {
                $argList = @(Get-IcVdmAdminCollisionArgument -Operation collisions -Resolve)
                $impact = 'Changes replicated LDAP data to fix every entry collision found. Back up ADAM first.'
                $phrase = 'RESOLVE'
            }
            '4' {
                $argList = @(Get-IcVdmAdminCollisionArgument -Operation schemaCollisions -Resolve -Global:$global)
                $impact = 'Changes the replicated LDAP schema to fix every collision found. Back up ADAM first.'
                $phrase = 'RESOLVE'
            }
            '5' {
                $argList = @(Get-IcVdmAdminCollisionArgument -Operation seizeSchemaMaster -Global:$global)
                $impact = 'Makes this server the AD LDS schema master. Do this only after the server that held the role has been removed.'
                $phrase = 'SEIZE'
            }
        }
        Invoke-IcVdmAdmin -Option 'X' -ArgumentList $argList -AuthArgument (Read-IcVdmAdminAuth -Option 'X') `
                          -Label "vdmadmin_x_$choice" -Target "$scope on $env:COMPUTERNAME" -Impact $impact -Phrase $phrase | Out-Null
    }
}
