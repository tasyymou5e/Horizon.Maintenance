#Requires -Version 7.0
<#
.SYNOPSIS
    Comprehensive, menu-driven maintenance toolkit for Omnissa Horizon 8 (2603)
    Connection Servers.

.DESCRIPTION
    Wraps the supported Omnissa maintenance utilities that ship in
    <HorizonRoot>\Server\tools\bin behind a single menu, and adds prerequisite
    validation, guided prompting, switch validation against each tool's own help
    output, destructive-action confirmation, a dry-run mode and structured
    logging.

    Covered utilities / tasks
      * iccleanup.cmd / IcUnprotect.cmd  - orphaned instant-clone internal VMs
                                           (cp-replica-*, cp-template-*,
                                           cp-parent-*): detect, list,
                                           unprotect, delete
      * IcMaint.cmd                      - drain parent VMs from ESXi hosts
                                           before patching, and restore them
      * horizondbchk.cmd / viewdbchk.cmd - pool and machine database scan and
                                           repair, incl. the 1000-machine preset
      * vdmexport.exe / vdmimport.exe    - ADAM (LDAP) configuration backup
      * Start-HorizonAdvisor.ps1         - Horizon Advisor pre-upgrade checks
      * vdmadmin.exe                     - every command option, -A to -X
      * lmvutil.cmd / vdmutil.cmd        - Cloud Pod Architecture, True SSO, URL redirection
      * Horizon REST API                 - pool / machine / health inventory
                                           and problem-machine reporting
      * ADAM LDAP health                 - RootDSE bind, pool and Connection
                                           Server entry counts
      * vCenter (PowerCLI, optional)     - cp-* orphan cross-reference report
      * Windows services                 - Horizon service health and restart

    THIS FILE IS GENERATED. Do not edit it - edit the sources under
    HorizonMaintenance\Source and run build.ps1. The generated file is
    self-contained: copy this one .ps1 to a Connection Server and run it,
    no install step and no module to import.

.PARAMETER ToolsPath
    Full path to <HorizonRoot>\Server\tools\bin. Omit to auto-discover.

.PARAMETER LogRoot
    Where to write the instantclonelogs tree. Defaults to a folder of that
    name beside this script.

.PARAMETER Task
    Run one task and exit instead of showing the menu.
{{TASKHELP}}

.PARAMETER DryRun
    Reporting runs for real; anything destructive is logged and skipped.

.PARAMETER NoBanner
    Suppress the banner.

.EXAMPLE
    pwsh -File .\Invoke-HorizonMaintenance.ps1

.EXAMPLE
    pwsh -File .\Invoke-HorizonMaintenance.ps1 -Task DbChkScan -DryRun

.EXAMPLE
    pwsh -File .\Invoke-HorizonMaintenance.ps1 -Task AdamBackup

.NOTES
    Version  : {{VERSION}}
    Built    : {{BUILDSTAMP}}
    Platform : Windows Server, PowerShell 7.x, Omnissa Horizon 8 2406 - 2603
    Docs     : Instant-Clone Maintenance Utilities
               https://docs.omnissa.com/Desktops-and-Applications-in-Horizon-V2406/InstantCloneMaintenanceUtilities
               ViewDBChk / horizondbchk - https://kb.omnissa.com/s/article/2118050

    Switch names drift between Horizon builds (and between the VMware- and
    Omnissa-branded releases). Rather than hard-coding them, this script reads
    each utility's own usage/help text once per run, caches it, and warns before
    passing a switch it cannot find in that text. Nothing destructive runs
    without an explicit typed confirmation.
#>
[CmdletBinding()]
param(
    [string]$ToolsPath,

    [string]$LogRoot,

    [ValidateSet('Menu')] # BUILD:TASKSET - regenerated from Data\menu.psd1
    [string]$Task = 'Menu',

    [switch]$DryRun,

    [switch]$NoBanner
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

# The Horizon java-based utilities write banners and progress to stderr. In
# PowerShell 7.3+ that would otherwise be promoted to a terminating error.
$PSNativeCommandUseErrorActionPreference = $false

# Dot-sourced, run from a path, or pasted into a console - in that order.
$script:ScriptRoot = if ($PSScriptRoot) {
    $PSScriptRoot
} elseif ($MyInvocation.MyCommand.Path) {
    Split-Path -Parent $MyInvocation.MyCommand.Path
} else {
    (Get-Location).Path
}
