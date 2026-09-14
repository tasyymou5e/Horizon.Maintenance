<#
  All operator input: typed answers, yes/no, secrets, credentials and the
  confirmation gate for anything destructive.
#>

function Test-IcInteractive {
    [OutputType([bool])] param()
    return [bool]$script:Ctx.Interactive
}

function Read-IcLine {
    <# Prompt for a string, with default, validation and full logging of the answer. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [string]$Default = '',
        [switch]$AllowEmpty,
        [string]$Pattern,
        [string]$PatternHelp,
        [scriptblock]$Validate,
        [string]$ValidateHelp = 'Value rejected, try again.'
    )

    if (-not (Test-IcInteractive)) {
        Write-IcLog "Non-interactive: '$Prompt' -> default '$Default'" -Level DEBUG
        return $Default
    }

    while ($true) {
        $suffix = if ($Default) { " [$Default]" } else { '' }
        Write-Host ('  > {0}{1}: ' -f $Prompt, $suffix) -ForegroundColor DarkCyan -NoNewline
        $answer = Read-Host

        if ([string]::IsNullOrWhiteSpace($answer)) { $answer = $Default }
        $answer = $answer.Trim().Trim('"')

        if ([string]::IsNullOrWhiteSpace($answer) -and -not $AllowEmpty) {
            Write-IcLog 'A value is required.' -Level WARN
            continue
        }
        if ($Pattern -and $answer -and $answer -notmatch $Pattern) {
            $msg = if ($PatternHelp) { $PatternHelp } else { "Value does not match the expected format ($Pattern)." }
            Write-IcLog $msg -Level WARN
            continue
        }
        if ($Validate -and $answer) {
            $ok = $false
            try { $ok = [bool](& $Validate $answer) } catch { $ok = $false }
            if (-not $ok) { Write-IcLog $ValidateHelp -Level WARN; continue }
        }

        Write-IcLog "$Prompt = '$answer'" -Level INPUT -NoConsole
        return $answer
    }
}

function Read-IcYesNo {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Prompt,
        [bool]$Default = $false
    )
    if (-not (Test-IcInteractive)) {
        Write-IcLog "Non-interactive: '$Prompt' -> default '$Default'" -Level DEBUG
        return $Default
    }
    $hint = if ($Default) { 'Y/n' } else { 'y/N' }
    while ($true) {
        Write-Host ('  > {0} [{1}]: ' -f $Prompt, $hint) -ForegroundColor DarkCyan -NoNewline
        $answer = (Read-Host).Trim()
        if ([string]::IsNullOrWhiteSpace($answer)) {
            Write-IcLog "$Prompt = $Default (default)" -Level INPUT -NoConsole
            return $Default
        }
        if ($answer -match '^(y|yes)$') { Write-IcLog "$Prompt = yes" -Level INPUT -NoConsole; return $true  }
        if ($answer -match '^(n|no)$')  { Write-IcLog "$Prompt = no"  -Level INPUT -NoConsole; return $false }
        Write-IcLog 'Answer y or n.' -Level WARN
    }
}

function Read-IcSecret {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Prompt)
    Write-IcLog "$Prompt = <secret, not logged>" -Level INPUT -NoConsole
    Write-Host ('  > {0}: ' -f $Prompt) -ForegroundColor DarkCyan -NoNewline
    return (Read-Host -AsSecureString)
}

function Get-IcCredential {
    <#
      Prompt for a credential. BetterCredentials, if installed, shadows
      Get-Credential and changes its behaviour, so call the built-in explicitly.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Message,
        [string]$UserName = ''
    )
    Write-IcLog "Credential prompt: $Message (user hint: '$UserName')" -Level DEBUG
    try {
        if ($UserName) {
            return Microsoft.PowerShell.Security\Get-Credential -UserName $UserName -Message $Message
        }
        return Microsoft.PowerShell.Security\Get-Credential -Message $Message
    } catch {
        Write-IcLog "Credential prompt failed or was cancelled: $($_.Exception.Message)" -Level WARN
        return $null
    }
}

function ConvertFrom-IcSecureString {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Security.SecureString]$Secure)
    $ptr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try   { return [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($ptr) }
    finally { [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($ptr) }
}

function Confirm-IcDestructive {
    <#
      Gate for anything that changes or deletes state: honours -DryRun, requires
      the operator to type a confirmation phrase, and logs the decision.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Action,
        [Parameter(Mandatory)][string]$Target,
        [string]$Impact = '',
        [string]$Phrase = 'YES'
    )

    Write-Host ''
    Write-Host '  +--------------------------------------------------------------+' -ForegroundColor Yellow
    Write-Host '  |  DESTRUCTIVE ACTION - review carefully                       |' -ForegroundColor Yellow
    Write-Host '  +--------------------------------------------------------------+' -ForegroundColor Yellow
    Write-Host ('    Action : {0}' -f $Action) -ForegroundColor Yellow
    Write-Host ('    Target : {0}' -f $Target) -ForegroundColor Yellow
    if ($Impact) { Write-Host ('    Impact : {0}' -f $Impact) -ForegroundColor Yellow }
    Write-Host ''

    Write-IcLog "Destructive action requested: $Action -> $Target" -Level WARN -NoConsole

    if ($script:Ctx.DryRun) {
        Write-IcLog "[DRY-RUN] would $Action on '$Target' - skipped" -Level WARN
        Write-IcResult -Item $Target -Status DryRun -Detail "would $Action" | Out-Null
        return $false
    }

    if (-not (Test-IcInteractive)) {
        Write-IcLog "Non-interactive session refuses destructive action: $Action -> $Target" -Level WARN
        Write-IcResult -Item $Target -Status Skipped -Detail 'destructive action blocked (non-interactive)' | Out-Null
        return $false
    }

    $typed = Read-IcLine -Prompt "Type $Phrase to proceed (anything else cancels)" -AllowEmpty
    if ($typed -ceq $Phrase) {
        Write-IcLog "Operator confirmed: $Action -> $Target" -Level WARN
        return $true
    }

    Write-IcLog "Operator cancelled: $Action -> $Target" -Level INFO
    Write-IcResult -Item $Target -Status Skipped -Detail 'cancelled at confirmation prompt' | Out-Null
    return $false
}

function Wait-IcKey {
    param([string]$Message = 'Press Enter to continue')
    if (-not (Test-IcInteractive)) { return }
    Write-Host ''
    Write-Host ('  {0} ...' -f $Message) -ForegroundColor DarkGray -NoNewline
    Read-Host | Out-Null
}
