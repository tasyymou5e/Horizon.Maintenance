<#
  Omnissa Horizon Advisor (Start-HorizonAdvisor.ps1, Horizon 2603): locate
  the script, build an unattended pre-check command line, run it attached to
  the console, and find the reports it writes.

  Rules this file keeps:
    - the Horizon admin password is never put on a command line or logged;
      Advisor prompts for what it needs
    - execution policy is not bypassed and downloaded files are not unblocked
    - the Advisor zip is never extracted, and RSAT is never installed
#>

function Get-IcAdvisorReportDir {
    <# Where Horizon Advisor writes its pre-check reports. #>
    [OutputType([string])]
    [CmdletBinding()]
    param()

    $base = if ($env:ProgramData) { $env:ProgramData } else { 'C:\ProgramData' }
    return (Join-Path $base 'Omnissa\Horizon\logs\HorizonAdvisor\PreCheckReports')
}

function Get-IcAdvisorCandidatePath {
    <# Places to look for Start-HorizonAdvisor.ps1, most specific first. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param()

    $list = [System.Collections.Generic.List[string]]::new()
    if ($script:Ctx.Config.HorizonAdvisorPath) { $list.Add([string]$script:Ctx.Config.HorizonAdvisorPath) }
    if ($script:Ctx.ScriptRoot) {
        $list.Add([string]$script:Ctx.ScriptRoot)
        $parent = Split-Path -Parent ([string]$script:Ctx.ScriptRoot)
        if ($parent) { $list.Add($parent) }
    }
    if ($env:USERPROFILE) {
        $downloads = Join-Path $env:USERPROFILE 'Downloads'
        $list.Add($downloads)
        $list.Add((Join-Path $downloads 'codereview-main'))
    }
    return $list.ToArray()
}

function Find-IcAdvisorScript {
    <#
      Look for Start-HorizonAdvisor.ps1 in each candidate: the file itself, a
      folder that holds it, or a folder one level down. Returns Path (the
      script, or $null) and Zip (an unextracted Advisor zip seen on the way).
    #>
    [CmdletBinding()]
    param([AllowEmptyCollection()][string[]]$Candidate = @())

    $scriptName = 'Start-HorizonAdvisor.ps1'
    $zip = $null

    foreach ($c in $Candidate) {
        if ([string]::IsNullOrWhiteSpace($c)) { continue }
        $c = $c.Trim().Trim('"')

        if (Test-Path -LiteralPath $c -PathType Leaf) {
            $leaf = Split-Path -Leaf $c
            if ($leaf -ieq $scriptName) {
                return [pscustomobject]@{ Path = (Resolve-Path -LiteralPath $c).Path; Zip = $null }
            }
            if (-not $zip -and $leaf -like '*.zip' -and $leaf -like '*Advisor*') { $zip = $c }
            continue
        }
        if (-not (Test-Path -LiteralPath $c -PathType Container)) { continue }

        $direct = Join-Path $c $scriptName
        if (Test-Path -LiteralPath $direct -PathType Leaf) {
            return [pscustomobject]@{ Path = (Resolve-Path -LiteralPath $direct).Path; Zip = $null }
        }
        foreach ($sub in @(Get-ChildItem -LiteralPath $c -Directory -ErrorAction SilentlyContinue)) {
            $nested = Join-Path $sub.FullName $scriptName
            if (Test-Path -LiteralPath $nested -PathType Leaf) {
                return [pscustomobject]@{ Path = $nested; Zip = $null }
            }
        }
        if (-not $zip) {
            $z = Get-ChildItem -LiteralPath $c -Filter '*Horizon-Advisor*.zip' -File -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($z) { $zip = $z.FullName }
        }
    }
    return [pscustomobject]@{ Path = $null; Zip = $zip }
}

function Get-IcAdvisorArgumentList {
    <#
      Start-HorizonAdvisor.ps1 arguments for an unattended run, following the
      parameters of Horizon Advisor 2603. There is deliberately no password
      parameter here: -HorizonAdminPassword takes a SecureString and is left
      for Advisor to prompt for.

      Required by validation type:
        server, vcenter, activedirectory, all : -TargetHorizonVersion
        activedirectory, all                  : -AdFqdn
        vcenter, all                          : -VCenterFqdn and -VCenterVersion
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [ValidateSet('activedirectory', 'vcenter', 'server', 'ldap', 'all')][string]$Validation = 'server',
        [string]$TargetHorizonVersion,
        [string]$AdFqdn,
        [string]$VCenterFqdn,
        [string]$VCenterVersion,
        [string]$HorizonAdminUsername,
        [string]$HorizonDomain,
        [switch]$AcceptSelfSignedCertificate,
        [switch]$Help
    )

    if ($Help) { return @('-Help') }

    $v = $Validation.ToLowerInvariant()
    $list = @('-Flow', 'precheck', '-Validation', $v)

    if ($v -ne 'ldap') {
        if (-not $TargetHorizonVersion) { throw "-TargetHorizonVersion is required for -Validation $v." }
        $list += @('-TargetHorizonVersion', $TargetHorizonVersion)
    }
    if ($v -in @('activedirectory', 'all')) {
        if (-not $AdFqdn) { throw "-AdFqdn is required for -Validation $v." }
        $list += @('-AdFqdn', $AdFqdn)
    }
    if ($v -in @('vcenter', 'all')) {
        if (-not $VCenterFqdn)    { throw "-VCenterFqdn is required for -Validation $v." }
        if (-not $VCenterVersion) { throw "-VCenterVersion is required for -Validation $v." }
        $list += @('-VCenterFqdn', $VCenterFqdn, '-VCenterVersion', $VCenterVersion)
    }
    if ($HorizonAdminUsername) { $list += @('-HorizonAdminUsername', $HorizonAdminUsername) }
    if ($HorizonDomain)        { $list += @('-HorizonDomain', $HorizonDomain) }
    if ($AcceptSelfSignedCertificate) { $list += '-AcceptSelfSignedCertificate' }
    return $list
}

function Get-IcAdvisorShell {
    <#
      The shell to run Advisor in. Advisor is written for Windows PowerShell
      5.x (#requires -Version 5.0) and its pre-check uses the ActiveDirectory
      module, so Windows PowerShell is preferred; pwsh is the fallback.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param()

    if ($env:SystemRoot) {
        $winPs = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        if (Test-Path -LiteralPath $winPs -PathType Leaf) { return $winPs }
    }
    return (Get-Process -Id $PID).Path
}

function Get-IcAdvisorShellArgument {
    <# Shell arguments that run the Advisor script with the given script arguments. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ScriptPath,
        [AllowEmptyCollection()][string[]]$ArgumentList = @()
    )

    return @('-NoProfile', '-File', $ScriptPath) + $ArgumentList
}

function Test-IcAdvisorDownloadMark {
    <#
      True when the script still carries the "downloaded from the internet"
      mark. The toolkit only reports it; unblocking is the operator's call
      after checking the Omnissa signature.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path)

    $zone = Get-Item -LiteralPath $Path -Stream 'Zone.Identifier' -ErrorAction SilentlyContinue
    if ($zone) {
        Write-IcLog "$Path is marked as downloaded from the internet. If the execution policy blocks it, check its Omnissa signature and run Unblock-File yourself; the toolkit will not." -Level WARN
        return $true
    }
    return $false
}

function Get-IcAdvisorReport {
    <# Advisor pre-check reports written at or after -Since, newest first. #>
    [CmdletBinding()]
    param(
        [string]$Path = (Get-IcAdvisorReportDir),
        [datetime]$Since = [datetime]::MinValue
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return @() }
    $p = Get-IcPattern -Name 'AdvisorReportName'
    return @(Get-ChildItem -LiteralPath $Path -File -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match $p -and $_.LastWriteTime -ge $Since } |
        Sort-Object LastWriteTime -Descending)
}
