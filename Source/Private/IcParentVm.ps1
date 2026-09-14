<#
  Instant-clone parent VM maintenance: IcMaint.cmd argument building and
  batching, host-list parsing, and the PowerCLI host report.

  Horizon Console "Disable ParentVMs" (Settings > Servers > vCenter Servers >
  More) is a per-vCenter setting with no documented REST or command-line
  equivalent. The documented programmatic route is IcMaint.cmd, one ESXi
  host at a time, which is what this file drives.
#>

function Show-IcIcMaintSummary {
    <# What IcMaint.cmd does, printed before any host is touched. #>
    [CmdletBinding()]
    param()

    Write-Host ''
    Write-Host '    What IcMaint.cmd does' -ForegroundColor White
    Write-Host '    ---------------------' -ForegroundColor DarkGray
    Write-Host '      ON   sets the host annotation InstantClone.Maintenance = 1. Horizon then removes' -ForegroundColor Gray
    Write-Host '           the cp-parent VMs from that host and places no new ones there. The' -ForegroundColor Gray
    Write-Host '           Maintenance Utilities guide describes value 2 as "parent VMs removed".' -ForegroundColor Gray
    Write-Host '      OFF  clears the annotation so the host takes instant clones again.' -ForegroundColor Gray
    Write-Host ''
    Write-Host '    IcMaint prompts "Please enter vCenter Password" itself. It needs a real console,' -ForegroundColor Gray
    Write-Host '    so its output is not captured; the process log keeps the command and exit code.' -ForegroundColor Gray
    Write-Host ''
    Write-Host '    This does NOT put the host into vSphere maintenance mode, and it does not' -ForegroundColor Yellow
    Write-Host '    move running desktops. Existing clones keep running until they are' -ForegroundColor Yellow
    Write-Host '    refreshed or deleted; evacuate or drain them yourself if that matters.' -ForegroundColor Yellow
    Write-Host ''
}

function Show-IcParentVmGuidance {
    <# The documented choices for patching instant-clone hosts. #>
    [CmdletBinding()]
    param()

    $lines = @(
        @{ Color = 'White'; Text = '    Patching or upgrading ESXi hosts that run instant clones' }
        @{ Color = 'DarkGray'; Text = '    ----------------------------------------------------------' }
        @{ Color = 'Cyan'; Text = '    1. Whole vCenter - Horizon Console "Disable ParentVMs"' }
        @{ Color = 'Gray'; Text = '       Settings > Servers > vCenter Servers > select the vCenter > More > Disable ParentVMs.' }
        @{ Color = 'Gray'; Text = '       Use it for a vSphere Lifecycle Manager / Update Manager remediation, then select' }
        @{ Color = 'Gray'; Text = '       Enable ParentVMs when it finishes. Horizon documents no REST or command-line' }
        @{ Color = 'Gray'; Text = '       switch for this setting, so the toolkit does not change it for you.' }
        @{ Color = 'Cyan'; Text = '    2. One host at a time - IcMaint.cmd (options 3 and 4 of this menu)' }
        @{ Color = 'Gray'; Text = '       -maintenance ON drains the parent VMs from a host; OFF returns it to service.' }
        @{ Color = 'Cyan'; Text = '    3. Opt a cluster out - KB 80369' }
        @{ Color = 'Gray'; Text = '       The cluster custom attribute InstantClone.SkipMaintenance = 1 tells Horizon to' }
        @{ Color = 'Gray'; Text = '       skip instant-clone maintenance handling for that cluster (option 5).' }
        @{ Color = 'Cyan'; Text = '    Horizon 2306 and later' }
        @{ Color = 'Gray'; Text = '       Parent VMs are not created by default. One appears only when a host runs 12 or' }
        @{ Color = 'Gray'; Text = '       more VMs of the same pool. A host with no cp-parent VMs (option 2) needs no drain.' }
        @{ Color = 'Yellow'; Text = '    None of these put a host into vSphere maintenance mode or move running desktops.' }
    )
    Write-Host ''
    foreach ($l in $lines) { Write-Host $l.Text -ForegroundColor $l.Color }
    Write-Host ''
}

function ConvertTo-IcHostNameList {
    <#
      Turn typed or file text into a clean ESXi host-name list: split on
      commas, semicolons and whitespace, drop blanks and # comments, refuse IP
      addresses (IcMaint -hostName wants the vCenter name), and de-duplicate
      without regard to case while keeping the original order.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param([AllowEmptyString()][AllowNull()][string]$Text = '')

    $seen  = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $out   = [System.Collections.Generic.List[string]]::new()
    $ipv4  = Get-IcPattern -Name 'IpV4Address'
    $name  = Get-IcPattern -Name 'EsxiHostName'

    foreach ($line in ([string]$Text -split '\r?\n')) {
        $clean = ($line -replace '#.*$', '').Trim()
        if (-not $clean) { continue }
        foreach ($token in ($clean -split '[,;\s]+')) {
            if (-not $token) { continue }
            if ($token -match $ipv4) {
                Write-IcLog "Skipping '$token': IcMaint needs the host name vCenter shows, not an IP address." -Level WARN
                continue
            }
            if ($token -notmatch $name) {
                Write-IcLog "Skipping '$token': not a valid host name." -Level WARN
                continue
            }
            if ($seen.Add($token)) { $out.Add($token) }
        }
    }
    return $out.ToArray()
}

function Get-IcIcMaintArgumentList {
    <#
      IcMaint.cmd arguments, as its commons-cli parser defines them (Horizon
      2603): -vc, -uid, -hostName and -maintenance ON|OFF are required,
      -skipCertVeri is optional. There is no password option: IcMaint reads
      the password from the console.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$VCenter,
        [Parameter(Mandatory)][string]$User,
        [Parameter(Mandatory)][string]$HostName,
        [Parameter(Mandatory)][ValidateSet('ON', 'OFF')][string]$Mode,
        [switch]$SkipCertVeri
    )

    $list = @('-vc', $VCenter, '-uid', $User, '-hostName', $HostName, '-maintenance', $Mode.ToUpperInvariant())
    if ($SkipCertVeri) { $list += '-skipCertVeri' }
    return $list
}

function Test-IcIcMaintPresent {
    <# True when IcMaint.cmd was found in the tools folder. #>
    [OutputType([bool])]
    [CmdletBinding()]
    param()

    if ($script:Ctx.Tools.ContainsKey('IcMaint.cmd')) { return $true }
    Write-IcLog 'IcMaint.cmd is not present in the tools folder on this server.' -Level WARN
    Write-IcResult -Item 'IcMaint.cmd' -Status Skipped -Detail 'utility not found' | Out-Null
    return $false
}

function Read-IcIcMaintConnection {
    <#
      Prompt for the vCenter, user and certificate choice IcMaint needs, and
      remember them in the config. No password is asked for here.
    #>
    [CmdletBinding()]
    param()

    $vc = Read-IcLine -Prompt 'vCenter Server FQDN' -Default ([string]$script:Ctx.Config.VCenterServer) `
                      -Pattern '^[A-Za-z0-9\.\-_:]+$' -PatternHelp 'Enter a host name, no scheme or path.'
    $uid = Read-IcLine -Prompt 'vCenter user (UPN form, e.g. administrator@vsphere.local)' -Default ([string]$script:Ctx.Config.VCenterUser)
    $skip = Read-IcYesNo -Prompt 'Skip vCenter certificate verification (-skipCertVeri)?' `
                         -Default ([bool]$script:Ctx.Config.SkipCertVerification)

    $script:Ctx.Config.VCenterServer        = $vc
    $script:Ctx.Config.VCenterUser          = $uid
    $script:Ctx.Config.SkipCertVerification = $skip

    return [pscustomobject]@{
        VCenter      = $vc
        User         = $uid
        SkipCertVeri = [bool]$skip
    }
}

function Invoke-IcIcMaintBatch {
    <#
      Run IcMaint.cmd once per host, attached to the console so it can read
      the vCenter password. Returns a count summary. A failure on one host
      asks whether to carry on with the rest.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$VCenter,
        [Parameter(Mandatory)][string]$User,
        [Parameter(Mandatory)][string[]]$HostName,
        [Parameter(Mandatory)][ValidateSet('ON', 'OFF')][string]$Mode,
        [switch]$SkipCertVeri
    )

    $Mode    = $Mode.ToUpperInvariant()
    $summary = [pscustomobject]@{
        Requested = $HostName.Count
        Succeeded = 0
        Failed    = 0
        NotRun    = 0
    }

    if ($script:Ctx.DryRun) {
        foreach ($h in $HostName) {
            $argList = Get-IcIcMaintArgumentList -VCenter $VCenter -User $User -HostName $h -Mode $Mode -SkipCertVeri:$SkipCertVeri
            Write-IcLog ('[DRY-RUN] would run: IcMaint.cmd ' + ($argList -join ' ')) -Level INFO
            Write-IcResult -Item "IcMaint -maintenance $Mode" -Status DryRun -Detail "host=$h" | Out-Null
        }
        $summary.NotRun = $HostName.Count
        return $summary
    }

    if (-not (Test-IcInteractive)) {
        Write-IcLog 'IcMaint.cmd reads the vCenter password from the console, so it cannot run unattended.' -Level WARN
        Write-IcResult -Item "IcMaint -maintenance $Mode" -Status Skipped -Detail 'needs an interactive console' | Out-Null
        $summary.NotRun = $HostName.Count
        return $summary
    }

    $tool = $script:Ctx.Tools['IcMaint.cmd']
    $i = 0
    foreach ($h in $HostName) {
        $i++
        $argList = Get-IcIcMaintArgumentList -VCenter $VCenter -User $User -HostName $h -Mode $Mode -SkipCertVeri:$SkipCertVeri
        Write-IcLog ('Host {0} of {1}: {2}' -f $i, $HostName.Count, $h) -Level STEP
        Write-IcLog ('Command: IcMaint.cmd ' + ($argList -join ' ')) -Level INFO
        Write-IcLog 'IcMaint will ask "Please enter vCenter Password". Type it there; it is not logged.' -Level INFO

        $safe = $h -replace '[^A-Za-z0-9\-_\.]', '_'
        $res  = Invoke-IcTool -Console -Label ('icmaint_{0}_{1}' -f $Mode.ToLowerInvariant(), $safe) `
                              -FilePath $tool -ArgumentList $argList

        if ($res.Succeeded) {
            $summary.Succeeded++
            Write-IcResult -Item "IcMaint -maintenance $Mode" -Status Changed `
                           -Detail "host=$h; exit 0; confirm the InstantClone.Maintenance annotation in vCenter; log $($res.LogPath)" | Out-Null
            continue
        }

        $summary.Failed++
        Write-IcResult -Item "IcMaint -maintenance $Mode" -Status Fail -Detail "host=$h; exit $($res.ExitCode); log $($res.LogPath)" | Out-Null
        if ($i -lt $HostName.Count) {
            if (-not (Read-IcYesNo -Prompt 'IcMaint failed on this host. Continue with the remaining hosts?' -Default $false)) {
                $summary.NotRun = $HostName.Count - $i
                Write-IcLog "$($summary.NotRun) host(s) not processed." -Level WARN
                break
            }
        }
    }

    Write-IcLog ('IcMaint {0}: {1} succeeded, {2} failed, {3} not run.' -f $Mode, $summary.Succeeded, $summary.Failed, $summary.NotRun) -Level INFO
    return $summary
}

function Connect-IcParentVmVCenter {
    <#
      Load PowerCLI and connect to vCenter. Returns the VIServer, or $null
      after logging why (PowerCLI missing, no credentials, connection error).
      PowerCLI is never installed for you.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Purpose)

    $mod = Get-Module -ListAvailable -Name 'VMware.VimAutomation.Core', 'VCF.PowerCLI.VimAutomation.Core' -ErrorAction SilentlyContinue |
        Select-Object -First 1
    if (-not $mod) {
        Write-IcLog 'PowerCLI is not installed. To add it yourself: Install-Module VMware.PowerCLI -Scope CurrentUser' -Level ERROR
        Write-IcResult -Item $Purpose -Status Skipped -Detail 'PowerCLI not installed' | Out-Null
        return $null
    }
    Import-Module $mod.Name -ErrorAction Stop

    $vc = Read-IcLine -Prompt 'vCenter Server FQDN' -Default ([string]$script:Ctx.Config.VCenterServer) `
                      -Pattern '^[A-Za-z0-9\.\-_:]+$' -PatternHelp 'Enter a host name, no scheme or path.'
    $cred = Get-IcCredential -Message "vCenter credentials for $vc" -UserName ([string]$script:Ctx.Config.VCenterUser)
    if (-not $cred) {
        Write-IcLog 'No credentials entered.' -Level WARN
        Write-IcResult -Item $Purpose -Status Skipped -Detail 'no credentials' | Out-Null
        return $null
    }
    $script:Ctx.Config.VCenterServer = $vc
    $script:Ctx.Config.VCenterUser   = $cred.UserName

    try {
        Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Confirm:$false -Scope Session -ErrorAction SilentlyContinue | Out-Null
    } catch {
        Write-IcLog "Could not relax PowerCLI certificate checking: $($_.Exception.Message)" -Level DEBUG
    }

    try {
        return (Connect-VIServer -Server $vc -Credential $cred -ErrorAction Stop)
    } catch {
        Write-IcLog "Could not connect to ${vc}: $($_.Exception.Message)" -Level ERROR
        Write-IcResult -Item $Purpose -Status Fail -Detail "connect to $vc failed" | Out-Null
        return $null
    }
}

function Disconnect-IcParentVmVCenter {
    <# Disconnect a session opened by Connect-IcParentVmVCenter; never throws. #>
    [CmdletBinding()]
    param($Server)

    if (-not $Server) { return }
    try { Disconnect-VIServer -Server $Server -Confirm:$false -ErrorAction SilentlyContinue } catch { Write-IcLog 'Disconnect-VIServer failed.' -Level DEBUG }
}

function Get-IcAnnotationValue {
    <# A custom attribute value on a vSphere entity, or '' if it is not set. #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Entity,
        [Parameter(Mandatory)][string]$Name
    )

    try {
        $a = Get-Annotation -Entity $Entity -CustomAttribute $Name -ErrorAction Stop
        return [string]$a.Value
    } catch {
        return ''
    }
}

function Get-IcParentVmHostReport {
    <#
      One row per ESXi host: cluster, connection state, cp-parent VM count,
      the InstantClone.Maintenance annotation and the cluster's
      InstantClone.SkipMaintenance attribute.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Server,
        [string]$ClusterName
    )

    $parentPattern = Get-IcPattern -Name 'ParentVmName'
    $clusters = if ($ClusterName) { @(Get-Cluster -Server $Server -Name $ClusterName -ErrorAction Stop) }
                else { @(Get-Cluster -Server $Server -ErrorAction Stop) }

    foreach ($cl in $clusters) {
        $skip = Get-IcAnnotationValue -Entity $cl -Name 'InstantClone.SkipMaintenance'
        foreach ($vmHost in @(Get-VMHost -Location $cl -Server $Server -ErrorAction SilentlyContinue)) {
            $parents = @(Get-VM -Location $vmHost -Server $Server -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -match $parentPattern })
            [pscustomobject]@{
                Cluster                 = $cl.Name
                Host                    = $vmHost.Name
                ConnectionState         = [string]$vmHost.ConnectionState
                ParentVmCount           = $parents.Count
                InstantCloneMaintenance = Get-IcAnnotationValue -Entity $vmHost -Name 'InstantClone.Maintenance'
                ClusterSkipMaintenance  = $skip
            }
        }
    }
}

function Select-IcParentVmHost {
    <#
      Pick hosts out of a host report for IcMaint. ON keeps connected hosts
      that hold parent VMs (unless -IncludeEmpty); OFF keeps hosts whose
      InstantClone.Maintenance annotation is set. Clusters with
      InstantClone.SkipMaintenance = 1 are left out with a warning.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]]$Report = @(),
        [Parameter(Mandatory)][ValidateSet('ON', 'OFF')][string]$Mode,
        [switch]$IncludeEmpty
    )

    $picked = foreach ($row in $Report) {
        if ([string]$row.ClusterSkipMaintenance -eq '1') {
            Write-IcLog "Leaving out $($row.Host): cluster $($row.Cluster) has InstantClone.SkipMaintenance = 1." -Level WARN
            continue
        }
        if ($Mode -eq 'ON') {
            if ([string]$row.ConnectionState -notmatch '(?i)^connected$') { continue }
            if (-not $IncludeEmpty -and [int]$row.ParentVmCount -eq 0) { continue }
        } else {
            if ([string]::IsNullOrWhiteSpace([string]$row.InstantCloneMaintenance) -or [string]$row.InstantCloneMaintenance -eq '0') { continue }
        }
        [string]$row.Host
    }
    return @($picked)
}

function Read-IcParentVmHostList {
    <# Ask where the host list comes from: typed, a text file, or a cluster via PowerCLI. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('ON', 'OFF')][string]$Mode)

    Write-Host ''
    Write-Host '    Hosts from:  1  typed names   2  a text file (one per line, # comments)   3  a cluster (PowerCLI)'
    $src = Read-IcLine -Prompt 'Source' -Default '1' -Pattern '^[123]$' -PatternHelp 'Enter 1, 2 or 3.'

    switch ($src) {
        '1' {
            $text = Read-IcLine -Prompt 'ESXi host names as vCenter shows them (comma or space separated)' `
                                -Default ([string]$script:Ctx.Config.EsxiHost)
            $list = @(ConvertTo-IcHostNameList -Text $text)
            if ($list.Count -eq 1) { $script:Ctx.Config.EsxiHost = $list[0] }
            return $list
        }
        '2' {
            $path = Read-IcLine -Prompt 'Path to the host list file' `
                                -Validate { param($v) Test-Path -LiteralPath $v -PathType Leaf } -ValidateHelp 'That file does not exist.'
            return @(ConvertTo-IcHostNameList -Text (Get-Content -LiteralPath $path -Raw))
        }
        '3' {
            $vi = Connect-IcParentVmVCenter -Purpose "IcMaint $Mode host list"
            if (-not $vi) { return @() }
            try {
                $cluster = Read-IcLine -Prompt 'Cluster name'
                $report  = @(Get-IcParentVmHostReport -Server $vi -ClusterName $cluster)
                $report | Format-Table -AutoSize | Out-String | Write-Host
                $empty = $false
                if ($Mode -eq 'ON') {
                    $empty = Read-IcYesNo -Prompt 'Include hosts that hold no parent VMs?' -Default $false
                }
                return @(Select-IcParentVmHost -Report $report -Mode $Mode -IncludeEmpty:$empty)
            } catch {
                Write-IcLog "Could not read cluster hosts: $($_.Exception.Message)" -Level ERROR
                return @()
            } finally {
                Disconnect-IcParentVmVCenter -Server $vi
            }
        }
    }
    return @()
}
