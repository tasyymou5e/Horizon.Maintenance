<#
  Shared plumbing for the two Java command-line utilities in the tools
  folder, lmvutil.cmd (Cloud Pod Architecture) and vdmutil.cmd (True SSO,
  URL content redirection).

  Both authenticate the same way: --authAs <user> --authDomain <domain>
  --authPassword "*". With "*" the utility prompts for the password on the
  console, so it never passes through the toolkit, the process list or a
  log. That is the only form this module builds, and the runner refuses
  anything else. Because the prompt needs Java's System.console(), every run
  is console-attached and its output is not captured.
#>

function Get-IcAdminCliCommandName {
    <# The first --option on a command line, without the dashes ('' if there is none). --verbose is ignored. #>
    [OutputType([string])]
    [CmdletBinding()]
    param([string[]]$ArgumentList = @())

    foreach ($a in @($ArgumentList)) {
        if ($a -match '^--([A-Za-z]+)$' -and $Matches[1] -ne 'verbose') { return $Matches[1] }
    }
    return ''
}

function Assert-IcCpaName {
    <# A pod, site or global entitlement name: 1 to 64 characters, no leading or trailing space. #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$Value,
        [string]$What = 'The name'
    )
    if ("$Value" -notmatch (Get-IcPattern -Name 'CpaObjectName')) {
        throw "$What must be 1 to 64 characters with no leading or trailing space: '$Value'"
    }
}

function Assert-IcCpaDescription {
    <# A --description value: 1 to 1024 characters. #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Value)
    if (-not $Value -or $Value.Length -gt 1024) { throw 'A description must be 1 to 1024 characters.' }
}

function Assert-IcDomainPrincipal {
    <# A user or group in DOMAIN\name form, as lmvutil and vdmutil --userName / --groupName take it. #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$Value,
        [string]$What = 'The user or group'
    )
    if ("$Value" -notmatch (Get-IcPattern -Name 'DomainPrincipal')) {
        throw "$What must be given as DOMAIN\name: '$Value'"
    }
}

function Assert-IcFqdn {
    <# A fully qualified DNS name. #>
    [CmdletBinding()]
    param(
        [AllowNull()][AllowEmptyString()][string]$Value,
        [string]$What = 'The name'
    )
    if ("$Value" -notmatch (Get-IcPattern -Name 'Fqdn')) {
        throw "$What must be a fully qualified DNS name such as es01.corp.example.com: '$Value'"
    }
}

function Get-IcAdminCliAuthArgument {
    <#
      --authAs user --authDomain domain --authPassword *. There is no
      password parameter: the utility prompts for it.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$UserName,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Domain
    )

    if ($UserName -match '[\\@]') {
        throw "--authAs takes the user name alone; give the domain separately (not DOMAIN\user or user@domain): '$UserName'"
    }
    if ($UserName -notmatch (Get-IcPattern -Name 'BareUserName')) { throw "Not a valid user name for --authAs: '$UserName'" }
    if ($Domain -notmatch (Get-IcPattern -Name 'DomainName')) { throw "--authDomain takes a NetBIOS or DNS domain name: '$Domain'" }
    return @('--authAs', $UserName, '--authDomain', $Domain, '--authPassword', '*')
}

function Assert-IcAdminCliAuthArgument {
    <# Throws unless the auth block is exactly the prompting form, so a real password can never be sent. #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyCollection()][string[]]$AuthArgument)

    $a = @($AuthArgument)
    $ok = $a.Count -eq 6 -and
          $a[0] -ceq '--authAs' -and "$($a[1])" -match (Get-IcPattern -Name 'BareUserName') -and
          $a[2] -ceq '--authDomain' -and "$($a[3])" -match (Get-IcPattern -Name 'DomainName') -and
          $a[4] -ceq '--authPassword' -and $a[5] -ceq '*'
    if (-not $ok) {
        throw 'Authentication must be --authAs <user> --authDomain <domain> --authPassword * (the utility prompts for the password).'
    }
}

function Invoke-IcAdminCli {
    <#
      Run one lmvutil or vdmutil command. State changes go through the typed
      confirmation gate (and are skipped under -DryRun); read-only commands
      still run under -DryRun. Every run is console-attached, because the
      utility prompts for the password, so it needs an interactive session
      and nothing it prints is captured.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('lmvutil.cmd', 'vdmutil.cmd')][string]$Tool,
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [AllowNull()][AllowEmptyCollection()][string[]]$AuthArgument,
        [bool]$StateChange = $true,
        [string]$Label,
        [string]$Target = '',
        [string]$Impact = '',
        [string]$Phrase = 'YES'
    )

    Assert-IcAdminCliAuthArgument -AuthArgument $AuthArgument
    $reserved = @('--authAs', '--authDomain', '--authPassword', '--password')
    if (@($ArgumentList | Where-Object { $_ -in $reserved }).Count -gt 0) {
        throw 'Credentials belong in the authentication block only; the command options may not carry them.'
    }

    $cmd  = Get-IcAdminCliCommandName -ArgumentList $ArgumentList
    $item = ("$Tool --$cmd $Target").Trim()
    if (-not $script:Ctx.Tools.ContainsKey($Tool)) {
        Write-IcLog "$Tool is not present in the tools folder on this server." -Level ERROR
        Write-IcResult -Item $item -Status Skipped -Detail 'utility not found' | Out-Null
        return $null
    }

    $full    = @($AuthArgument) + @($ArgumentList)
    $display = "$Tool " + (ConvertTo-IcCommandLine -ArgumentList $full)
    Write-IcLog "Command: $display" -Level INFO

    if ($StateChange) {
        $tgt = if ($Target) { $Target } else { "$Tool --$cmd" }
        if (-not (Confirm-IcDestructive -Action $display -Target $tgt -Impact $Impact -Phrase $Phrase)) { return $null }
    } elseif ($script:Ctx.DryRun) {
        Write-IcLog "[DRY-RUN] read-only $Tool command still runs." -Level DEBUG
    }

    if (-not (Test-IcInteractive)) {
        Write-IcLog "$Tool prompts for the password on the console, so it is not run unattended." -Level WARN
        Write-IcResult -Item $item -Status Skipped -Detail 'needs an interactive console' | Out-Null
        return $null
    }

    $lbl = if ($Label) { $Label } else { ($Tool -replace '\.cmd$', '') + '_' + $cmd.ToLowerInvariant() }
    $res = Invoke-IcTool -Label $lbl -FilePath $script:Ctx.Tools[$Tool] -ArgumentList $full -DisplayOverride $display -Console

    $detail = "exit $($res.ExitCode); log $($res.LogPath)"
    if (-not $res.Succeeded) {
        Write-IcResult -Item $item -Status Fail -Detail $detail | Out-Null
    } elseif ($StateChange) {
        Write-IcResult -Item $item -Status Changed -Detail $detail | Out-Null
    } else {
        Write-IcResult -Item $item -Status Info -Detail $detail | Out-Null
    }
    return $res
}

function Read-IcAdminCliPick {
    <# Print a sub-menu's numbered commands and return the selection. #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string[]]$Lines
    )

    Write-Host ''
    Write-Host ('  ' + $Title) -ForegroundColor White
    Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
    foreach ($l in $Lines) {
        $color = if ($l -match '\[(changes|destructive)') { 'Yellow' } else { 'Gray' }
        Write-Host ('    ' + $l) -ForegroundColor $color
    }
    Write-Host '     0  Back'
    Write-Host ''
    return (Read-IcLine -Prompt 'Selection' -Default '0')
}

function Read-IcAdminCliAuth {
    <# Ask for the --authAs account and domain. The utility asks for the password itself. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('lmvutil.cmd', 'vdmutil.cmd')][string]$Tool)

    Write-Host ''
    Write-Host "  $Tool signs in as a Horizon administrator. It asks for the password itself;" -ForegroundColor Gray
    Write-Host '  the toolkit only passes --authPassword "*".' -ForegroundColor Gray
    $user = Read-IcLine -Prompt 'Administrator user name (no DOMAIN\ and no @domain)' `
                        -Pattern (Get-IcPattern -Name 'BareUserName') -PatternHelp 'Enter the user name alone, for example admin.'
    $domain = Read-IcLine -Prompt 'Domain (DNS or NetBIOS name)' -Default "$env:USERDOMAIN" `
                          -Pattern (Get-IcPattern -Name 'DomainName') -PatternHelp 'Enter a domain such as CORP or corp.example.com.'
    return @(Get-IcAdminCliAuthArgument -UserName $user -Domain $domain)
}

function Read-IcAdminCliPrincipal {
    <# A DOMAIN\name answer for a user or group. #>
    [OutputType([string])]
    [CmdletBinding()]
    param([ValidateSet('User', 'Group')][string]$Kind = 'User')

    $noun = $Kind.ToLowerInvariant()
    return (Read-IcLine -Prompt "$Kind (DOMAIN\$noun)" -Pattern (Get-IcPattern -Name 'DomainPrincipal') `
                        -PatternHelp "Enter the $noun as DOMAIN\name.")
}

function Read-IcCpaName {
    <# A pod, site or global entitlement name. #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [switch]$AllowEmpty
    )

    return (Read-IcLine -Prompt $Prompt -AllowEmpty:$AllowEmpty -Pattern (Get-IcPattern -Name 'CpaObjectName') `
                        -PatternHelp 'Names are 1 to 64 characters.')
}

function Read-IcAdminCliChoice {
    <# One value out of a fixed list, case-insensitive, returned as the list spells it. '' when empty is allowed and given. #>
    [OutputType([string])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [Parameter(Mandatory)][string[]]$Allowed,
        [string]$Default = '',
        [switch]$AllowEmpty
    )

    $list = $Allowed -join ', '
    $answer = Read-IcLine -Prompt "$Prompt ($list)" -Default $Default -AllowEmpty:$AllowEmpty `
                          -Pattern ('^(?i)(' + ($Allowed -join '|') + ')$') -PatternHelp "Enter one of: $list."
    if (-not $answer) { return '' }
    return @($Allowed | Where-Object { $_ -eq $answer })[0]
}
