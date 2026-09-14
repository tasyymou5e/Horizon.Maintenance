#Requires -Version 7.0
#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Register (or remove) Scheduled Tasks that run Invoke-HorizonMaintenance.ps1
    unattended on a Connection Server.

.DESCRIPTION
    One Scheduled Task per named task, staggered so two of them never hold the
    Horizon utilities at the same time.

    Unattended runs are safe by construction: the toolkit only treats a session
    as interactive when it is started with -Task Menu on an interactive
    desktop. Any -Task <name> run therefore prompts for nothing, takes the
    default answer everywhere, and refuses every destructive action outright -
    it records them as "Skipped: destructive action blocked (non-interactive)"
    rather than guessing. That is why only reporting and backup tasks are worth
    scheduling; scheduling a cleanup task would produce a log full of skips.

    The exit code the task records is the toolkit's own:
        0  no errors logged
        1  at least one error logged
        2  the log tree could not be created
    So "Last Run Result" in Task Scheduler is a real health signal, and
    0x1 means "read instantclonelogs\Errors".

.PARAMETER ScriptPath
    Full path to the generated Invoke-HorizonMaintenance.ps1. Defaults to the
    copy one folder up from this sample.

.PARAMETER Task
    Which toolkit tasks to schedule. Defaults to the three that are worth
    running every night. Must be names the script's -Task parameter accepts.

.PARAMETER At
    Start time for the first task. Each subsequent one starts $StaggerMinutes
    later.

.PARAMETER StaggerMinutes
    Gap between consecutive tasks.

.PARAMETER RunAsUser
    Account to run as. Defaults to SYSTEM, which is already a Horizon
    administrator on a Connection Server and needs no stored password. Supply a
    domain account only if your REST API or vCenter steps need one - you will
    be prompted for its password, and it is handed straight to
    Register-ScheduledTask without being written anywhere.

.PARAMETER TaskFolder
    Task Scheduler folder to create the tasks in.

.PARAMETER Unregister
    Remove the tasks this script would otherwise create, and nothing else.

.EXAMPLE
    .\Register-NightlyHealthTask.ps1

    Registers ServiceHealth at 01:00, LdapCheck at 01:15 and AdamBackup at
    01:30, running as SYSTEM.

.EXAMPLE
    .\Register-NightlyHealthTask.ps1 -Task ApiInventory,OrphanReport -At 03:00 -WhatIf

    Shows what would be registered without touching Task Scheduler.

.EXAMPLE
    .\Register-NightlyHealthTask.ps1 -Unregister

.NOTES
    Sample for the Omnissa Horizon 2603 maintenance toolkit. Run it from an
    elevated PowerShell 7 prompt on the Connection Server.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$ScriptPath,

    [ValidateNotNullOrEmpty()]
    [string[]]$Task = @('ServiceHealth', 'LdapCheck', 'AdamBackup'),

    [datetime]$At = (Get-Date).Date.AddHours(1),

    [ValidateRange(1, 720)]
    [int]$StaggerMinutes = 15,

    [string]$RunAsUser = 'SYSTEM',

    [ValidateNotNullOrEmpty()]
    [string]$TaskFolder = 'Horizon Maintenance',

    [switch]$Unregister
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------- resolve paths

if (-not $ScriptPath) {
    $ScriptPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'Invoke-HorizonMaintenance.ps1'
}
$ScriptPath = [System.IO.Path]::GetFullPath($ScriptPath)

if (-not $Unregister) {
    if (-not (Test-Path -LiteralPath $ScriptPath -PathType Leaf)) {
        throw "Cannot find the toolkit at '$ScriptPath'. Run build.ps1 first, or pass -ScriptPath."
    }

    # Fail on a bad task name here rather than at 01:00. The generated script
    # carries a literal [ValidateSet(...)] on -Task, so its own parameter block
    # is the authority on what is accepted.
    $errors = $null
    $tokens = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($ScriptPath, [ref]$tokens, [ref]$errors)
    $taskParam = $ast.ParamBlock.Parameters |
        Where-Object { $_.Name.VariablePath.UserPath -eq 'Task' }
    $validateSet = $taskParam.Attributes | Where-Object { $_.TypeName.Name -eq 'ValidateSet' }

    if ($validateSet) {
        $allowed = @($validateSet.PositionalArguments | ForEach-Object { $_.Value })
        $unknown = @($Task | Where-Object { $allowed -notcontains $_ })
        if ($unknown.Count -gt 0) {
            $message = "{0} is not a task this build offers. Available: {1}"
            throw ($message -f ($unknown -join ', '), ($allowed -join ', '))
        }
        if ($Task -contains 'Menu') {
            throw "'Menu' is the interactive task and will exit immediately unattended. Pick a reporting task."
        }
    } else {
        Write-Warning "Could not read -Task's ValidateSet from $ScriptPath; task names are not being checked."
    }
}

$pwsh = (Get-Command pwsh.exe -ErrorAction SilentlyContinue)?.Source
if (-not $pwsh) { $pwsh = Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe' }
if (-not $Unregister -and -not (Test-Path -LiteralPath $pwsh)) {
    throw "Cannot find pwsh.exe. PowerShell 7 must be installed for these tasks to run."
}

# ------------------------------------------------------------------- unregister

if ($Unregister) {
    foreach ($name in $Task) {
        $taskName = "Horizon Maintenance - $name"
        $existing = Get-ScheduledTask -TaskPath "\$TaskFolder\" -TaskName $taskName -ErrorAction SilentlyContinue
        if (-not $existing) {
            Write-Host "  not registered: $taskName" -ForegroundColor DarkGray
            continue
        }
        if ($PSCmdlet.ShouldProcess($taskName, 'Unregister scheduled task')) {
            Unregister-ScheduledTask -TaskPath "\$TaskFolder\" -TaskName $taskName -Confirm:$false
            Write-Host "  removed: $taskName" -ForegroundColor Yellow
        }
    }
    return
}

# --------------------------------------------------------------------- register

# A domain account needs a password; SYSTEM does not. Ask once, and only if
# asked to. Nothing is written to disk either way.
$credential = $null
if ($RunAsUser -notin 'SYSTEM', 'LOCALSERVICE', 'NETWORKSERVICE') {
    # BetterCredentials, if installed, shadows Get-Credential -> call the built-in explicitly.
    $message = 'Password for the account the Horizon maintenance tasks will run as'
    $credential = Microsoft.PowerShell.Security\Get-Credential -UserName $RunAsUser -Message $message
    if (-not $credential) { throw 'No credential supplied; nothing was registered.' }
}

$settingsArgs = @{
    StartWhenAvailable        = $true
    DontStopIfGoingOnBatteries = $true
    MultipleInstances         = 'IgnoreNew'
    ExecutionTimeLimit        = (New-TimeSpan -Hours 2)
}
$settings = New-ScheduledTaskSettingsSet @settingsArgs

Write-Host ''
Write-Host "  script  $ScriptPath"
Write-Host "  runner  $pwsh"
Write-Host "  as      $RunAsUser"
Write-Host ''

$offset = 0
foreach ($name in $Task) {
    $taskName = "Horizon Maintenance - $name"
    $startAt  = $At.AddMinutes($offset)
    $offset  += $StaggerMinutes

    # -NonInteractive and -NoProfile keep the run reproducible; the toolkit is
    # already non-interactive because -Task is not Menu.
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -Task {1} -NoBanner' -f $ScriptPath, $name

    $actionArgs = @{
        Execute          = $pwsh
        Argument         = $arguments
        WorkingDirectory = (Split-Path -Parent $ScriptPath)
    }
    $action  = New-ScheduledTaskAction @actionArgs
    $trigger = New-ScheduledTaskTrigger -Daily -At $startAt

    $register = @{
        TaskName    = $taskName
        TaskPath    = "\$TaskFolder\"
        Action      = $action
        Trigger     = $trigger
        Settings    = $settings
        Description = "Omnissa Horizon 2603 maintenance toolkit, task '$name'. Logs to instantclonelogs beside the script. Exit code 1 means at least one error was logged."
        Force       = $true
    }
    if ($credential) {
        $register['User']     = $credential.UserName
        $register['Password'] = $credential.GetNetworkCredential().Password
        $register['RunLevel'] = 'Highest'
    } else {
        $register['User']     = $RunAsUser
        $register['RunLevel'] = 'Highest'
    }

    if ($PSCmdlet.ShouldProcess($taskName, "Register daily at $($startAt.ToString('HH:mm'))")) {
        $null = Register-ScheduledTask @register
        Write-Host ("  registered  {0,-5}  {1}" -f $startAt.ToString('HH:mm'), $taskName) -ForegroundColor Green
    } else {
        Write-Host ("  would add   {0,-5}  {1}" -f $startAt.ToString('HH:mm'), $taskName) -ForegroundColor DarkGray
    }

    if ($register.ContainsKey('Password')) { $register['Password'] = $null }
}

$credential = $null

Write-Host ''
Write-Host "  Check results in Task Scheduler under \$TaskFolder, and the run logs in"
Write-Host ("  {0}" -f (Join-Path (Split-Path -Parent $ScriptPath) 'instantclonelogs'))
Write-Host ''
