<#
  Find the Horizon install, the tools folder and the utilities in it.
  Nothing about the install location is hard-coded.
#>

function Test-IcElevated {
    [OutputType([bool])] param()
    try {
        $id = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        return ([System.Security.Principal.WindowsPrincipal]$id).IsInRole(
            [System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch { return $false }
}

function Get-IcHorizonServices {
    <# Every Windows service that looks like part of Horizon / ADAM. #>
    [CmdletBinding()] param()
    $pattern = (Get-IcPattern -Name 'ServiceName')
    try {
        Get-CimInstance -ClassName Win32_Service -ErrorAction Stop |
            Where-Object { $_.Name -match $pattern -or $_.DisplayName -match $pattern } |
            Sort-Object DisplayName
    } catch {
        Write-IcLog "Could not enumerate services: $($_.Exception.Message)" -Level WARN
        @()
    }
}

function Find-IcHorizonRoot {
    <#
      Locate the Horizon install root (the folder containing Server\tools\bin).
      Omnissa-branded builds install under C:\Program Files\Omnissa\Horizon;
      upgraded-from-VMware systems keep C:\Program Files\VMware\VMware View.
    #>
    [CmdletBinding()] param()

    $candidates = [System.Collections.Generic.List[string]]::new()

    # 1. Registry install paths.
    $regPaths = @(
        'HKLM:\SOFTWARE\Omnissa\Horizon'
        'HKLM:\SOFTWARE\Omnissa\Horizon\Installer'
        'HKLM:\SOFTWARE\Omnissa\OmnissaView'
        'HKLM:\SOFTWARE\VMware, Inc.\VMware VDM'
        'HKLM:\SOFTWARE\VMware, Inc.\Installer'
    )
    foreach ($rp in $regPaths) {
        try {
            $key = Get-ItemProperty -LiteralPath $rp -ErrorAction Stop
            foreach ($name in 'InstallPath','ProductPath','Path','InstallLocation') {
                $val = $key.PSObject.Properties[$name]
                if ($val -and $val.Value) {
                    $candidates.Add(([string]$val.Value).TrimEnd('\'))
                    Write-IcLog "Registry hint: $rp\$name = $($val.Value)" -Level DEBUG
                }
            }
        } catch { }
    }

    # 2. Derive the root from a running Horizon service binary path.
    foreach ($svc in (Get-IcHorizonServices)) {
        $p = $svc.PathName
        if (-not $p) { continue }
        $exe = ([regex]::Match($p, '^\s*"?([^"]+\.exe)')).Groups[1].Value
        if (-not $exe) { continue }
        $m = [regex]::Match($exe, '(?i)^(.*?)\\Server\\(bin|tools|jre)\\')
        if ($m.Success) {
            $candidates.Add($m.Groups[1].Value)
            Write-IcLog "Service hint: $($svc.Name) -> $($m.Groups[1].Value)" -Level DEBUG
        }
    }

    # 3. Well-known defaults.
    foreach ($pf in @($env:ProgramFiles, ${env:ProgramFiles(x86)}) | Where-Object { $_ }) {
        $candidates.Add((Join-Path $pf 'Omnissa\Horizon'))
        $candidates.Add((Join-Path $pf 'Omnissa\OmnissaView'))
        $candidates.Add((Join-Path $pf 'VMware\VMware View'))
    }

    foreach ($c in $candidates) {
        if ($c -and (Test-Path -LiteralPath (Join-Path $c 'Server\tools\bin'))) {
            Write-IcLog "Horizon root: $c" -Level OK
            return $c
        }
    }

    # 4. Last resort: shallow scan of Program Files for */Server/tools/bin.
    Write-IcLog 'No known install path matched; scanning Program Files (this can take a moment)...' -Level DEBUG
    foreach ($pf in @($env:ProgramFiles, ${env:ProgramFiles(x86)}) | Where-Object { $_ }) {
        try {
            $hit = Get-ChildItem -LiteralPath $pf -Directory -Depth 2 -ErrorAction SilentlyContinue |
                   ForEach-Object { Join-Path $_.FullName 'Server\tools\bin' } |
                   Where-Object { Test-Path -LiteralPath $_ } |
                   Select-Object -First 1
            if ($hit) {
                $root = (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $hit)))
                Write-IcLog "Horizon root found by scan: $root" -Level OK
                return $root
            }
        } catch { }
    }

    return $null
}

function Get-IcRootFromToolsPath {
    <#
      The install root that owns a tools\bin folder: <root>\Server\tools\bin
      is three levels below <root>, not two. Find-IcHorizonRoot returns the
      folder that CONTAINS Server, so every other way of setting
      $Ctx.HorizonRoot has to agree with it - Invoke-IcPrereqCheck builds
      the jre path from HorizonRoot and would otherwise look in the wrong
      place.
    #>
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$ToolsPath)
    return (Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $ToolsPath)))
}

function Resolve-IcToolsPath {
    <# Establish $Ctx.ToolsPath from the parameter, saved config, discovery, or a prompt. #>
    [CmdletBinding()]
    param([string]$Override)

    $tryPaths = @()
    if ($Override)                          { $tryPaths += $Override }
    if ($script:Ctx.Config.ToolsPath)       { $tryPaths += [string]$script:Ctx.Config.ToolsPath }

    foreach ($p in $tryPaths) {
        if (Test-Path -LiteralPath $p) {
            $script:Ctx.ToolsPath   = (Resolve-Path -LiteralPath $p).Path
            $script:Ctx.HorizonRoot = Get-IcRootFromToolsPath -ToolsPath $script:Ctx.ToolsPath
            Write-IcLog "Tools folder: $($script:Ctx.ToolsPath)" -Level OK
            return $true
        }
        Write-IcLog "Configured tools path does not exist: $p" -Level WARN
    }

    $root = Find-IcHorizonRoot
    if ($root) {
        $script:Ctx.HorizonRoot = $root
        $script:Ctx.ToolsPath   = Join-Path $root 'Server\tools\bin'
        Write-IcLog "Tools folder: $($script:Ctx.ToolsPath)" -Level OK
        return $true
    }

    Write-IcLog 'Could not locate <HorizonRoot>\Server\tools\bin automatically.' -Level ERROR
    Write-IcLog 'Expected on a Connection Server at e.g. C:\Program Files\Omnissa\Horizon\Server\tools\bin' -Level INFO
    Write-IcLog '  (or C:\Program Files\VMware\VMware View\Server\tools\bin on upgraded systems)' -Level INFO

    if (-not (Test-IcInteractive)) { return $false }

    $answer = Read-IcLine -Prompt 'Full path to the Horizon tools\bin folder (blank to continue without it)' -AllowEmpty
    if (-not $answer) { return $false }
    if (-not (Test-Path -LiteralPath $answer)) {
        Write-IcLog "Path not found: $answer" -Level ERROR
        return $false
    }
    $script:Ctx.ToolsPath   = (Resolve-Path -LiteralPath $answer).Path
    $script:Ctx.HorizonRoot = Get-IcRootFromToolsPath -ToolsPath $script:Ctx.ToolsPath
    return $true
}

function Update-IcToolInventory {
    <# Populate $Ctx.Tools with the utilities actually present. #>
    [CmdletBinding()] param()
    $script:Ctx.Tools = @{}
    if (-not $script:Ctx.ToolsPath) { return }

    foreach ($t in $script:KnownTools) {
        $full = Join-Path $script:Ctx.ToolsPath $t.Name
        if (Test-Path -LiteralPath $full) {
            $script:Ctx.Tools[$t.Name] = $full
            Write-IcLog "Found $($t.Name)" -Level DEBUG
        }
    }
    Write-IcLog "$($script:Ctx.Tools.Count) of $($script:KnownTools.Count) known utilities present in $($script:Ctx.ToolsPath)" -Level INFO
}

function Get-IcDbChkToolName {
    <#
      Every file name the pool and machine database utility is looked for
      under, in preference order: horizondbchk.cmd (Omnissa, KB 2118050),
      horizondbcheck.cmd (an alternate name reported on 2603), viewdbchk.cmd
      (VMware-branded builds). Each must also be an entry in tools.psd1, or
      Update-IcToolInventory never records it.
    #>
    [OutputType([string[]])]
    param()
    return @('horizondbchk.cmd', 'horizondbcheck.cmd', 'viewdbchk.cmd')
}

function Get-IcDbChkTool {
    <# The first database utility from Get-IcDbChkToolName that is installed. #>
    [CmdletBinding()] param()
    foreach ($n in (Get-IcDbChkToolName)) {
        if ($script:Ctx.Tools.ContainsKey($n)) { return $n }
    }
    return $null
}

function Get-IcHorizonVersion {
    <# Installed Horizon product name/version from the uninstall registry keys. #>
    [CmdletBinding()] param()
    $keys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    try {
        Get-ItemProperty -Path $keys -ErrorAction SilentlyContinue |
            Where-Object { $_.DisplayName -match (Get-IcPattern -Name 'ConnectionServerService') } |
            Select-Object -Property DisplayName, DisplayVersion, Publisher, InstallDate -Unique
    } catch { @() }
}
