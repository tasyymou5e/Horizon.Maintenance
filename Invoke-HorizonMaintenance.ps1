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
      Menu            Interactive menu (default).
      PrereqCheck     Menu item 1: Prerequisite and environment check
      AdamBackup      Menu item 2: Back up the ADAM configuration
      ServiceHealth   Menu item 3: Horizon service health and restart
      LdapCheck       Menu item 4: ADAM LDAP health and machine export
      ApiInventory    Menu item 11: REST API inventory and problem machines
      OrphanReport    Menu item 12: vCenter orphan cross-reference report
      LogMaintenance  Menu item 14: Log folder maintenance
      DbChkScan       horizondbchk --scanMachines. Prompts for --limit and --force unless -DryRun.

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
    Version  : 1.2.0
    Built    : 2026-09-13 16:56:58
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

    [ValidateSet(
        'Menu','PrereqCheck','AdamBackup','ServiceHealth','LdapCheck',
        'ApiInventory','OrphanReport','LogMaintenance','DbChkScan'
    )]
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

#region ========================= EMBEDDED DATA ===============================

# Verbatim copies of Source\Data\*.psd1. Initialize-IcData parses these with
# the PowerShell parser and reads them back through HashtableAst.SafeGetValue(),
# so they are data and nothing else - no Invoke-Expression, and safe under
# ConstrainedLanguage. Edit the files in Source\Data and re-run build.ps1.

$script:IcEmbeddedData = @{

    defaults = @'
#
# defaults.psd1 - the shape of instantclonelogs\config.json.
#
# Declared as an ordered LIST rather than a hashtable because .psd1 files
# load as an unordered Hashtable, and the on-disk config.json should keep a
# stable, readable key order between runs. Initialize-IcData turns this into
# the ordered dictionary the rest of the toolkit uses.
#
# A key that is not listed here is DROPPED when config.json is read, so this
# file is also the whitelist: a hand-edited config cannot smuggle in values
# the toolkit does not expect.
#
# NOTHING SECRET BELONGS HERE. Passwords are prompted for, held in a
# SecureString, and zeroed after use. There is no key for one, on purpose.
#
@{
    Settings = @(
        @{
            Name        = 'ToolsPath'
            Value       = ''
            Description = 'Full path to <HorizonRoot>\Server\tools\bin. Blank = auto-discover each run.'
        }
        @{
            Name        = 'VCenterServer'
            Value       = ''
            Description = 'Default vCenter FQDN offered at the -vc prompt.'
        }
        @{
            Name        = 'VCenterUser'
            Value       = ''
            Description = 'Default vCenter user offered at the -uid prompt, e.g. administrator@vsphere.local.'
        }
        @{
            Name        = 'SkipCertVerification'
            Value       = $true
            Description = 'Pass -skipCertVeri to the Ic* utilities. Set false once vCenter presents a trusted certificate.'
        }
        @{
            Name        = 'ApiServer'
            Value       = ''
            Description = 'Connection Server FQDN used for the Horizon REST inventory.'
        }
        @{
            Name        = 'ApiUser'
            Value       = ''
            Description = 'Horizon administrator user name for the REST inventory.'
        }
        @{
            Name        = 'ApiDomain'
            Value       = ''
            Description = 'NetBIOS domain that goes with ApiUser.'
        }
        @{
            Name        = 'ClientUuid'
            Value       = ''
            Description = 'This pod pae-GUID, for IcUnprotect -clientId. Blank = read it from ADAM each run.'
        }
        @{
            Name        = 'EsxiHost'
            Value       = ''
            Description = 'Default ESXi host name offered at the IcMaint -hostName prompt.'
        }
        @{
            Name        = 'LogRetentionDays'
            Value       = 90
            Description = 'Log maintenance deletes instantclonelogs content older than this.'
        }
        @{
            Name        = 'OrphanAgeDays'
            Value       = 1
            Description = 'Grace period: a VM newer than this is never called an orphan (it may still be provisioning).'
        }
        @{
            Name        = 'HorizonAdvisorPath'
            Value       = ''
            Description = 'Full path to Start-HorizonAdvisor.ps1 or its folder. Blank = search each run.'
        }
        @{
            Name        = 'LastRun'
            Value       = ''
            Description = 'Written on exit. Informational.'
        }
        @{
            Name        = 'LastRunVersion'
            Value       = ''
            Description = 'Toolkit version that last wrote this file. Informational.'
        }
    )
}
'@

    menu = @'
#
# menu.psd1 - the single definition of the console menu AND of the -Task
# values accepted on the command line.
#
# Show-IcMenu renders Groups. Start-IcMenuLoop dispatches on Key.
# Start-IcMaintenanceConsole dispatches on Task name, and build.ps1 reads
# Tasks to generate the [ValidateSet(...)] on the launcher's -Task parameter.
# Add an entry here and all four follow. There is no second list to update.
#
# Item fields
#   Key         what the operator types. Case-insensitive.
#   Text        the label. Show-IcMenu aligns the Note column itself, so do
#               NOT pad these with trailing spaces.
#   Note        optional right-hand annotation.
#   NoteToken   optional: resolve {0} in Note at render time. Show-IcMenu
#               knows 'DbChkTool'. Anything else renders literally.
#   Command     function to call. Must exist, or Start-IcMenuLoop refuses.
#   Arguments   optional hashtable, splatted onto Command.
#   Destructive $true draws the line in yellow. It does NOT create the
#               confirmation prompt - each command owns its own gate.
#   Pause       $true waits for a key before redrawing the menu. Commands
#               that run their own sub-menu set this false.
#   Task        optional: the -Task value that runs this command headless.
#
@{
    Title    = 'OMNISSA HORIZON 2603 - MAINTENANCE TOOLKIT'
    Subtitle = 'instant clones . pool database . ADAM . inventory'
    QuitKey  = 'Q'
    QuitText = 'Quit'

    Groups = @(
        @{
            Title = 'HEALTH AND BACKUP'
            Items = @(
                @{
                    Key     = '1'
                    Text    = 'Prerequisite and environment check'
                    Command = 'Invoke-IcPrereqCheck'
                    Pause   = $true
                    Task    = 'PrereqCheck'
                }
                @{
                    Key     = '2'
                    Text    = 'Back up the ADAM configuration'
                    Note    = '(vdmexport)'
                    Command = 'Invoke-IcAdamBackup'
                    Pause   = $true
                    Task    = 'AdamBackup'
                }
                @{
                    Key     = '3'
                    Text    = 'Horizon service health and restart'
                    Command = 'Invoke-IcServiceHealth'
                    Pause   = $true
                    Task    = 'ServiceHealth'
                }
                @{
                    Key     = '4'
                    Text    = 'ADAM LDAP health and machine export'
                    Command = 'Invoke-IcLdapCheck'
                    Pause   = $true
                    Task    = 'LdapCheck'
                }
            )
        }
        @{
            Title = 'INSTANT-CLONE CLEANUP'
            Items = @(
                @{
                    Key     = '5'
                    Text    = 'iccleanup - interactive session'
                    Note    = '(recommended)'
                    Command = 'Invoke-IcCleanupInteractive'
                    Pause   = $true
                }
                @{
                    Key       = '6'
                    Text      = 'iccleanup - list internal objects'
                    Note      = '(captured inventory)'
                    Command   = 'Invoke-IcCleanupScripted'
                    Arguments = @{ ListOnly = $true }
                    Pause     = $true
                }
                @{
                    Key         = '7'
                    Text        = 'iccleanup - scripted commands'
                    Note        = '[destructive]'
                    Command     = 'Invoke-IcCleanupScripted'
                    Destructive = $true
                    Pause       = $true
                }
                @{
                    Key         = '8'
                    Text        = 'IcUnprotect - detect/unprotect/delete'
                    Note        = '[destructive]'
                    Command     = 'Invoke-IcUnprotectLegacy'
                    Destructive = $true
                    Pause       = $true
                }
                @{
                    Key         = '9'
                    Text        = 'IcMaint - drain a host of parent VMs'
                    Note        = '[destructive]'
                    Command     = 'Invoke-IcMaintHost'
                    Destructive = $true
                    Pause       = $true
                }
            )
        }
        @{
            Title = 'POOL AND MACHINE DATABASE'
            Items = @(
                @{
                    Key       = '10'
                    Text      = 'Database check and repair menu'
                    Note      = '({0})'
                    NoteToken = 'DbChkTool'
                    Command   = 'Invoke-IcDbChkMenu'
                    Pause     = $false
                }
                @{
                    Key         = '23'
                    Text        = 'Orphaned machine records (pae-VM) cleanup'
                    Note        = '[destructive]'
                    Command     = 'Invoke-IcPaeVmCleanupMenu'
                    Destructive = $true
                    Pause       = $false
                }
            )
        }
        @{
            Title = 'REPORTING'
            Items = @(
                @{
                    Key     = '11'
                    Text    = 'REST API inventory and problem machines'
                    Command = 'Invoke-IcApiInventory'
                    Pause   = $true
                    Task    = 'ApiInventory'
                }
                @{
                    Key     = '12'
                    Text    = 'vCenter orphan cross-reference report'
                    Note    = '(PowerCLI)'
                    Command = 'Invoke-IcOrphanReport'
                    Pause   = $true
                    Task    = 'OrphanReport'
                }
            )
        }
        @{
            Title = 'TOOLS AND HOUSEKEEPING'
            Items = @(
                @{
                    Key     = '13'
                    Text    = 'Run any Horizon utility with custom arguments'
                    Command = 'Invoke-IcRawTool'
                    Pause   = $true
                }
                @{
                    Key     = '14'
                    Text    = 'Log folder maintenance'
                    Command = 'Invoke-IcLogMaintenance'
                    Pause   = $true
                    Task    = 'LogMaintenance'
                }
                @{
                    Key     = '15'
                    Text    = 'Full guided maintenance run'
                    Command = 'Invoke-IcFullMaintenance'
                    Pause   = $true
                }
                @{
                    Key     = '16'
                    Text    = 'Settings'
                    Command = 'Invoke-IcSettings'
                    Pause   = $false
                }
                @{
                    Key     = '17'
                    Text    = 'Session summary so far'
                    Command = 'Show-IcSessionSummary'
                    Pause   = $true
                }
            )
        }
        @{
            Title = 'HOST PATCHING, UPGRADE AND ADMIN CLI'
            Items = @(
                @{
                    Key     = '18'
                    Text    = 'Parent VM and ESXi host maintenance'
                    Note    = '(IcMaint.cmd)'
                    Command = 'Invoke-IcParentVmMenu'
                    Pause   = $false
                }
                @{
                    Key     = '19'
                    Text    = 'Horizon Advisor pre-checks'
                    Note    = '(Start-HorizonAdvisor.ps1)'
                    Command = 'Invoke-IcHorizonAdvisor'
                    Pause   = $true
                }
                @{
                    Key     = '20'
                    Text    = 'vdmadmin command-line administration'
                    Note    = '(vdmadmin.exe)'
                    Command = 'Invoke-IcVdmAdminMenu'
                    Pause   = $false
                }
                @{
                    Key     = '21'
                    Text    = 'Cloud Pod Architecture administration'
                    Note    = '(lmvutil.cmd)'
                    Command = 'Invoke-IcLmvUtilMenu'
                    Pause   = $false
                }
                @{
                    Key     = '22'
                    Text    = 'True SSO and URL content redirection'
                    Note    = '(vdmutil.cmd)'
                    Command = 'Invoke-IcVdmUtilMenu'
                    Pause   = $false
                }
            )
        }
    )

    # Headless entry points. 'Menu' must stay first - it is the default.
    # Tasks that are NOT menu items (DbChkScan) are listed here only; tasks
    # that are also menu items carry Task on the item above and are folded
    # in by Get-IcMenuDefinition, so each command appears once.
    Tasks = @(
        @{
            Name        = 'Menu'
            Command     = 'Start-IcMenuLoop'
            Description = 'Interactive menu (default).'
        }
        @{
            Name        = 'DbChkScan'
            Command     = 'Invoke-IcDbChkScan'
            Description = 'horizondbchk --scanMachines. Prompts for --limit and --force unless -DryRun.'
        }
    )
}
'@

    patterns = @'
#
# patterns.psd1 - every regular expression and version list the toolkit
# matches against, in one place.
#
# These are the things most likely to need a tweak when Omnissa renames a
# service, a VM prefix, a machine state or an API version. Change them here
# instead of hunting through function bodies. Tests/Patterns.Tests.ps1 asserts
# that each one still compiles and still matches its known-good samples.
#
@{

    # ---- Windows services -------------------------------------------------

    # Any service that is plausibly part of Horizon or its ADAM instance.
    # Deliberately broad: a false positive shows up as an extra line in the
    # service-health report, a false negative hides a stopped broker.
    ServiceName = '(?i)(horizon|omnissa|vmware.*view|^vdm|wsbroker|ws_tomcat|vmwvdmds|vmwarevdmds|omnissavdmds|view.*composer|blast|pcoip|unified.*access)'

    # Narrower: used only to prove we are on a Connection Server, not an
    # Agent or a Composer box.
    ConnectionServerService = '(?i)(horizon|omnissa).*(connection server|view)'

    # ---- ADAM / LDAP ------------------------------------------------------

    # Picks the Horizon partition out of RootDSE namingContexts by name:
    # DC=vdi,DC=vmware,DC=int, renamed DC=vdi,DC=horizon,DC=internal from
    # Horizon 2503. Anchored so the Cloud Pod global partition (DC=vdiglobal,...)
    # never matches. The pae-VM cleanup does not trust the name alone; it uses
    # the partition that holds OU=Servers and OU=Server Groups.
    VdiNamingContext = '(?i)^DC=vdi,'

    # ---- Instant-clone internal VMs ---------------------------------------

    # Horizon's own internal objects. cp-template-*, cp-replica-*,
    # cp-parent-* and cp-im-* are the four families iccleanup manages.
    InternalVmName         = '(?i)cp-(template|replica|parent|im)-'
    InternalVmNameAnchored = '(?i)^cp-(template|replica|parent|im)-'

    # Only the parent VMs, which IcMaint -maintenance ON drains from a host.
    ParentVmName = '(?i)^cp-parent-'

    # ---- Command-line safety ----------------------------------------------

    # "-all" / "--all" as a standalone token. Matching this in a scripted
    # iccleanup command escalates the confirmation to a typed phrase.
    AllSwitch = '(?i)(^|\s)-{1,2}all\b'

    # An iccleanup sub-command that changes state rather than just listing.
    DestructiveCleanupCommand = '(?i)\b(delete|unprotect)\b'

    # Argument text that makes an arbitrary utility run in the raw-tool
    # runner look destructive, so it gets the confirmation gate.
    DestructiveArgument = '(?i)(remove|delete|unprotect|import|disable|reset|purge|\-r\b)'

    # ---- Output classification --------------------------------------------

    # A utility rejected the command line (bad verb, bad switch, bad value).
    # horizondbchk 8.18.0 prints "** ERROR: Missing option: --desktopName **";
    # the commons-cli utilities (IcMaint) print "Missing required option(s)".
    ToolRejectedInput = '(?i)(usage:|unknown (command|option)|invalid (command|option|argument)|missing (required )?options?\b)'

    AuthFailure = '(?i)(authentication|login|password).*(fail|denied|invalid)'
    CertFailure = '(?i)(certificate|ssl|tls).*(fail|untrusted|not trusted|error)'
    GeneralFailure = '(?i)(error|failed|failure)'

    # A Java utility (IcMaint, iccleanup, IcUnprotect) that reads its password
    # through System.console() stops with this when its output is captured.
    IcNoConsole = '(?i)console required to read passwords'

    # horizondbchk / viewdbchk scan verdicts. 8.18.0 reports a clean scan as
    # "Found 0 machine(s) with errors in N desktop pool(s)".
    DbChkNoProblems  = '(?i)(no (problems|inconsistencies|issues) (were )?found|found 0 machine\(s\) with errors)'
    DbChkProblemLine = '(?i)(problem|inconsisten|orphan|missing|stale|error)'

    # ---- Operator input ----------------------------------------------------

    # A dotted IPv4 address. IcMaint -hostName wants the name vCenter shows.
    IpV4Address = '^\d{1,3}(\.\d{1,3}){3}$'

    # An ESXi host name as vCenter displays it.
    EsxiHostName = '^[A-Za-z0-9][A-Za-z0-9\.\-_]*$'

    # DOMAIN\user, the form vdmadmin -u, -owner and -user take.
    DomainUser = '^[^\\\s@/]+\\[^\\\s@/]+$'

    # DOMAIN\user or user@domain, the forms vdmadmin -b takes.
    DomainUserOrUpn = '^([^\\\s@/]+\\[^\\\s@/]+|[^\\\s@/]+@[^\\\s@/]+)$'

    # A NetBIOS name: vdmadmin -N -domain, -Q -s and -S -s want this form.
    NetBiosName = '^[A-Za-z0-9][A-Za-z0-9\-_]{0,14}$'

    # vdmadmin -I -report -startdate / -enddate.
    VdmAdminDate = '^\d{4}-\d{2}-\d{2}-\d{2}:\d{2}:\d{2}$'

    # vdmadmin -Q -clientid: a MAC address, or a client name of at most 20
    # characters (custom- prefix by default).
    KioskClientId = '^(([0-9A-Fa-f]{2}[:\-]){5}[0-9A-Fa-f]{2}|[A-Za-z0-9][A-Za-z0-9\-_]{0,19})$'

    # A UNC share path, for vdmadmin -I -eventSyslog -enable -path.
    UncPath = '^\\\\[^\\\s]+\\[^\\]+'

    # A dotted version number: 2603, 8.18, 8.0.3.
    VersionNumber = '^[0-9]+(\.[0-9]+){0,3}$'

    # DOMAIN\name for lmvutil / vdmutil --userName and --groupName. Unlike
    # DomainUser the name may contain spaces, because AD group names do.
    DomainPrincipal = '^[^\\\s@/]+\\[^\\@/\s]([^\\@/]*[^\\@/\s])?$'

    # lmvutil / vdmutil --authAs: the user name alone. Both utilities take
    # the domain separately (--authDomain), so DOMAIN\user and UPNs are wrong.
    BareUserName = '^[^\\\s@/]+$'

    # lmvutil / vdmutil --authDomain: a NetBIOS or DNS domain name.
    DomainName = '^[A-Za-z0-9][A-Za-z0-9\-_]*(\.[A-Za-z0-9][A-Za-z0-9\-_]*)*$'

    # A fully qualified DNS name, at least two labels: True SSO enrollment
    # servers and connector domains.
    Fqdn = '^[A-Za-z0-9][A-Za-z0-9\-]*(\.[A-Za-z0-9][A-Za-z0-9\-]*)+$'

    # A Cloud Pod Architecture pod, site or global entitlement name: 1 to 64
    # characters, no leading or trailing space.
    CpaObjectName = '^\S(.{0,62}\S)?$'

    # A desktop or application pool ID (not its display name).
    PoolId = '^[A-Za-z0-9][A-Za-z0-9\-_]{0,63}$'

    # vdmutil --urlScheme: http, https, mailto, callto...
    UrlScheme = '^[A-Za-z][A-Za-z0-9+.\-]*$'

    # Horizon Advisor pre-check report file names.
    AdvisorReportName = '(?i)pre[\-_ ]?check[\-_ ]?report'

    # ---- Machine and pool state -------------------------------------------

    # A machine state that warrants operator attention. "deleting" is
    # included because horizondbchk --scanMachines will NOT clear those.
    ProblemMachineState = '(?i)(error|unreachable|deleting|agent_|unknown|provisioning_error|already_used)'

    # Same idea, applied to a state name used as a grouping key.
    ProblemStateGroup = '(?i)(error|unreachable|deleting|provisioning|maintenance|unknown|agent_)'

    HealthyState    = '(?i)ok|ready|up'
    HealthyVcState  = '(?i)ok|connected|up'
    DeletingState   = '(?i)deleting'

    # ---- Horizon REST API --------------------------------------------------

    # Tried in order until one answers. Horizon 2603 serves different
    # versions per endpoint, so the client falls back rather than pinning.
    ApiVersions = @('v1','v2','v3','v4','v5','v6','v7','v8')
}
'@

    tools = @'
#
# tools.psd1 - the Horizon utilities this toolkit knows about.
#
# Order here is display order in the prerequisite check and the raw-tool
# runner. Adding a utility is a one-entry change: no code edit needed.
#
#   Name     file name in <HorizonRoot>\Server\tools\bin
#   Purpose  one line, shown in the inventory and the raw-tool picker
#   HelpArgs arguments that make the utility print its usage text and exit.
#            An EMPTY array means "this utility has no non-interactive help
#            switch" - it is launched with no arguments and the banner it
#            prints before its first prompt is captured instead. Never guess
#            a help switch for an interactive tool: iccleanup.cmd with an
#            unrecognised argument can still connect to vCenter.
#   NoHelp   optional; $true = never launch this utility just to read usage
#            text. For utilities with no documented help switch whose bare
#            run is not documented as harmless. Switch validation is skipped
#            for them.
#
@{
    Tools = @(
        @{
            Name     = 'iccleanup.cmd'
            Purpose  = 'Instant-clone internal VM cleanup (unprotect / delete cp-* objects)'
            HelpArgs = @()
        }
        @{
            Name     = 'IcUnprotect.cmd'
            Purpose  = 'Non-interactive instant-clone unprotect/delete (older builds)'
            HelpArgs = @()
        }
        @{
            Name     = 'IcMaint.cmd'
            Purpose  = 'Drain internal parent VMs from one ESXi host (-maintenance ON|OFF) before patching'
            HelpArgs = @()
        }
        @{
            Name     = 'horizondbchk.cmd'
            Purpose  = 'Pool/machine LDAP-vCenter-AD consistency scan and repair (Omnissa)'
            HelpArgs = @('--help')
        }
        @{
            # Not the spelling KB 2118050 uses, but reported for a 2603 install
            # in C:\Program Files\Omnissa\Horizon\Server\Tools\Bin. Windows
            # file names are case-insensitive, so horizonDbcheck.cmd matches.
            Name     = 'horizondbcheck.cmd'
            Purpose  = 'horizondbchk.cmd under an alternate file name'
            HelpArgs = @('--help')
        }
        @{
            Name     = 'viewdbchk.cmd'
            Purpose  = 'Same utility on VMware-branded builds'
            HelpArgs = @('--help')
        }
        @{
            Name     = 'vdmexport.exe'
            Purpose  = 'Back up (export) the Horizon ADAM/LDAP configuration'
            HelpArgs = @()
            NoHelp   = $true
        }
        @{
            Name     = 'vdmimport.exe'
            Purpose  = 'Restore (import) an ADAM/LDAP configuration backup'
            HelpArgs = @()
            NoHelp   = $true
        }
        @{
            Name     = 'vdmadmin.exe'
            Purpose  = 'Command-line administration: machines, agents, health, reports'
            HelpArgs = @()
        }
        @{
            Name     = 'lmvutil.cmd'
            Purpose  = 'Cloud Pod Architecture / global entitlements'
            HelpArgs = @('--help')
        }
        @{
            Name     = 'vdmutil.cmd'
            Purpose  = 'True SSO and URL content redirection'
            HelpArgs = @('--help')
        }
    )
}
'@
}

#endregion

#region ---- PRIVATE\IcContext.ps1 -------------------------------------------

<#
  The session context.

  One mutable hashtable holds everything a run accumulates: where the logs
  went, which utilities were found, the loaded config, the result rows and
  the error/warning tallies. It lives in $script:Ctx - module scope when
  these files are dot-sourced into the .psm1, script scope in the single-file
  build - so every function reads the same object without it being threaded
  through 60 signatures.

  New-IcContext exists so tests can build a throwaway context and assert on
  it; Initialize-IcContext installs one as the live session; Get-IcContext is
  the read accessor. Nothing outside this file should create the hashtable
  by hand.
#>

# Single source of truth for the version. build.ps1 FAILS if this does not
# match ModuleVersion in HorizonMaintenance.psd1, and stamps it into the
# generated single file's .NOTES block.
$script:ScriptVersion = '1.2.0'
$script:ScriptName    = 'Invoke-HorizonMaintenance.ps1'

function New-IcContext {
    <#
      A fresh, empty session context. Does not touch the file system.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [string]$ScriptRoot,
        [switch]$DryRun
    )

    if (-not $ScriptRoot) { $ScriptRoot = (Get-Location).Path }

    return @{
        Stamp       = (Get-Date).ToString('yyyyMMdd-HHmmss')
        StartTime   = Get-Date
        ScriptRoot  = $ScriptRoot
        LogRoot     = $null
        Dirs        = $null
        SessionLog  = $null
        ErrorLog    = $null
        ResultLog   = $null
        ConfigPath  = $null
        Config      = $null
        ToolsPath   = $null
        HorizonRoot = $null
        Tools       = @{}       # tool name -> full path
        HelpCache   = @{}       # tool name -> captured usage/help text
        Results     = [System.Collections.Generic.List[object]]::new()
        ErrorCount  = 0
        WarnCount   = 0
        TaskName    = $null
        DryRun      = [bool]$DryRun
        Interactive = $false
        Api         = $null     # active REST session
        LogSeq      = 0
    }
}

function Initialize-IcContext {
    <#
      Install a new context as the live session and return it.
      $script:ScriptRoot is kept in step because the logging header and the
      default log-root both read it.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [string]$ScriptRoot,
        [switch]$DryRun
    )

    if (-not $ScriptRoot) {
        $ScriptRoot = if ($script:ScriptRoot) { $script:ScriptRoot } else { (Get-Location).Path }
    }

    $script:ScriptRoot = $ScriptRoot
    $script:Ctx = New-IcContext -ScriptRoot $ScriptRoot -DryRun:$DryRun
    return $script:Ctx
}

function Get-IcContext {
    <#
      The live session context. Throws rather than returning $null, so a
      command called before the session was set up says so instead of
      failing later with a null-property error.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()] param()

    if (-not $script:Ctx) {
        throw 'No session context. Call Start-IcMaintenanceConsole, or Initialize-IcContext in a test.'
    }
    return $script:Ctx
}

#endregion

#region ---- PRIVATE\IcData.ps1 ----------------------------------------------

<#
  Loading for Source\Data\*.psd1.

  Two hosting modes, one code path:

    module    the .psd1 files sit on disk next to the module and are read
              with Import-PowerShellDataFile.
    single    build.ps1 has embedded each file's text in $script:IcEmbeddedData
              and it is parsed from memory.

  Neither mode uses Invoke-Expression or dot-sourcing. The embedded text is
  parsed with the PowerShell parser and read back through
  HashtableAst.SafeGetValue(), which only yields literals - so a data file
  cannot execute anything, and this still works under ConstrainedLanguage.

  Initialize-IcData also rebuilds the three module-scope variables the rest
  of the toolkit reads directly ($script:DefaultConfig, $script:KnownTools,
  $script:ToolHelpArgs). Those names predate the data files; keeping them
  means no function body had to change when the data moved out. It also
  builds $script:ToolNoHelp, the tools marked NoHelp in tools.psd1.
#>

# Set by build.ps1 in the single-file build; $null when running as a module.
if (-not (Get-Variable -Name IcEmbeddedData -Scope Script -ErrorAction Ignore)) {
    $script:IcEmbeddedData = $null
}
$script:IcData = $null

function ConvertFrom-IcDataText {
    <#
      Parse PowerShell data-file text into a Hashtable without executing it.
      Used for the embedded copies in the single-file build; the on-disk
      path uses Import-PowerShellDataFile, which does the same thing.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [string]$Source = '<inline>'
    )

    if ([string]::IsNullOrWhiteSpace($Text)) {
        throw "Data block '$Source' is empty."
    }

    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$tokens, [ref]$errors)

    if ($errors -and $errors.Count -gt 0) {
        $first = $errors[0]
        throw "Data block '$Source' does not parse: $($first.Message) (line $($first.Extent.StartLineNumber))"
    }

    # The outermost hashtable literal is the data file's root. Find() walks
    # depth-first, so the first HashtableAst returned is that one.
    $table = $ast.Find(
        { param($node) $node -is [System.Management.Automation.Language.HashtableAst] },
        $false)

    if (-not $table) {
        throw "Data block '$Source' contains no hashtable."
    }

    try {
        return [hashtable]$table.SafeGetValue()
    } catch {
        throw "Data block '$Source' is not pure data: $($_.Exception.Message)"
    }
}

function Initialize-IcData {
    <#
      Load every data file once, then publish the derived views. Idempotent;
      -Force re-reads from disk, which is what the Settings menu wants after
      someone hand-edits a .psd1.
    #>
    [CmdletBinding()]
    param([switch]$Force)

    if ($script:IcData -and -not $Force) { return }

    $loaded = @{}

    if ($script:IcEmbeddedData) {
        foreach ($name in $script:IcEmbeddedData.Keys) {
            $loaded[$name] = ConvertFrom-IcDataText -Text $script:IcEmbeddedData[$name] -Source "embedded:$name"
        }
    } else {
        $dataDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'Data'
        if (-not (Test-Path -LiteralPath $dataDir)) {
            throw "Data folder not found: $dataDir"
        }
        foreach ($file in (Get-ChildItem -LiteralPath $dataDir -Filter '*.psd1' -File | Sort-Object Name)) {
            try {
                $loaded[$file.BaseName] = Import-PowerShellDataFile -LiteralPath $file.FullName -ErrorAction Stop
            } catch {
                throw "Cannot read data file $($file.Name): $($_.Exception.Message)"
            }
        }
    }

    foreach ($required in 'defaults', 'menu', 'patterns', 'tools') {
        if (-not $loaded.ContainsKey($required)) {
            throw "Data set '$required' is missing. Expected $required.psd1."
        }
    }

    $script:IcData = $loaded

    # ---- defaults.psd1 -> the ordered config template ---------------------
    $defaults = [ordered]@{}
    foreach ($entry in @($loaded['defaults'].Settings)) {
        $defaults[[string]$entry.Name] = $entry.Value
    }
    if ($defaults.Count -eq 0) { throw 'defaults.psd1 declared no settings.' }
    $script:DefaultConfig = $defaults

    # ---- tools.psd1 -> the inventory list and the help-argument map -------
    $script:KnownTools = @(
        foreach ($entry in @($loaded['tools'].Tools)) {
            @{ Name = [string]$entry.Name; Purpose = [string]$entry.Purpose }
        }
    )
    if ($script:KnownTools.Count -eq 0) { throw 'tools.psd1 declared no tools.' }

    $helpArgs = @{}
    $noHelp = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in @($loaded['tools'].Tools)) {
        $helpArgs[[string]$entry.Name] = @($entry.HelpArgs)
        if ($entry.NoHelp -eq $true) { [void]$noHelp.Add([string]$entry.Name) }
    }
    $script:ToolHelpArgs = $helpArgs
    $script:ToolNoHelp = $noHelp

    # ---- patterns.psd1 ----------------------------------------------------
    $script:IcPatterns = $loaded['patterns']

    # ---- menu.psd1 --------------------------------------------------------
    $script:IcMenuData = $loaded['menu']
    $script:IcMenuDefinition = $null   # rebuilt lazily by Get-IcMenuDefinition
}

function Get-IcData {
    <#
      Raw access to one data set, for tests and for the Settings screen.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('defaults', 'menu', 'patterns', 'tools')]
        [string]$Name
    )
    Initialize-IcData
    return $script:IcData[$Name]
}

function Get-IcPattern {
    <#
      One named regex (or the API version list) from patterns.psd1.
      Throws on a typo rather than silently returning $null and matching
      everything - a silent empty pattern is how you delete the wrong VM.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    Initialize-IcData
    if (-not $script:IcPatterns.ContainsKey($Name)) {
        throw "No pattern named '$Name' in patterns.psd1."
    }
    return $script:IcPatterns[$Name]
}

function Get-IcTaskNameCompletion {
    <#
      Tab completion for -Task. Separate function rather than an inline
      scriptblock so the attribute stays one readable line, and so this can
      be tested directly.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [string]$CommandName,
        [string]$ParameterName,
        [string]$WordToComplete,
        $CommandAst,
        $FakeBoundParameters
    )

    try {
        $names = (Get-IcMenuDefinition).TaskNames
        return [string[]]@($names | Where-Object { $_ -like "$WordToComplete*" })
    } catch {
        # Completion must never throw into the operator's prompt.
        Write-Debug "Task completion unavailable: $($_.Exception.Message)"
        return [string[]]@()
    }
}

function Get-IcMenuDefinition {
    <#
      menu.psd1, flattened and validated:

        Sections Title + normalized Items, in display order
        Items    every item across every section, in display order
        Keys     Key (upper-cased) -> item
        Tasks    Name -> @{ Name; Command; Description }
        TaskNames  in ValidateSet order, 'Menu' first

      Duplicate keys and duplicate task names are hard errors: a shadowed
      menu key is the kind of defect that only shows up when an operator
      picks the item that never runs.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param([switch]$Force)

    Initialize-IcData
    if ($script:IcMenuDefinition -and -not $Force) { return $script:IcMenuDefinition }

    $data   = $script:IcMenuData
    $groups = @($data.Groups)
    if ($groups.Count -eq 0) { throw 'menu.psd1 declared no groups.' }

    $items    = [System.Collections.Generic.List[hashtable]]::new()
    $sections = [System.Collections.Generic.List[hashtable]]::new()
    $keys     = [ordered]@{}

    foreach ($group in $groups) {
        $sectionItems = [System.Collections.Generic.List[hashtable]]::new()
        foreach ($raw in @($group.Items)) {
            $item = @{
                Key         = [string]$raw.Key
                Text        = [string]$raw.Text
                Note        = if ($raw.ContainsKey('Note'))        { [string]$raw.Note }      else { '' }
                NoteToken   = if ($raw.ContainsKey('NoteToken'))   { [string]$raw.NoteToken } else { '' }
                Command     = [string]$raw.Command
                Arguments   = if ($raw.ContainsKey('Arguments'))   { [hashtable]$raw.Arguments } else { @{} }
                Destructive = [bool]$raw.Destructive
                Pause       = [bool]$raw.Pause
                Task        = if ($raw.ContainsKey('Task'))        { [string]$raw.Task }      else { '' }
                Group       = [string]$group.Title
            }

            if (-not $item.Key)     { throw "menu.psd1: an item in '$($group.Title)' has no Key." }
            if (-not $item.Command) { throw "menu.psd1: item '$($item.Key)' has no Command." }

            $upper = $item.Key.ToUpperInvariant()
            if ($keys.Contains($upper)) {
                throw "menu.psd1: key '$($item.Key)' is used twice ('$($keys[$upper].Text)' and '$($item.Text)')."
            }
            $keys[$upper] = $item
            $items.Add($item)
            $sectionItems.Add($item)
        }
        $sections.Add(@{ Title = [string]$group.Title; Items = $sectionItems.ToArray() })
    }

    $quitKey = if ($data.QuitKey) { ([string]$data.QuitKey).ToUpperInvariant() } else { 'Q' }
    if ($keys.Contains($quitKey)) {
        throw "menu.psd1: QuitKey '$quitKey' collides with a menu item."
    }

    # Align the Note column against the widest label that actually has a
    # note, not against the widest label overall - otherwise one long
    # unannotated line pushes every annotation off to the right.
    $annotated = @($items | Where-Object { $_.Note })
    $noteColumn = if ($annotated.Count -gt 0) {
        (($annotated | ForEach-Object { $_.Text.Length }) | Measure-Object -Maximum).Maximum + 1
    } else { 0 }

    # ---- tasks: 'Menu' first, then menu items in display order, then any
    #      task that has no menu item.
    $tasks     = [ordered]@{}
    $explicit  = @($data.Tasks)

    $addTask = {
        param($name, $command, $description)
        $name = [string]$name
        if (-not $name) { return }
        if ($tasks.Contains($name)) {
            throw "menu.psd1: task '$name' is declared twice."
        }
        $tasks[$name] = @{
            Name        = $name
            Command     = [string]$command
            Description = [string]$description
        }
    }

    $menuTask = $explicit | Where-Object { [string]$_.Name -eq 'Menu' } | Select-Object -First 1
    if (-not $menuTask) { throw "menu.psd1: no task named 'Menu'." }
    & $addTask 'Menu' $menuTask.Command $menuTask.Description

    foreach ($item in $items) {
        if ($item.Task) { & $addTask $item.Task $item.Command "Menu item $($item.Key): $($item.Text)" }
    }
    foreach ($entry in $explicit) {
        if ([string]$entry.Name -eq 'Menu') { continue }
        & $addTask $entry.Name $entry.Command $entry.Description
    }

    $script:IcMenuDefinition = @{
        Title      = [string]$data.Title
        Subtitle   = [string]$data.Subtitle
        QuitKey    = $quitKey
        QuitText   = if ($data.QuitText) { [string]$data.QuitText } else { 'Quit' }
        Sections   = $sections.ToArray()
        Items      = $items.ToArray()
        Keys       = $keys
        NoteColumn = [int]$noteColumn
        Tasks      = $tasks
        TaskNames  = @($tasks.Keys)
    }
    return $script:IcMenuDefinition
}

#endregion

#region ---- PRIVATE\IcAdamSchema.ps1 ----------------------------------------

# Run-time discovery of the Horizon ADAM (AD LDS) layout.
#
# Nothing here assumes a partition name. The partition is the naming context
# that really holds OU=Servers and OU=Server Groups, whatever it is called
# (dc=vdi,dc=vmware,dc=int before 2503, dc=vdi,dc=horizon,dc=internal after).
# The schema check reads the live schema so a scan refuses to run, or runs
# report-only, when the classes and attributes it relies on are not there.

function Get-IcRootDse {
    [CmdletBinding()]
    param([string]$Server = 'localhost:389')

    $rootDse = $null
    try {
        $rootDse = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/RootDSE")
        $contexts = @($rootDse.Properties['namingContexts'] | ForEach-Object { [string]$_ })
        $schema   = [string](@($rootDse.Properties['schemaNamingContext']) | Select-Object -First 1)
        $config   = [string](@($rootDse.Properties['configurationNamingContext']) | Select-Object -First 1)
        return [pscustomobject]@{
            NamingContexts = $contexts
            Schema         = $schema
            Configuration  = $config
        }
    } catch {
        Write-IcLog "RootDSE lookup on $Server failed: $($_.Exception.Message)" -Level DEBUG
        return $null
    } finally {
        if ($rootDse) { $rootDse.Dispose() }
    }
}

function Test-IcLdapObject {
    # True when the DN exists. Errors other than "no such object" throw, so a
    # caller never mistakes an unreachable server for a missing object.
    [CmdletBinding()]
    param(
        [string]$Server = 'localhost:389',
        [Parameter(Mandatory)][string]$DistinguishedName
    )
    return [System.DirectoryServices.DirectoryEntry]::Exists("LDAP://$Server/$DistinguishedName")
}

function Resolve-IcHorizonNamingContext {
    [CmdletBinding()]
    param([string]$Server = 'localhost:389')

    $rootDse = Get-IcRootDse -Server $Server
    if (-not $rootDse) {
        Write-IcLog "Cannot read RootDSE on $Server. Run this on a Connection Server, elevated, with the Horizon ADAM instance running." -Level ERROR
        return $null
    }

    $skip = @($rootDse.Schema, $rootDse.Configuration | Where-Object { $_ })
    $candidates = @($rootDse.NamingContexts | Where-Object { $_ -and ($skip -notcontains $_) })

    $found = [System.Collections.Generic.List[string]]::new()
    try {
        foreach ($nc in $candidates) {
            if ((Test-IcLdapObject -Server $Server -DistinguishedName "OU=Servers,$nc") -and
                (Test-IcLdapObject -Server $Server -DistinguishedName "OU=Server Groups,$nc")) {
                $found.Add($nc)
            }
        }
    } catch {
        Write-IcLog "Checking the naming contexts on $Server failed: $($_.Exception.Message)" -Level ERROR
        return $null
    }

    if ($found.Count -eq 1) {
        Write-IcLog "Horizon partition (holds OU=Servers and OU=Server Groups): $($found[0])" -Level INFO
        return $found[0]
    }
    if ($found.Count -eq 0) {
        Write-IcLog ("No naming context on $Server holds both OU=Servers and OU=Server Groups. Contexts seen: {0}" -f ($candidates -join '; ')) -Level ERROR
        return $null
    }

    $vdi = @($found | Where-Object { $_ -match (Get-IcPattern -Name 'VdiNamingContext') })
    if ($vdi.Count -eq 1) {
        Write-IcLog "Horizon partition (holds OU=Servers and OU=Server Groups, named dc=vdi): $($vdi[0])" -Level INFO
        return $vdi[0]
    }
    Write-IcLog ("More than one naming context holds OU=Servers and OU=Server Groups; refusing to pick one: {0}" -f ($found -join '; ')) -Level ERROR
    return $null
}

function Get-IcAdamSchemaName {
    # Looks up lDAPDisplayNames in the schema partition. Returns a
    # case-insensitive hashtable of name -> 'class' | 'attribute' | 'other'
    # for the names that exist. Throws on any directory error.
    [CmdletBinding()]
    param(
        [string]$Server = 'localhost:389',
        [Parameter(Mandatory)][string]$SchemaNamingContext,
        [Parameter(Mandatory)][string[]]$Name
    )

    foreach ($n in $Name) {
        if ($n -notmatch '^[A-Za-z0-9-]+$') { throw "Invalid schema name '$n'." }
    }
    $filter = '(|' + (($Name | ForEach-Object { "(lDAPDisplayName=$_)" }) -join '') + ')'

    $map = [hashtable]::new([System.StringComparer]::OrdinalIgnoreCase)
    $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$SchemaNamingContext")
    $searcher = $null
    $results = $null
    try {
        $searcher = New-Object System.DirectoryServices.DirectorySearcher($entry)
        $searcher.Filter = $filter
        $searcher.SearchScope = [System.DirectoryServices.SearchScope]::OneLevel
        $searcher.PageSize = 1000
        [void]$searcher.PropertiesToLoad.Add('ldapdisplayname')
        [void]$searcher.PropertiesToLoad.Add('objectclass')
        $results = $searcher.FindAll()
        foreach ($r in $results) {
            $ldn = [string](@($r.Properties['ldapdisplayname']) | Select-Object -First 1)
            if (-not $ldn) { continue }
            $classes = @($r.Properties['objectclass'] | ForEach-Object { [string]$_ })
            $map[$ldn] = if ($classes -contains 'classSchema') { 'class' }
                         elseif ($classes -contains 'attributeSchema') { 'attribute' }
                         else { 'other' }
        }
    } finally {
        if ($null -ne $results) { $results.Dispose() }
        if ($searcher) { $searcher.Dispose() }
        $entry.Dispose()
    }
    return $map
}

function Get-IcAdamSchemaMaster {
    # fSMORoleOwner of the schema partition, for the log only. The cleanup
    # never changes the schema, so a missing value is not an error.
    [CmdletBinding()]
    param(
        [string]$Server = 'localhost:389',
        [Parameter(Mandatory)][string]$SchemaNamingContext
    )

    $entry = $null
    try {
        $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$SchemaNamingContext")
        return [string](@($entry.Properties['fSMORoleOwner']) | Select-Object -First 1)
    } catch {
        Write-IcLog "Reading fSMORoleOwner on $SchemaNamingContext failed: $($_.Exception.Message)" -Level DEBUG
        return $null
    } finally {
        if ($entry) { $entry.Dispose() }
    }
}

function Test-IcPaeVmSchema {
    # CanScan is false when pae-VM cannot be confirmed. Any other class or
    # attribute the scan reads that is missing becomes a reason, which makes
    # the report untrusted (removal refused).
    [CmdletBinding()]
    param([string]$Server = 'localhost:389')

    $classes    = @('pae-VM', 'pae-ServerPool')
    $attributes = @('cn', 'whenCreated', 'pae-DisplayName', 'ipHostNumber', 'pae-MOID', 'pae-VmPath', 'pae-MemberDN')

    $rootDse = Get-IcRootDse -Server $Server
    if (-not $rootDse) {
        Write-IcLog "Cannot read RootDSE on $Server, so the schema cannot be checked." -Level ERROR
        return @{ CanScan = $false; Reasons = @('RootDSE could not be read'); Missing = @() }
    }
    if (-not $rootDse.Schema) {
        Write-IcLog "RootDSE on $Server has no schemaNamingContext, so the schema cannot be checked." -Level ERROR
        return @{ CanScan = $false; Reasons = @('RootDSE has no schemaNamingContext'); Missing = @() }
    }

    try {
        $found = Get-IcAdamSchemaName -Server $Server -SchemaNamingContext $rootDse.Schema -Name ($classes + $attributes)
    } catch {
        Write-IcLog "Reading the schema at $($rootDse.Schema) failed: $($_.Exception.Message)" -Level ERROR
        return @{ CanScan = $false; Reasons = @('the schema could not be read'); Missing = @() }
    }

    $missing = [System.Collections.Generic.List[string]]::new()
    foreach ($c in $classes)    { if ($found[$c] -ne 'class')     { $missing.Add($c) } }
    foreach ($a in $attributes) { if ($found[$a] -ne 'attribute') { $missing.Add($a) } }

    $master = Get-IcAdamSchemaMaster -Server $Server -SchemaNamingContext $rootDse.Schema
    if ($master) { Write-IcLog "Schema master (fSMORoleOwner): $master" -Level INFO }
    else         { Write-IcLog 'Schema master (fSMORoleOwner) not readable; not needed for this cleanup.' -Level DEBUG }

    if ($missing -contains 'pae-VM') {
        Write-IcLog "The schema at $($rootDse.Schema) has no pae-VM class. This is not the layout this cleanup was written for; refusing to scan." -Level ERROR
        return @{ CanScan = $false; Reasons = @('the schema has no pae-VM class'); Missing = $missing.ToArray() }
    }

    $reasons = @()
    if ($missing.Count -gt 0) {
        Write-IcLog ("Schema is missing: {0}. The scan runs as a report only." -f ($missing -join ', ')) -Level WARN
        $reasons = @("the schema is missing $($missing -join ', ')")
    } else {
        Write-IcLog 'Schema check: pae-VM, pae-ServerPool and every attribute read are present.' -Level OK
    }
    return @{ CanScan = $true; Reasons = $reasons; Missing = $missing.ToArray() }
}

function ConvertFrom-IcLdapRange {
    # 'pae-memberdn;range=0-1499' -> Attribute, Low, High ('*' for the last chunk).
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    if ($Name -notmatch '^(?<attr>[^;]+);range=(?<low>\d+)-(?<high>\d+|\*)$') { return $null }
    return [pscustomobject]@{
        Attribute = $Matches['attr']
        Low       = [long]$Matches['low']
        High      = $Matches['high']
    }
}

function Read-IcLdapRangedValue {
    # AD LDS returns at most MaxValRange values of a multi-valued attribute in
    # one read and names the property 'attr;range=low-high'. This reads every
    # chunk until the server marks the last one with '*'.
    [CmdletBinding()]
    param(
        [string]$Server = 'localhost:389',
        [Parameter(Mandatory)][string]$DistinguishedName,
        [Parameter(Mandatory)][string]$Attribute
    )

    $values = [System.Collections.Generic.List[string]]::new()
    $low = 0
    for ($chunk = 0; $chunk -lt 10000; $chunk++) {
        $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$DistinguishedName")
        $searcher = $null
        try {
            $searcher = New-Object System.DirectoryServices.DirectorySearcher($entry)
            $searcher.Filter = '(objectClass=*)'
            $searcher.SearchScope = [System.DirectoryServices.SearchScope]::Base
            [void]$searcher.PropertiesToLoad.Add("$Attribute;range=$low-*")
            $r = $searcher.FindOne()
            if (-not $r) { throw "'$DistinguishedName' was not found." }

            $names = @($r.Properties.PropertyNames | ForEach-Object { [string]$_ })
            $ranged = $names | Where-Object { (ConvertFrom-IcLdapRange -Name $_).Attribute -eq $Attribute } | Select-Object -First 1
            if (-not $ranged) {
                $plain = $names | Where-Object { $_ -eq $Attribute } | Select-Object -First 1
                if ($plain) {
                    foreach ($v in $r.Properties[$plain]) { $values.Add([string]$v) }
                    return , $values.ToArray()
                }
                if ($chunk -eq 0) { return , $values.ToArray() }
                throw "Ranged read of $Attribute on '$DistinguishedName' stopped without a final chunk at value $low."
            }

            foreach ($v in $r.Properties[$ranged]) { $values.Add([string]$v) }
            $range = ConvertFrom-IcLdapRange -Name $ranged
            if ($range.High -eq '*') { return , $values.ToArray() }
            $low = [long]$range.High + 1
        } finally {
            if ($searcher) { $searcher.Dispose() }
            $entry.Dispose()
        }
    }
    throw "Ranged read of $Attribute on '$DistinguishedName' did not finish."
}

function Get-IcPaeVmPoolMemberValue {
    # pae-MemberDN values of one pool search result, following ranged
    # retrieval when the server split them.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Properties,
        [string]$Server = 'localhost:389',
        [Parameter(Mandatory)][string]$DistinguishedName
    )

    $names = if ($null -ne $Properties.PropertyNames) { @($Properties.PropertyNames) } else { @($Properties.Keys) }
    $names = @($names | ForEach-Object { [string]$_ })

    $plain = $names | Where-Object { $_ -eq 'pae-memberdn' } | Select-Object -First 1
    if ($plain) { return , @($Properties[$plain] | ForEach-Object { [string]$_ }) }

    $ranged = $names | Where-Object { (ConvertFrom-IcLdapRange -Name $_).Attribute -eq 'pae-memberdn' } | Select-Object -First 1
    if ($ranged) {
        $all = Read-IcLdapRangedValue -Server $Server -DistinguishedName $DistinguishedName -Attribute 'pae-memberdn'
        return , @($all)
    }
    return , @()
}

#endregion

#region ---- PRIVATE\IcAdminCli.ps1 ------------------------------------------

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

#endregion

#region ---- PRIVATE\IcAdvisor.ps1 -------------------------------------------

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

#endregion

#region ---- PRIVATE\IcConfig.ps1 --------------------------------------------

<#
  Load and save config.json. Never holds a secret.
#>

function Import-IcConfig {
    [CmdletBinding()] param()
    $cfg = [ordered]@{}
    foreach ($k in $script:DefaultConfig.Keys) { $cfg[$k] = $script:DefaultConfig[$k] }

    if (Test-Path -LiteralPath $script:Ctx.ConfigPath) {
        try {
            $loaded = Get-Content -LiteralPath $script:Ctx.ConfigPath -Raw -ErrorAction Stop |
                      ConvertFrom-Json -ErrorAction Stop
            foreach ($p in $loaded.PSObject.Properties) {
                if ($cfg.Contains($p.Name)) { $cfg[$p.Name] = $p.Value }
            }
            Write-IcLog "Loaded settings from $($script:Ctx.ConfigPath)" -Level DEBUG
        } catch {
            Write-IcLog "config.json is unreadable ($($_.Exception.Message)); using defaults." -Level WARN
        }
    } else {
        Write-IcLog 'No config.json yet - defaults in use (written on exit).' -Level DEBUG
    }

    $script:Ctx.Config = $cfg
}

function Export-IcConfig {
    [CmdletBinding()] param()
    try {
        $script:Ctx.Config['LastRun']        = (Get-Date).ToString('s')
        $script:Ctx.Config['LastRunVersion'] = $script:ScriptVersion
        $script:Ctx.Config['ToolsPath']      = [string]$script:Ctx.ToolsPath
        [pscustomobject]$script:Ctx.Config |
            ConvertTo-Json -Depth 5 |
            Set-Content -LiteralPath $script:Ctx.ConfigPath -Encoding utf8 -ErrorAction Stop
        Write-IcLog "Settings saved to $($script:Ctx.ConfigPath)" -Level DEBUG
    } catch {
        Write-IcLog "Could not save config.json: $($_.Exception.Message)" -Level WARN
    }
}

#endregion

#region ---- PRIVATE\IcDbChkPreset.ps1 ---------------------------------------

<#
  Fixed horizondbchk presets: command lines that are run exactly as written,
  with no prompts that could change them.
#>

function Get-IcDbChkScanPresetArgument {
    <#
      Arguments after --scanMachines for the "scan all pools, remove up to 1000"
      preset. The full command line is:

        horizondbchk.cmd --scanMachines --limit 1000 --force --verbose

      Checked against horizondbchk 8.18.0 (Horizon 2603): --scanMachines reads
      --desktopName, --limit and --force; --verbose is a global option. There
      is no --desktopName, so every pool is scanned.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param()

    return @('--limit', '1000', '--force', '--verbose')
}

function Invoke-IcDbChkScanPreset {
    <#
      Run the preset scan. --force means the utility itself never asks before
      it removes a machine, so the typed confirmation here is the only gate.
    #>
    [CmdletBinding()]
    param()

    Invoke-IcTask -Name 'DbChkScanPreset' -Body {
        Write-IcLog 'Preset: scan every pool and remove up to 1000 inconsistent machine records without per-machine prompts.' -Level WARN
        Write-IcLog 'Back up ADAM first (menu item 2). Machines in the Deleting state are not removed by this command.' -Level INFO

        Invoke-IcDbChk -Operation '--scanMachines' -ExtraArgs @(Get-IcDbChkScanPresetArgument) `
                       -Label 'dbchk_scanMachines_preset' -Destructive -Target 'all pools' `
                       -Impact 'Up to 1000 machine(s) are removed from the Horizon database with no further confirmation. Restore needs the ADAM backup from menu item 2.' | Out-Null
    }
}

#endregion

#region ---- PRIVATE\IcDiscovery.ps1 -----------------------------------------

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

#endregion

#region ---- PRIVATE\IcLdap.ps1 ----------------------------------------------

<#
  Direct reads from the Horizon ADAM (AD LDS) instance: naming context,
  this pod's client UUID, and machine-name lookups.
#>

function Get-IcVdiNamingContext {
    <#
      The Horizon ADAM partition picked by name from RootDSE: the one naming
      context that matches the VdiNamingContext pattern (DC=vdi,DC=vmware,DC=int,
      or DC=vdi,DC=horizon,DC=internal from Horizon 2503). $null when none or
      more than one matches; it never falls back to some other context. Code
      that changes ADAM uses Resolve-IcHorizonNamingContext instead, which
      checks what the partition holds rather than what it is called.
    #>
    [CmdletBinding()]
    param([string]$Server = 'localhost:389')

    $rootDse = Get-IcRootDse -Server $Server
    if (-not $rootDse) { return $null }

    $vdi = @($rootDse.NamingContexts | Where-Object { $_ -match (Get-IcPattern -Name 'VdiNamingContext') })
    if ($vdi.Count -eq 1) { return $vdi[0] }
    if ($vdi.Count -eq 0) {
        Write-IcLog ("No Horizon naming context (DC=vdi,...) on {0}. Contexts: {1}" -f $Server, ($rootDse.NamingContexts -join '; ')) -Level DEBUG
    } else {
        Write-IcLog ("More than one DC=vdi naming context on {0}; not picking one: {1}" -f $Server, ($vdi -join '; ')) -Level WARN
    }
    return $null
}

function Get-IcClientUuid {
    <#
      The utilities' -clientId wants this pod's client UUID, which the Omnissa
      guide says to read with ADSI Edit from the pae-GUID attribute of
      CN=Common,OU=Global,OU=Properties,<vdi naming context>. Read it over LDAP
      instead so the operator does not have to go hunting in ADSI Edit.
    #>
    [CmdletBinding()]
    param([string]$Server = 'localhost:389')

    $vdi = Get-IcVdiNamingContext -Server $Server
    if (-not $vdi) {
        Write-IcLog 'No ADAM naming context available - cannot read the client UUID here.' -Level DEBUG
        return $null
    }

    $dn = "CN=Common,OU=Global,OU=Properties,$vdi"
    try {
        $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$dn")
        $guid  = $null
        if ($entry.Properties.Contains('pae-GUID') -and $entry.Properties['pae-GUID'].Count -gt 0) {
            $raw = $entry.Properties['pae-GUID'][0]
            if ($raw -is [byte[]]) { $guid = ([guid]::new($raw)).ToString() } else { $guid = ([string]$raw).Trim('{','}') }
        }
        $entry.Dispose()
        if ($guid) {
            Write-IcLog "Client UUID read from $dn" -Level DEBUG
            return $guid
        }
        Write-IcLog "$dn has no pae-GUID value." -Level DEBUG
    } catch {
        Write-IcLog "Could not read pae-GUID from $dn : $($_.Exception.Message)" -Level DEBUG
    }
    return $null
}

function Get-IcLdapMachineName {
    <# Machine (pae-VM) names straight out of the local ADAM instance. #>
    [CmdletBinding()]
    param([string]$Server = 'localhost:389')

    $names = [System.Collections.Generic.List[string]]::new()
    $ctx = Get-IcVdiNamingContext -Server $Server
    if (-not $ctx) {
        Write-IcLog "Could not read machine names from ADAM: no single Horizon naming context on $Server." -Level WARN
        return @()
    }

    $entry = $null; $searcher = $null; $results = $null
    try {
        $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$ctx")
        $searcher = New-Object System.DirectoryServices.DirectorySearcher($entry)
        $searcher.Filter    = '(objectClass=pae-VM)'
        $searcher.PageSize  = 1000
        $searcher.SizeLimit = 0
        $searcher.PropertiesToLoad.Add('cn') | Out-Null
        $searcher.PropertiesToLoad.Add('pae-displayname') | Out-Null

        $results = $searcher.FindAll()
        foreach ($r in $results) {
            foreach ($p in 'pae-displayname','cn') {
                if ($r.Properties.Contains($p) -and $r.Properties[$p].Count -gt 0) {
                    $names.Add([string]$r.Properties[$p][0])
                }
            }
        }
    } catch {
        Write-IcLog "Could not read machine names from ADAM: $($_.Exception.Message)" -Level WARN
    } finally {
        if ($null -ne $results) { $results.Dispose() }
        if ($searcher) { $searcher.Dispose() }
        if ($entry)    { $entry.Dispose() }
    }
    return $names.ToArray()
}

#endregion

#region ---- PRIVATE\IcLmvUtil.ps1 -------------------------------------------

<#
  lmvutil.cmd (Cloud Pod Architecture): argument builders for the documented
  command options, the read-only / state-changing classification, and the
  runner. Builders throw on an invalid combination, so nothing half-built is
  ever sent.

  --join is never built. It takes the remote Connection Server's password as
  an argument, which would put it in the process list and the logs.
#>

function Test-IcLmvUtilStateChange {
    <# True unless the command only lists or shows. Anything unrecognised counts as a change. #>
    [OutputType([bool])]
    [CmdletBinding()]
    param([string[]]$ArgumentList = @())

    $readOnly = @(
        'help'
        'listPods'
        'listSites'
        'listGlobalEntitlements'
        'listGlobalApplicationEntitlements'
        'listAssociatedPools'
        'listEntitlements'
        'listUserAssignments'
        'showUserHomeSites'
        'showGroupHomeSites'
        'resolveUserHomeSite'
    )
    $cmd = Get-IcAdminCliCommandName -ArgumentList $ArgumentList
    if (-not $cmd) { return $true }
    return ($cmd -notin $readOnly)
}

function Get-IcLmvUtilConfirmPhrase {
    <# The typed phrase for a state change; the ones that break a federation get their own. #>
    [OutputType([string])]
    [CmdletBinding()]
    param([string[]]$ArgumentList = @())

    switch (Get-IcAdminCliCommandName -ArgumentList $ArgumentList) {
        'uninitialize' { return 'UNINITIALIZE' }
        'unjoin' { return 'UNJOIN' }
        'ejectPod' { return 'EJECT' }
        'deleteSite' { return 'DELETE' }
        'deleteGlobalEntitlement' { return 'DELETE' }
        'deleteGlobalApplicationEntitlement' { return 'DELETE' }
        'activatePendingCertificate' { return 'ACTIVATE' }
    }
    return 'YES'
}

function Get-IcLmvUtilFederationArgument {
    <#
      --initialize, --uninitialize, --unjoin, --ejectPod --pod and --updatePod.
      --join is deliberately not offered (see the file header).
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('initialize', 'uninitialize', 'unjoin', 'ejectPod', 'updatePod')]
        [string]$Operation,
        [string]$PodName,
        [string]$NewPodName,
        [string]$Description
    )

    switch ($Operation) {
        'ejectPod' {
            Assert-IcCpaName -Value $PodName -What 'The pod name'
            return @('--ejectPod', '--pod', $PodName)
        }
        'updatePod' {
            Assert-IcCpaName -Value $PodName -What 'The pod name'
            if (-not $NewPodName -and -not $Description) { throw '--updatePod needs a new pod name, a description, or both.' }
            $list = @('--updatePod', '--podName', $PodName)
            if ($NewPodName) {
                Assert-IcCpaName -Value $NewPodName -What 'The new pod name'
                $list += @('--newPodName', $NewPodName)
            }
            if ($Description) {
                Assert-IcCpaDescription -Value $Description
                $list += @('--description', $Description)
            }
            return $list
        }
        default { return @('--' + $Operation.ToLowerInvariant()) }
    }
}

function Get-IcLmvUtilSiteArgument {
    <# --createSite, --editSite, --deleteSite and --assignPodToSite. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('createSite', 'editSite', 'deleteSite', 'assignPodToSite')]
        [string]$Operation,
        [Parameter(Mandatory)][string]$SiteName,
        [string]$NewSiteName,
        [string]$Description,
        [string]$PodName
    )

    Assert-IcCpaName -Value $SiteName -What 'The site name'
    if ($Description) { Assert-IcCpaDescription -Value $Description }

    switch ($Operation) {
        'createSite' {
            $list = @('--createSite', '--siteName', $SiteName)
            if ($Description) { $list += @('--description', $Description) }
            return $list
        }
        'editSite' {
            if (-not $NewSiteName -and -not $Description) { throw '--editSite needs a new site name, a description, or both.' }
            $list = @('--editSite', '--siteName', $SiteName)
            if ($NewSiteName) {
                Assert-IcCpaName -Value $NewSiteName -What 'The new site name'
                $list += @('--newSiteName', $NewSiteName)
            }
            if ($Description) { $list += @('--description', $Description) }
            return $list
        }
        # The published syntax spells this one --sitename, all lower case.
        'deleteSite' { return @('--deleteSite', '--sitename', $SiteName) }
        'assignPodToSite' {
            Assert-IcCpaName -Value $PodName -What 'The pod name'
            return @('--assignPodToSite', '--podName', $PodName, '--siteName', $SiteName)
        }
    }
}

function Get-IcLmvUtilEntitlementArgument {
    <#
      Create, update or delete a global desktop or application entitlement.
      Covers the common options. The rest (tags, category folders, client
      restrictions, backup entitlements...) are listed by
      "lmvutil --createGlobalEntitlement --help".
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('create', 'update', 'delete')][string]$Operation,
        [Parameter(Mandatory)][ValidateSet('Desktop', 'Application')][string]$Type,
        [Parameter(Mandatory)][string]$EntitlementName,
        [string]$Scope,
        [string]$DesktopKind,
        [string]$AliasName,
        [switch]$DisableAliasName,
        [string]$Description,
        [switch]$Disabled,
        [switch]$Enabled,
        [switch]$FromHome,
        [switch]$RequireHomeSite,
        [switch]$MultipleSessionAutoClean,
        [string]$DefaultProtocol,
        [switch]$PreLaunch
    )

    $isApp = $Type -eq 'Application'
    $noun  = if ($isApp) { 'GlobalApplicationEntitlement' } else { 'GlobalEntitlement' }
    Assert-IcCpaName -Value $EntitlementName -What 'The global entitlement name'
    if ($Operation -eq 'delete') { return @("--delete$noun", '--entitlementName', $EntitlementName) }

    if ($Scope -and $Scope -notin @('ANY', 'SITE', 'LOCAL')) { throw "--scope is ANY, SITE or LOCAL, not '$Scope'." }
    if ($Operation -eq 'create' -and -not $Scope) { throw 'A new global entitlement needs a scope: ANY, SITE or LOCAL.' }

    if ($DesktopKind) {
        if ($DesktopKind -notin @('Dedicated', 'Floating')) { throw "A global desktop entitlement is Dedicated or Floating, not '$DesktopKind'." }
        if ($isApp -or $Operation -ne 'create') { throw 'Dedicated or floating is chosen only when a global desktop entitlement is created.' }
    } elseif ($Operation -eq 'create' -and -not $isApp) {
        throw 'A new global desktop entitlement must be dedicated or floating (--isDedicated or --isFloating).'
    }

    if ($AliasName -and $DisableAliasName) { throw '--aliasName and --disableAliasName cannot be used together.' }
    if ($Description) { Assert-IcCpaDescription -Value $Description }
    if ($Disabled -and $Enabled) { throw '--disabled and --enabled cannot be used together.' }
    if ($Enabled -and $Operation -eq 'create') { throw '--enabled applies only to an update; a new entitlement is enabled unless --disabled is given.' }
    if ($RequireHomeSite -and $Operation -eq 'create' -and -not $FromHome) { throw '--requireHomeSite applies only together with --fromHome.' }
    if ($DefaultProtocol) {
        if ($DefaultProtocol -notin @('BLAST', 'PCOIP', 'RDP')) { throw "--defaultProtocol is BLAST, PCOIP or RDP, not '$DefaultProtocol'." }
        if ($isApp -and $DefaultProtocol -eq 'RDP') { throw 'Global application entitlements take PCOIP or BLAST, not RDP.' }
    }
    if ($PreLaunch -and -not $isApp) { throw '--preLaunch applies only to global application entitlements.' }

    $verb = if ($Operation -eq 'create') { 'create' } else { 'update' }
    $list = @("--$verb$noun", '--entitlementName', $EntitlementName)
    if ($AliasName) { $list += @('--aliasName', $AliasName) }
    if ($DisableAliasName) { $list += '--disableAliasName' }
    if ($Scope) { $list += @('--scope', $Scope.ToUpperInvariant()) }
    if ($DesktopKind) { $list += $(if ($DesktopKind -eq 'Dedicated') { '--isDedicated' } else { '--isFloating' }) }
    if ($Description) { $list += @('--description', $Description) }
    if ($Disabled) { $list += '--disabled' }
    if ($Enabled) { $list += '--enabled' }
    if ($FromHome) { $list += '--fromHome' }
    if ($MultipleSessionAutoClean) { $list += '--multipleSessionAutoClean' }
    if ($RequireHomeSite) { $list += '--requireHomeSite' }
    if ($DefaultProtocol) { $list += @('--defaultProtocol', $DefaultProtocol.ToUpperInvariant()) }
    if ($PreLaunch) { $list += '--preLaunch' }

    if ($Operation -eq 'update' -and $list.Count -eq 3) { throw 'Nothing to change: give at least one option to update.' }
    return $list
}

function Get-IcLmvUtilPoolArgument {
    <# --addPoolAssociation, --removePoolAssociation and --listAssociatedPools. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('add', 'remove', 'list')][string]$Operation,
        [Parameter(Mandatory)][string]$EntitlementName,
        [string]$PoolId
    )

    Assert-IcCpaName -Value $EntitlementName -What 'The global entitlement name'
    if ($Operation -eq 'list') { return @('--listAssociatedPools', '--entitlementName', $EntitlementName) }

    if ($PoolId -notmatch (Get-IcPattern -Name 'PoolId')) {
        throw "--poolId takes the pool's ID (letters, digits, - and _), not its display name: '$PoolId'"
    }
    $verb = if ($Operation -eq 'add') { '--addPoolAssociation' } else { '--removePoolAssociation' }
    return @($verb, '--entitlementName', $EntitlementName, '--poolId', $PoolId)
}

function Get-IcLmvUtilMemberArgument {
    <# --addUserEntitlement, --addGroupEntitlement, --removeUserEntitlement, --removeGroupEntitlement. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('add', 'remove')][string]$Operation,
        [Parameter(Mandatory)][ValidateSet('User', 'Group')][string]$Kind,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$EntitlementName
    )

    $isUser = $Kind -eq 'User'
    Assert-IcDomainPrincipal -Value $Name -What $(if ($isUser) { 'The user' } else { 'The group' })
    Assert-IcCpaName -Value $EntitlementName -What 'The global entitlement name'

    $verb = if ($Operation -eq 'add') { 'add' } else { 'remove' }
    $noun = if ($isUser) { 'UserEntitlement' } else { 'GroupEntitlement' }
    $flag = if ($isUser) { '--userName' } else { '--groupName' }
    return @("--$verb$noun", $flag, $Name, '--entitlementName', $EntitlementName)
}

function Get-IcLmvUtilHomeSiteArgument {
    <#
      --createUserHomeSite / --createGroupHomeSite, --deleteUserHomeSite /
      --deleteGroupHomeSite, --showUserHomeSites / --showGroupHomeSites and
      --resolveUserHomeSite. An entitlement name makes it a per-entitlement
      home site.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('create', 'delete', 'show', 'resolve')][string]$Operation,
        [Parameter(Mandatory)][ValidateSet('User', 'Group')][string]$Kind,
        [Parameter(Mandatory)][string]$Name,
        [string]$SiteName,
        [string]$EntitlementName
    )

    $isUser = $Kind -eq 'User'
    $k      = if ($isUser) { 'User' } else { 'Group' }
    $flag   = if ($isUser) { '--userName' } else { '--groupName' }
    Assert-IcDomainPrincipal -Value $Name -What $(if ($isUser) { 'The user' } else { 'The group' })
    if ($EntitlementName) { Assert-IcCpaName -Value $EntitlementName -What 'The global entitlement name' }

    switch ($Operation) {
        'create' {
            Assert-IcCpaName -Value $SiteName -What 'The site name'
            $list = @("--create$($k)HomeSite", $flag, $Name, '--siteName', $SiteName)
        }
        'delete' { $list = @("--delete$($k)HomeSite", $flag, $Name) }
        'show' { $list = @("--show$($k)HomeSites", $flag, $Name) }
        'resolve' {
            if (-not $isUser) { throw 'Only a user''s home site can be resolved; there is no group form.' }
            if (-not $EntitlementName) { throw '--resolveUserHomeSite needs the global entitlement name.' }
            return @('--resolveUserHomeSite', '--entitlementName', $EntitlementName, '--userName', $Name)
        }
    }
    if ($EntitlementName) { $list += @('--entitlementName', $EntitlementName) }
    return $list
}

function Get-IcLmvUtilListArgument {
    <#
      The listing commands. --listEntitlements and --listUserAssignments take
      exactly one filter each.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('pods', 'sites', 'globalEntitlements', 'globalApplicationEntitlements', 'entitlements', 'userAssignments')]
        [string]$Operation,
        [string]$UserName,
        [string]$GroupName,
        [string]$EntitlementName,
        [string]$PodName,
        [string]$SiteName
    )

    switch ($Operation) {
        'pods' { return @('--listPods') }
        'sites' { return @('--listSites') }
        'globalEntitlements' { return @('--listGlobalEntitlements') }
        'globalApplicationEntitlements' { return @('--listGlobalApplicationEntitlements') }
    }

    $filters = [ordered]@{
        '--userName'        = $UserName
        '--groupName'       = $GroupName
        '--entitlementName' = $EntitlementName
        '--podName'         = $PodName
        '--siteName'        = $SiteName
    }
    if ($Operation -eq 'entitlements') {
        $cmd     = '--listEntitlements'
        $allowed = @('--userName', '--groupName', '--entitlementName')
    } else {
        $cmd     = '--listUserAssignments'
        $allowed = @('--userName', '--entitlementName', '--podName', '--siteName')
    }
    $given = @($filters.Keys | Where-Object { $filters[$_] })
    if ($given.Count -ne 1 -or $given[0] -notin $allowed) {
        throw "$cmd takes exactly one of $($allowed -join ', ')."
    }

    $flag  = $given[0]
    $value = $filters[$flag]
    if ($flag -in @('--userName', '--groupName')) { Assert-IcDomainPrincipal -Value $value -What 'The user or group' }
    else { Assert-IcCpaName -Value $value -What 'The name' }
    return @($cmd, $flag, $value)
}

function Get-IcLmvUtilCertificateArgument {
    <# --createPendingCertificate and --activatePendingCertificate. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('createPending', 'activatePending')][string]$Operation)

    if ($Operation -eq 'createPending') { return @('--createPendingCertificate') }
    return @('--activatePendingCertificate')
}

function Invoke-IcLmvUtil {
    <# Classify an lmvutil command, pick its confirmation phrase, and run it through the shared runner. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [Parameter(Mandatory)][string[]]$AuthArgument,
        [string]$Target,
        [string]$Impact = ''
    )

    $cmd = Get-IcAdminCliCommandName -ArgumentList $ArgumentList
    $params = @{
        Tool         = 'lmvutil.cmd'
        ArgumentList = $ArgumentList
        AuthArgument = $AuthArgument
        StateChange  = [bool](Test-IcLmvUtilStateChange -ArgumentList $ArgumentList)
        Label        = ('lmvutil_' + $cmd.ToLowerInvariant())
        Target       = $Target
        Impact       = $Impact
        Phrase       = (Get-IcLmvUtilConfirmPhrase -ArgumentList $ArgumentList)
    }
    return (Invoke-IcAdminCli @params)
}

#endregion

#region ---- PRIVATE\IcLmvUtilMenu.ps1 ---------------------------------------

<#
  lmvutil sub-menus: one function per area, each collecting the answers for
  one documented command and handing them to Invoke-IcLmvUtil. Builders
  throw on an invalid combination; Invoke-IcTask catches that and records a
  Fail result, so nothing half-built is ever sent.
#>

function Invoke-IcLmvUtilFederation {
    <# Initialize, update, unjoin, eject and uninitialize. --join is not offered. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'lmvutil: pod federation' -Lines @(
        ' 1  Initialize Cloud Pod Architecture       --initialize     [changes state]'
        ' 2  Rename or describe a pod                --updatePod      [changes state]'
        ' 3  Unjoin this pod from the federation     --unjoin         [destructive]'
        ' 4  Eject an unreachable pod                --ejectPod       [destructive]'
        ' 5  Uninitialize the whole federation       --uninitialize   [destructive]'
    )
    $ops = @{ '1' = 'initialize'; '2' = 'updatePod'; '3' = 'unjoin'; '4' = 'ejectPod'; '5' = 'uninitialize' }
    if (-not $ops.ContainsKey($choice)) { return }
    $op = $ops[$choice]

    Invoke-IcTask -Name "LmvUtil_$op" -Body {
        $p = @{ Operation = $op }
        $target = 'this pod'
        $impact = ''
        switch ($op) {
            'initialize' {
                $target = 'this pod federation'
                $impact = 'Creates the Global Data Layer on every Connection Server in this pod. It can take several minutes.'
            }
            'updatePod' {
                $p.PodName     = Read-IcCpaName -Prompt 'Pod name, as --listPods shows it'
                $p.NewPodName  = Read-IcCpaName -Prompt 'New pod name (Enter to keep)' -AllowEmpty
                $p.Description = Read-IcLine -Prompt 'New description (Enter to keep)' -AllowEmpty
                $target = $p.PodName
            }
            'unjoin' {
                $impact = 'Removes this pod from the federation; its global entitlements and home sites stop applying here.'
            }
            'ejectPod' {
                $p.PodName = Read-IcCpaName -Prompt 'Pod to eject, as --listPods shows it'
                $target = $p.PodName
                $impact = 'For a pod that cannot be reached. Use --unjoin on a pod that is still running.'
            }
            'uninitialize' {
                $target = 'the whole pod federation'
                $impact = 'Removes Cloud Pod Architecture from every pod; all global entitlements, sites and home sites are lost.'
            }
        }
        Invoke-IcLmvUtil -ArgumentList @(Get-IcLmvUtilFederationArgument @p) -AuthArgument $AuthArgument `
                         -Target $target -Impact $impact | Out-Null
    }
}

function Invoke-IcLmvUtilSite {
    <# List, create, edit, assign pods to, and delete sites. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'lmvutil: sites' -Lines @(
        ' 1  List sites                              --listSites'
        ' 2  Create a site                           --createSite       [changes state]'
        ' 3  Rename or describe a site               --editSite         [changes state]'
        ' 4  Assign a pod to a site                  --assignPodToSite  [changes state]'
        ' 5  Delete a site                           --deleteSite       [destructive]'
    )
    $ops = @{ '1' = 'list'; '2' = 'createSite'; '3' = 'editSite'; '4' = 'assignPodToSite'; '5' = 'deleteSite' }
    if (-not $ops.ContainsKey($choice)) { return }
    $op = $ops[$choice]

    Invoke-IcTask -Name "LmvUtil_$op" -Body {
        if ($op -eq 'list') {
            Invoke-IcLmvUtil -ArgumentList @(Get-IcLmvUtilListArgument -Operation sites) -AuthArgument $AuthArgument | Out-Null
            return
        }
        $p = @{ Operation = $op; SiteName = (Read-IcCpaName -Prompt 'Site name') }
        switch ($op) {
            'createSite' { $p.Description = Read-IcLine -Prompt 'Description (Enter for none)' -AllowEmpty }
            'editSite' {
                $p.NewSiteName = Read-IcCpaName -Prompt 'New site name (Enter to keep)' -AllowEmpty
                $p.Description = Read-IcLine -Prompt 'New description (Enter to keep)' -AllowEmpty
            }
            'assignPodToSite' { $p.PodName = Read-IcCpaName -Prompt 'Pod name, as --listPods shows it' }
        }
        $impact = if ($op -eq 'deleteSite') { 'Pods in the site move to the Default First Site.' } else { '' }
        Invoke-IcLmvUtil -ArgumentList @(Get-IcLmvUtilSiteArgument @p) -AuthArgument $AuthArgument `
                         -Target $p.SiteName -Impact $impact | Out-Null
    }
}

function Invoke-IcLmvUtilEntitlement {
    <# List, create, update and delete global desktop and application entitlements. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'lmvutil: global entitlements' -Lines @(
        ' 1  List global desktop entitlements        --listGlobalEntitlements'
        ' 2  List global application entitlements    --listGlobalApplicationEntitlements'
        ' 3  Create a global desktop entitlement     --createGlobalEntitlement             [changes state]'
        ' 4  Create a global application entitlement --createGlobalApplicationEntitlement  [changes state]'
        ' 5  Update a global desktop entitlement     --updateGlobalEntitlement             [changes state]'
        ' 6  Update a global application entitlement --updateGlobalApplicationEntitlement  [changes state]'
        ' 7  Delete a global desktop entitlement     --deleteGlobalEntitlement             [destructive]'
        ' 8  Delete a global application entitlement --deleteGlobalApplicationEntitlement  [destructive]'
    )
    $forms = @{
        '1' = @('list', 'Desktop')
        '2' = @('list', 'Application')
        '3' = @('create', 'Desktop')
        '4' = @('create', 'Application')
        '5' = @('update', 'Desktop')
        '6' = @('update', 'Application')
        '7' = @('delete', 'Desktop')
        '8' = @('delete', 'Application')
    }
    if (-not $forms.ContainsKey($choice)) { return }
    $op   = $forms[$choice][0]
    $type = $forms[$choice][1]

    Invoke-IcTask -Name "LmvUtil_$($op)Global$type" -Body {
        if ($op -eq 'list') {
            $what = if ($type -eq 'Desktop') { 'globalEntitlements' } else { 'globalApplicationEntitlements' }
            Invoke-IcLmvUtil -ArgumentList @(Get-IcLmvUtilListArgument -Operation $what) -AuthArgument $AuthArgument | Out-Null
            return
        }

        $isApp = $type -eq 'Application'
        $p = @{
            Operation       = $op
            Type            = $type
            EntitlementName = (Read-IcCpaName -Prompt 'Global entitlement name')
        }
        $protocols = if ($isApp) { @('BLAST', 'PCOIP') } else { @('BLAST', 'PCOIP', 'RDP') }

        if ($op -eq 'create') {
            $p.Scope = Read-IcAdminCliChoice -Prompt 'Scope' -Allowed @('ANY', 'SITE', 'LOCAL') -Default 'ANY'
            if (-not $isApp) { $p.DesktopKind = Read-IcAdminCliChoice -Prompt 'User assignment' -Allowed @('Floating', 'Dedicated') }
            $p.Description     = Read-IcLine -Prompt 'Description (Enter for none)' -AllowEmpty
            $p.DefaultProtocol = Read-IcAdminCliChoice -Prompt 'Default protocol (Enter for the pool default)' -Allowed $protocols -AllowEmpty
            if ($isApp) {
                $p.PreLaunch = [switch](Read-IcYesNo -Prompt 'Pre-launch the application session (--preLaunch)?' -Default $false)
            } else {
                $p.FromHome = [switch](Read-IcYesNo -Prompt 'Use home sites (--fromHome)?' -Default $false)
                if ($p.FromHome) {
                    $p.RequireHomeSite = [switch](Read-IcYesNo -Prompt 'Only users with a home site (--requireHomeSite)?' -Default $false)
                }
                if ($p.DesktopKind -eq 'Floating') {
                    $p.MultipleSessionAutoClean = [switch](Read-IcYesNo -Prompt 'Log off duplicate sessions (--multipleSessionAutoClean)?' -Default $false)
                }
            }
            $p.Disabled = [switch](Read-IcYesNo -Prompt 'Create it disabled (--disabled)?' -Default $false)
        } elseif ($op -eq 'update') {
            Write-Host '  Press Enter to leave a setting unchanged.' -ForegroundColor Gray
            $p.Scope           = Read-IcAdminCliChoice -Prompt 'New scope' -Allowed @('ANY', 'SITE', 'LOCAL') -AllowEmpty
            $p.Description     = Read-IcLine -Prompt 'New description' -AllowEmpty
            $p.DefaultProtocol = Read-IcAdminCliChoice -Prompt 'New default protocol' -Allowed $protocols -AllowEmpty
            switch (Read-IcAdminCliChoice -Prompt 'Enable or disable' -Allowed @('enable', 'disable') -AllowEmpty) {
                'enable' { $p.Enabled = [switch]$true }
                'disable' { $p.Disabled = [switch]$true }
            }
        }

        $impact = switch ($op) {
            'delete' { 'Users lose access through this global entitlement in every pod. Associated pools are released, not deleted.' }
            'update' { 'Applies to every pod in the federation.' }
            default { '' }
        }
        Invoke-IcLmvUtil -ArgumentList @(Get-IcLmvUtilEntitlementArgument @p) -AuthArgument $AuthArgument `
                         -Target $p.EntitlementName -Impact $impact | Out-Null
    }
}

function Invoke-IcLmvUtilPool {
    <# List, add and remove pool associations. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'lmvutil: pool associations' -Lines @(
        ' 1  List pools in a global entitlement      --listAssociatedPools'
        ' 2  Add a pool to a global entitlement      --addPoolAssociation     [changes state]'
        ' 3  Remove a pool from a global entitlement --removePoolAssociation  [changes state]'
    )
    $ops = @{ '1' = 'list'; '2' = 'add'; '3' = 'remove' }
    if (-not $ops.ContainsKey($choice)) { return }
    $op = $ops[$choice]

    Invoke-IcTask -Name "LmvUtil_pool_$op" -Body {
        $p = @{ Operation = $op; EntitlementName = (Read-IcCpaName -Prompt 'Global entitlement name') }
        if ($op -ne 'list') {
            Write-Host '  Run this on a Connection Server in the pod that owns the pool.' -ForegroundColor Gray
            $p.PoolId = Read-IcLine -Prompt 'Pool ID (not the display name)' -Pattern (Get-IcPattern -Name 'PoolId') `
                                    -PatternHelp 'Enter the pool ID: letters, digits, - and _.'
        }
        $impact = if ($op -eq 'add') { 'A pool can belong to one global entitlement only.' } else { '' }
        Invoke-IcLmvUtil -ArgumentList @(Get-IcLmvUtilPoolArgument @p) -AuthArgument $AuthArgument `
                         -Target ("$($p.PoolId) in $($p.EntitlementName)".Trim()) -Impact $impact | Out-Null
    }
}

function Invoke-IcLmvUtilMember {
    <# Entitle users and groups to global entitlements, and list what they have. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'lmvutil: users and groups' -Lines @(
        ' 1  Global entitlements of a user           --listEntitlements --userName'
        ' 2  Global entitlements of a group          --listEntitlements --groupName'
        ' 3  Users and groups of a global entitlement --listEntitlements --entitlementName'
        ' 4  Entitle a user                          --addUserEntitlement      [changes state]'
        ' 5  Entitle a group                         --addGroupEntitlement     [changes state]'
        ' 6  Remove a user                           --removeUserEntitlement   [changes state]'
        ' 7  Remove a group                          --removeGroupEntitlement  [changes state]'
    )
    $forms = @{
        '1' = @('list', 'User')
        '2' = @('list', 'Group')
        '3' = @('list', 'Entitlement')
        '4' = @('add', 'User')
        '5' = @('add', 'Group')
        '6' = @('remove', 'User')
        '7' = @('remove', 'Group')
    }
    if (-not $forms.ContainsKey($choice)) { return }
    $op   = $forms[$choice][0]
    $kind = $forms[$choice][1]

    Invoke-IcTask -Name "LmvUtil_member_$($op)_$kind" -Body {
        if ($op -eq 'list') {
            $p = @{ Operation = 'entitlements' }
            switch ($kind) {
                'User' { $p.UserName = Read-IcAdminCliPrincipal -Kind User }
                'Group' { $p.GroupName = Read-IcAdminCliPrincipal -Kind Group }
                'Entitlement' { $p.EntitlementName = Read-IcCpaName -Prompt 'Global entitlement name' }
            }
            Invoke-IcLmvUtil -ArgumentList @(Get-IcLmvUtilListArgument @p) -AuthArgument $AuthArgument | Out-Null
            return
        }
        $p = @{
            Operation       = $op
            Kind            = $kind
            Name            = (Read-IcAdminCliPrincipal -Kind $kind)
            EntitlementName = (Read-IcCpaName -Prompt 'Global entitlement name')
        }
        Invoke-IcLmvUtil -ArgumentList @(Get-IcLmvUtilMemberArgument @p) -AuthArgument $AuthArgument `
                         -Target "$($p.Name) in $($p.EntitlementName)" | Out-Null
    }
}

function Invoke-IcLmvUtilHomeSite {
    <# Show, resolve, create and delete user and group home sites. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'lmvutil: home sites' -Lines @(
        ' 1  Show a user''s home sites                --showUserHomeSites'
        ' 2  Show a group''s home sites               --showGroupHomeSites'
        ' 3  Resolve a user''s effective home site    --resolveUserHomeSite'
        ' 4  Set a user''s home site                  --createUserHomeSite   [changes state]'
        ' 5  Set a group''s home site                 --createGroupHomeSite  [changes state]'
        ' 6  Remove a user''s home site               --deleteUserHomeSite   [changes state]'
        ' 7  Remove a group''s home site              --deleteGroupHomeSite  [changes state]'
    )
    $forms = @{
        '1' = @('show', 'User')
        '2' = @('show', 'Group')
        '3' = @('resolve', 'User')
        '4' = @('create', 'User')
        '5' = @('create', 'Group')
        '6' = @('delete', 'User')
        '7' = @('delete', 'Group')
    }
    if (-not $forms.ContainsKey($choice)) { return }
    $op   = $forms[$choice][0]
    $kind = $forms[$choice][1]

    Invoke-IcTask -Name "LmvUtil_homesite_$($op)_$kind" -Body {
        $p = @{ Operation = $op; Kind = $kind; Name = (Read-IcAdminCliPrincipal -Kind $kind) }
        if ($op -eq 'create') { $p.SiteName = Read-IcCpaName -Prompt 'Home site name' }
        if ($op -eq 'resolve') {
            $p.EntitlementName = Read-IcCpaName -Prompt 'Global entitlement name'
        } else {
            $p.EntitlementName = Read-IcCpaName -Prompt 'Global entitlement name, for a per-entitlement home site (Enter for the global home site)' -AllowEmpty
        }
        Invoke-IcLmvUtil -ArgumentList @(Get-IcLmvUtilHomeSiteArgument @p) -AuthArgument $AuthArgument -Target $p.Name | Out-Null
    }
}

function Invoke-IcLmvUtilListing {
    <# Pods, sites, global entitlements and user assignments. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'lmvutil: listings' -Lines @(
        ' 1  Pods in the federation                  --listPods'
        ' 2  Sites                                   --listSites'
        ' 3  Global desktop entitlements             --listGlobalEntitlements'
        ' 4  Global application entitlements         --listGlobalApplicationEntitlements'
        ' 5  Dedicated assignments (by user, entitlement, pod or site)  --listUserAssignments'
    )
    $ops = @{ '1' = 'pods'; '2' = 'sites'; '3' = 'globalEntitlements'; '4' = 'globalApplicationEntitlements'; '5' = 'userAssignments' }
    if (-not $ops.ContainsKey($choice)) { return }
    $op = $ops[$choice]

    Invoke-IcTask -Name "LmvUtil_list_$op" -Body {
        $p = @{ Operation = $op }
        if ($op -eq 'userAssignments') {
            switch (Read-IcAdminCliChoice -Prompt 'Filter by' -Allowed @('user', 'entitlement', 'pod', 'site') -Default 'user') {
                'user' { $p.UserName = Read-IcAdminCliPrincipal -Kind User }
                'entitlement' { $p.EntitlementName = Read-IcCpaName -Prompt 'Global entitlement name' }
                'pod' { $p.PodName = Read-IcCpaName -Prompt 'Pod name' }
                'site' { $p.SiteName = Read-IcCpaName -Prompt 'Site name' }
            }
        }
        Invoke-IcLmvUtil -ArgumentList @(Get-IcLmvUtilListArgument @p) -AuthArgument $AuthArgument | Out-Null
    }
}

function Invoke-IcLmvUtilCertificate {
    <# Replace the Global Data Layer certificate: create a pending one, then activate it. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'lmvutil: Global Data Layer certificate' -Lines @(
        ' 1  Create a pending certificate            --createPendingCertificate    [changes state]'
        ' 2  Activate the pending certificate        --activatePendingCertificate  [changes state]'
    )
    $ops = @{ '1' = 'createPending'; '2' = 'activatePending' }
    if (-not $ops.ContainsKey($choice)) { return }
    $op = $ops[$choice]

    Invoke-IcTask -Name "LmvUtil_certificate_$op" -Body {
        $impact = if ($op -eq 'activatePending') {
            'Wait until the pending certificate has replicated to every Connection Server in every pod before activating it.'
        } else {
            'Creates a new pending certificate; the current one stays in use until the pending one is activated.'
        }
        Invoke-IcLmvUtil -ArgumentList @(Get-IcLmvUtilCertificateArgument -Operation $op) -AuthArgument $AuthArgument `
                         -Target 'Global Data Layer certificate' -Impact $impact | Out-Null
    }
}

function Show-IcLmvUtilNotes {
    <# Authentication, safety and what the lmvutil menu does not offer. #>
    [CmdletBinding()] param()

    $lines = @(
        ''
        '  lmvutil notes'
        '  ------------------------------------------------------------------'
        '  * Sign-in is --authAs <user> --authDomain <domain> --authPassword "*".'
        '    lmvutil asks for the password; it never passes through this toolkit.'
        '    The account needs the Administrators role. K changes the account.'
        '  * Runs are attached to the console, so lmvutil output is not saved to'
        '    the results folder. The process log records the command and exit code.'
        '  * State changes ask for a typed phrase (UNJOIN, EJECT, UNINITIALIZE,'
        '    DELETE, ACTIVATE or YES) and are skipped under -DryRun.'
        '  * --join is not offered: it takes the other pod''s password on the'
        '    command line. Join pods in Horizon Console (Settings > Cloud Pod'
        '    Architecture > Join the federation).'
        '  * Less common entitlement options (tags, category folders, client'
        '    restrictions, backup entitlements, session distribution) are not in'
        '    the menu. Run "lmvutil --help" from the raw tool runner (13) for them.'
        '  * Pool associations must be run on a Connection Server in the pod that'
        '    owns the pool.'
        ''
    )
    foreach ($l in $lines) { Write-Host $l -ForegroundColor Gray }
}

#endregion

#region ---- PRIVATE\IcLogging.ps1 -------------------------------------------

<#
  Session, process, result and error logging, plus the task wrapper that
  tags, times and error-counts every unit of work.
#>

function Add-IcFileLine {
    <# Append one line to a log file, tolerating transient sharing violations. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Path,
        [Parameter(Mandatory)][AllowEmptyString()][string]$Line
    )
    if ([string]::IsNullOrEmpty($Path)) { return }
    for ($attempt = 0; $attempt -lt 4; $attempt++) {
        try {
            Add-Content -LiteralPath $Path -Value $Line -Encoding utf8 -ErrorAction Stop
            return
        } catch {
            Start-Sleep -Milliseconds (60 * ($attempt + 1))
        }
    }
    Write-Host "  [log write failed] $Line" -ForegroundColor DarkYellow
}

function Write-IcLog {
    <# Central logger: session log always, error log for WARN/ERROR, console unless suppressed. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][AllowEmptyString()][string]$Message,
        [ValidateSet('INFO','STEP','OK','WARN','ERROR','DEBUG','INPUT','TOOL')]
        [string]$Level = 'INFO',
        [string]$TaskName,
        [switch]$NoConsole
    )

    $tag = if ($PSBoundParameters.ContainsKey('TaskName') -and $TaskName) { $TaskName }
           elseif ($script:Ctx.TaskName)                                  { $script:Ctx.TaskName }
           else                                                           { 'session' }

    $line = '{0} [{1,-5}] [{2}] {3}' -f (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff'), $Level, $tag, $Message

    Add-IcFileLine -Path $script:Ctx.SessionLog -Line $line
    if ($Level -eq 'ERROR') {
        $script:Ctx.ErrorCount++
        Add-IcFileLine -Path $script:Ctx.ErrorLog -Line $line
    } elseif ($Level -eq 'WARN') {
        $script:Ctx.WarnCount++
        Add-IcFileLine -Path $script:Ctx.ErrorLog -Line $line
    }

    if ($NoConsole) { return }

    $color  = 'Gray'
    $prefix = '  [-] '
    switch ($Level) {
        'STEP'  { $color = 'Cyan';     $prefix = ''       }
        'OK'    { $color = 'Green';    $prefix = '  [+] ' }
        'WARN'  { $color = 'Yellow';   $prefix = '  [!] ' }
        'ERROR' { $color = 'Red';      $prefix = '  [x] ' }
        'DEBUG' { $color = 'DarkGray'; $prefix = '  ... ' }
        'TOOL'  { $color = 'DarkGray'; $prefix = '   |  ' }
        'INPUT' { $color = 'DarkCyan'; $prefix = '  >   ' }
    }
    Write-Host ($prefix + $Message) -ForegroundColor $color
}

function Write-IcResult {
    <# Record a structured result row: written to the results log now, exported at exit. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Item,
        [Parameter(Mandatory)][ValidateSet('Pass','Fail','Warn','Info','Skipped','Changed','DryRun')][string]$Status,
        [string]$Detail = '',
        [string]$TaskName,
        [hashtable]$Data
    )

    $tag = if ($PSBoundParameters.ContainsKey('TaskName') -and $TaskName) { $TaskName }
           elseif ($script:Ctx.TaskName)                                  { $script:Ctx.TaskName }
           else                                                           { 'session' }

    $row = [ordered]@{
        Time   = (Get-Date).ToString('s')
        Task   = $tag
        Item   = $Item
        Status = $Status
        Detail = $Detail
    }
    if ($Data) { foreach ($k in $Data.Keys) { $row[$k] = $Data[$k] } }

    $obj = [pscustomobject]$row
    $script:Ctx.Results.Add($obj)
    Add-IcFileLine -Path $script:Ctx.ResultLog -Line ('{0,-9} {1,-20} {2,-44} {3}' -f $Status, $tag, $Item, $Detail)
    return $obj
}

function New-IcProcessLogPath {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Label)
    $script:Ctx.LogSeq++
    $safe = ($Label -replace '[^\w\.\-]', '_')
    Join-Path $script:Ctx.Dirs.Process ('{0}_{1:d3}_{2}.log' -f $script:Ctx.Stamp, $script:Ctx.LogSeq, $safe)
}

function Initialize-IcLogging {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Root)

    $dirs = [ordered]@{
        Root     = $Root
        Sessions = Join-Path $Root 'Sessions'
        Process  = Join-Path $Root 'Process'
        Results  = Join-Path $Root 'Results'
        Errors   = Join-Path $Root 'Errors'
        Exports  = Join-Path $Root 'Exports'
        Archive  = Join-Path $Root 'Archive'
    }

    foreach ($d in $dirs.Values) {
        if (-not (Test-Path -LiteralPath $d)) {
            New-Item -ItemType Directory -Path $d -Force -ErrorAction Stop | Out-Null
        }
    }

    # Prove writability before anything else relies on it.
    $probe = Join-Path $Root ('.write-probe-{0}' -f $PID)
    try {
        Set-Content -LiteralPath $probe -Value 'ok' -Encoding utf8 -ErrorAction Stop
        Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
    } catch {
        throw "Log folder '$Root' is not writable: $($_.Exception.Message)"
    }

    $script:Ctx.LogRoot    = $Root
    $script:Ctx.Dirs       = $dirs
    $script:Ctx.SessionLog = Join-Path $dirs.Sessions ('session_{0}_{1}.log' -f $script:Ctx.Stamp, $env:COMPUTERNAME)
    $script:Ctx.ErrorLog   = Join-Path $dirs.Errors   ('errors_{0}_{1}.log'  -f $script:Ctx.Stamp, $env:COMPUTERNAME)
    $script:Ctx.ResultLog  = Join-Path $dirs.Results  ('results_{0}_{1}.log' -f $script:Ctx.Stamp, $env:COMPUTERNAME)
    $script:Ctx.ConfigPath = Join-Path $Root 'config.json'

    $header = @(
        ('=' * 100)
        'Omnissa Horizon maintenance session'
        "  Script        : $script:ScriptName v$script:ScriptVersion"
        "  Script folder : $script:ScriptRoot"
        "  Started       : $($script:Ctx.StartTime.ToString('u'))"
        "  Host          : $env:COMPUTERNAME   User: $env:USERDOMAIN\$env:USERNAME   PID: $PID"
        "  PowerShell    : $($PSVersionTable.PSVersion) ($($PSVersionTable.PSEdition))"
        "  OS            : $([System.Environment]::OSVersion.VersionString)"
        "  Dry run       : $($script:Ctx.DryRun)"
        ('=' * 100)
    )
    foreach ($h in $header) { Add-IcFileLine -Path $script:Ctx.SessionLog -Line $h }
    Add-IcFileLine -Path $script:Ctx.ResultLog -Line ('{0,-9} {1,-20} {2,-44} {3}' -f 'STATUS','TASK','ITEM','DETAIL')
    Add-IcFileLine -Path $script:Ctx.ResultLog -Line ('{0,-9} {1,-20} {2,-44} {3}' -f ('-'*9),('-'*20),('-'*44),('-'*40))
}

function Invoke-IcTask {
    <# Run a task body with task tagging, timing and a catch-all error handler. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][scriptblock]$Body
    )

    $previous = $script:Ctx.TaskName
    $script:Ctx.TaskName = $Name
    $errorsBefore = $script:Ctx.ErrorCount
    $sw = [System.Diagnostics.Stopwatch]::StartNew()

    Write-Host ''
    Write-IcLog ('--- ' + $Name + ' ' + ('-' * [math]::Max(4, 70 - $Name.Length))) -Level STEP

    try {
        & $Body
    } catch {
        Write-IcLog "Unhandled error: $($_.Exception.GetType().Name): $($_.Exception.Message)" -Level ERROR
        if ($_.InvocationInfo) {
            Write-IcLog ('  at ' + ($_.InvocationInfo.PositionMessage -replace "`r?`n", ' | ')) -Level ERROR -NoConsole
        }
        if ($_.ScriptStackTrace) {
            Write-IcLog ('  stack: ' + ($_.ScriptStackTrace -replace "`r?`n", ' | ')) -Level ERROR -NoConsole
        }
        Write-IcResult -Item $Name -Status Fail -Detail $_.Exception.Message | Out-Null
    } finally {
        $sw.Stop()
        Write-IcLog ('Task finished in {0:n1}s ({1} new error(s))' -f $sw.Elapsed.TotalSeconds, ($script:Ctx.ErrorCount - $errorsBefore)) -Level DEBUG
        $script:Ctx.TaskName = $previous
    }
}

#endregion

#region ---- PRIVATE\IcPaeVm.ps1 ---------------------------------------------

<#
  Orphaned machine records (pae-VM objects in ADAM): read, cross-reference
  against Horizon and vCenter, report, and remove after a backup.

  Based on Remove-HorizonOrphanPaeVM.ps1, with these changes:
    * Horizon paging follows HAS_MORE_RECORDS and falls back across API
      versions (Invoke-IcApiGet), instead of stopping on a short page.
    * The partition is found at run time: the naming context that holds
      OU=Servers and OU=Server Groups (IcAdamSchema.ps1), so both
      DC=vdi,DC=vmware,DC=int and DC=vdi,DC=horizon,DC=internal work.
    * The live schema is checked first: no pae-VM class means no scan; any
      other class or attribute missing means a report only.
    * LDAP rows are read with PropertiesToLoad; no DirectoryEntry is bound
      per result. pae-MemberDN is read in ranges when a pool is large.
    * Any number of vCenters can be added to one scan.
    * A scan whose Horizon or vCenter half failed or came back empty, or
      whose full visibility the operator did not confirm, is untrusted, and
      removal refuses to run from it.
    * A record created inside the OrphanAgeDays grace period (whenCreated is
      UTC) is never an orphan (it may still be provisioning).
    * Removal needs a fresh report, provisioning confirmed disabled on the
      affected pools, a typed phrase and a vdmexport backup that succeeded.
      It deletes one leaf pae-VM at a time and changes nothing else in ADAM.
      Dry-run and unattended runs never delete.
#>

function Get-IcShortName {
    <# First DNS label, lower-cased: 'VDI-001.corp.local' -> 'vdi-001'. #>
    [OutputType([string])]
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return '' }
    return ($Name.Trim() -split '\.')[0].ToLowerInvariant()
}

function Get-IcLdapFirstValue {
    <#
      First value of an attribute from a DirectorySearcher result's Properties,
      or from a plain hashtable (tests). '' when absent.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Properties,
        [Parameter(Mandatory)][string]$Name
    )

    if (-not $Properties.Contains($Name)) { return '' }
    $value = $Properties[$Name]
    if ($null -eq $value) { return '' }
    if ($value -is [string] -or $value -is [datetime]) { return $value }
    $first = @($value) | Select-Object -First 1
    if ($null -eq $first) { return '' }
    return $first
}

function ConvertTo-IcPaeVmRow {
    <# One pae-VM search result -> a flat row. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Properties)

    # whenCreated is a GeneralizedTime (UTC). DirectorySearcher hands it back
    # with Kind Unspecified; mark it UTC so it is compared with a UTC cutoff.
    $created = Get-IcLdapFirstValue $Properties 'whencreated'
    [pscustomobject]@{
        DN           = [string](Get-IcLdapFirstValue $Properties 'distinguishedname')
        CN           = [string](Get-IcLdapFirstValue $Properties 'cn')
        DisplayName  = [string](Get-IcLdapFirstValue $Properties 'pae-displayname')
        IpHostNumber = [string](Get-IcLdapFirstValue $Properties 'iphostnumber')
        MOID         = [string](Get-IcLdapFirstValue $Properties 'pae-moid')
        VmPath       = [string](Get-IcLdapFirstValue $Properties 'pae-vmpath')
        WhenCreated  = if ($created -is [datetime]) { [datetime]::SpecifyKind($created, [System.DateTimeKind]::Utc) } else { $null }
    }
}

function Get-IcPaeVmCandidateName {
    <#
      The short names a record can be matched on: display name, ipHostNumber,
      VM path leaf. An ipHostNumber that parses as an IP address is not a
      name and is skipped, so an address alone never makes a record "named".
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Row)

    $leaf = ''
    if ($Row.VmPath) { $leaf = @($Row.VmPath -split '[/\\]' | Where-Object { $_ })[-1] }

    $hostNumber = ([string]$Row.IpHostNumber).Trim()
    $address = $null
    if ($hostNumber -and [System.Net.IPAddress]::TryParse($hostNumber, [ref]$address)) { $hostNumber = '' }

    $names = foreach ($n in @($Row.DisplayName, $hostNumber, $leaf)) {
        $s = Get-IcShortName $n
        if ($s) { $s }
    }
    return [string[]]@($names | Select-Object -Unique)
}

function Read-IcPaeVmEntry {
    <#
      Every pae-VM directly under OU=Servers of the Horizon naming context.
      Returns the rows, or $null when ADAM could not be read (which is not
      the same thing as "there are none").
    #>
    [CmdletBinding()]
    param(
        [string]$Server = 'localhost:389',
        [string]$NamingContext
    )

    $vdi = if ($NamingContext) { $NamingContext } else { Resolve-IcHorizonNamingContext -Server $Server }
    if (-not $vdi) {
        Write-IcLog "Cannot find the Horizon partition on $Server. Run this on a Connection Server, elevated." -Level ERROR
        return $null
    }

    $base = "OU=Servers,$vdi"
    Write-IcLog "Reading pae-VM objects from LDAP://$Server/$base ..." -Level INFO
    $entry = $null; $searcher = $null; $results = $null
    try {
        $entry    = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$base")
        $searcher = New-Object System.DirectoryServices.DirectorySearcher($entry)
        $searcher.Filter      = '(objectClass=pae-VM)'
        $searcher.SearchScope = [System.DirectoryServices.SearchScope]::OneLevel
        $searcher.PageSize    = 1000
        $searcher.SizeLimit   = 0
        foreach ($p in 'distinguishedname', 'cn', 'pae-displayname', 'iphostnumber', 'pae-moid', 'pae-vmpath', 'whencreated') {
            $searcher.PropertiesToLoad.Add($p) | Out-Null
        }

        $rows = [System.Collections.Generic.List[object]]::new()
        $results = $searcher.FindAll()
        foreach ($r in $results) { $rows.Add((ConvertTo-IcPaeVmRow -Properties $r.Properties)) }
        Write-IcLog "$($rows.Count) pae-VM object(s) found." -Level OK
        return , $rows.ToArray()
    } catch {
        Write-IcLog "LDAP read of $base failed: $($_.Exception.Message)" -Level ERROR
        return $null
    } finally {
        if ($null -ne $results) { $results.Dispose() }
        if ($searcher) { $searcher.Dispose() }
        if ($entry)    { $entry.Dispose() }
    }
}

function Get-IcPaeVmHorizonInventory {
    <#
      Machines and RDS hosts known to Horizon. Ok is false when login failed,
      when either query logged a failure, or when both came back empty.
    #>
    [CmdletBinding()]
    param()

    $result = @{ Ok = $false; Items = @(); Machines = 0; RdsServers = 0; Server = '' }
    if (-not (Connect-IcHorizonApi)) { return $result }

    try {
        $result.Server = $script:Ctx.Api.Server
        $warnBefore = $script:Ctx.WarnCount
        $machines = @(Invoke-IcApiGet -PathTemplate 'inventory/{v}/machines')
        $rds      = @(Invoke-IcApiGet -PathTemplate 'inventory/{v}/rds-servers')
        $result.Machines   = $machines.Count
        $result.RdsServers = $rds.Count
        $result.Items      = @($machines + $rds)
        Write-IcLog "Horizon reports $($machines.Count) machine(s) and $($rds.Count) RDS host(s)." -Level INFO

        if ($script:Ctx.WarnCount -gt $warnBefore) {
            Write-IcLog 'A Horizon inventory query failed (see the warnings above); this scan cannot be used to delete.' -Level ERROR
        } elseif ($result.Items.Count -eq 0) {
            Write-IcLog 'Horizon returned no machines and no RDS hosts. That usually means missing permissions, not an empty pod.' -Level ERROR
        } else {
            $result.Ok = $true
        }
    } catch {
        Write-IcLog "Horizon inventory failed: $($_.Exception.Message)" -Level ERROR
    } finally {
        Disconnect-IcHorizonApi
    }
    return $result
}

function Get-IcPaeVmVCenterInventory {
    <#
      VMs from one or more vCenters. Ok is false if no vCenter was queried,
      any connection or Get-VM failed, or a vCenter returned no VMs.
    #>
    [CmdletBinding()]
    param()

    $result = @{ Ok = $false; Vms = @(); VCenters = @() }
    $vms    = [System.Collections.Generic.List[object]]::new()
    $failed = $false

    do {
        $vi = Connect-IcParentVmVCenter -Purpose 'pae-VM scan: vCenter'
        if (-not $vi) {
            $failed = $true
        } else {
            try {
                Write-IcLog "Enumerating VMs in $($vi.Name) ..." -Level INFO
                $found = @(Get-VM -Server $vi -ErrorAction Stop)
                Write-IcLog "$($found.Count) VM(s) in $($vi.Name)." -Level INFO
                if ($found.Count -eq 0) {
                    Write-IcLog "$($vi.Name) returned no VMs - check the account's vCenter permissions." -Level ERROR
                    $failed = $true
                }
                # Copy the three values the index needs while still connected;
                # the PowerCLI objects are not touched after the disconnect.
                foreach ($vm in $found) {
                    $vms.Add([pscustomobject]@{
                        Name          = [string]$vm.Name
                        Guest         = [pscustomobject]@{ HostName = [string]$vm.Guest.HostName }
                        ExtensionData = [pscustomobject]@{ MoRef = [pscustomobject]@{ Value = [string]$vm.ExtensionData.MoRef.Value } }
                    })
                }
                $result.VCenters += [string]$vi.Name
            } catch {
                Write-IcLog "Get-VM on $($vi.Name) failed: $($_.Exception.Message)" -Level ERROR
                $failed = $true
            } finally {
                Disconnect-IcParentVmVCenter -Server $vi
            }
        }
    } while (Read-IcYesNo -Prompt 'Add another vCenter that hosts machines for this pod?' -Default $false)

    $result.Vms = $vms.ToArray()
    $result.Ok  = (-not $failed) -and $result.VCenters.Count -gt 0
    return $result
}

function New-IcPaeVmIndex {
    <#
      Lookup sets for the comparison. Horizon items need id/name/dns_name;
      vCenter VMs need Name, Guest.HostName and ExtensionData.MoRef.Value.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [object[]]$HorizonItem = @(),
        [object[]]$VCenterVm = @()
    )

    $cmp = [System.StringComparer]::OrdinalIgnoreCase
    $index = @{
        HvIds   = [System.Collections.Generic.HashSet[string]]::new($cmp)
        HvNames = [System.Collections.Generic.HashSet[string]]::new($cmp)
        VcNames = [System.Collections.Generic.HashSet[string]]::new($cmp)
        VcMoids = [System.Collections.Generic.HashSet[string]]::new($cmp)
    }

    foreach ($m in $HorizonItem) {
        $id = [string](Get-IcProp $m @('id'))
        if ($id) { [void]$index.HvIds.Add($id) }
        foreach ($n in @((Get-IcProp $m @('name')), (Get-IcProp $m @('dns_name')))) {
            $s = Get-IcShortName ([string]$n)
            if ($s) { [void]$index.HvNames.Add($s) }
        }
    }

    foreach ($vm in $VCenterVm) {
        $s = Get-IcShortName ([string]$vm.Name)
        if ($s) { [void]$index.VcNames.Add($s) }
        $h = $null; try { $h = $vm.Guest.HostName } catch { $h = $null }
        $s = Get-IcShortName ([string]$h)
        if ($s) { [void]$index.VcNames.Add($s) }
        $moid = $null; try { $moid = $vm.ExtensionData.MoRef.Value } catch { $moid = $null }
        # MoRef IDs repeat across vCenters. A collision can only make a record
        # look present, never absent, so it errs on the side of keeping it.
        if ($moid) { [void]$index.VcMoids.Add([string]$moid) }
    }
    return $index
}

function Test-IcPaeVmOrphan {
    <#
      Classify one row. Orphan only when it has at least one name, is in
      neither Horizon nor vCenter, and is older than the grace period.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Row,
        [Parameter(Mandatory)][hashtable]$Index,
        [datetime]$Cutoff = [datetime]::MaxValue
    )

    $names = @(Get-IcPaeVmCandidateName -Row $Row)
    $inHorizon = ($Row.CN -and $Index.HvIds.Contains([string]$Row.CN)) -or
                 [bool](@($names | Where-Object { $Index.HvNames.Contains($_) }).Count)
    $inVCenter = ($Row.MOID -and $Index.VcMoids.Contains([string]$Row.MOID)) -or
                 [bool](@($names | Where-Object { $Index.VcNames.Contains($_) }).Count)
    $noName = $names.Count -eq 0
    $young  = $Row.WhenCreated -is [datetime] -and $Row.WhenCreated -gt $Cutoff

    $verdict = if ($noName)        { 'no display name, host name or VM path - review by hand, never removed here' }
               elseif ($inHorizon) { 'known to Horizon' }
               elseif ($inVCenter) { 'VM exists in vCenter but not in Horizon - use horizondbchk (menu 10)' }
               elseif ($young)     { 'created inside the grace period - may still be provisioning' }
               else                { 'ORPHAN - in neither Horizon nor vCenter' }

    [pscustomobject]@{
        DisplayName  = $Row.DisplayName
        IpHostNumber = $Row.IpHostNumber
        MOID         = $Row.MOID
        VmPath       = $Row.VmPath
        WhenCreated  = if ($Row.WhenCreated) { ([datetime]$Row.WhenCreated).ToString('s') + 'Z' } else { '' }
        InHorizon    = [bool]$inHorizon
        InVCenter    = [bool]$inVCenter
        NoName       = $noName
        Orphan       = (-not $noName) -and (-not $inHorizon) -and (-not $inVCenter) -and (-not $young)
        Verdict      = $verdict
        CN           = $Row.CN
        DN           = $Row.DN
    }
}

function ConvertFrom-IcIndexSelection {
    <#
      '1,3,5-7' -> 1,3,5,6,7 (1-based, sorted, unique); 'A' or 'ALL' -> 1..Max.
      Returns $null for anything malformed or out of range.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Text,
        [Parameter(Mandatory)][int]$Max
    )

    if ([string]::IsNullOrWhiteSpace($Text) -or $Max -lt 1) { return $null }
    if ($Text.Trim() -match '^(?i)(a|all)$') { return [int[]](1..$Max) }

    $picked = [System.Collections.Generic.SortedSet[int]]::new()
    foreach ($part in ($Text -split ',')) {
        # At most 9 digits, so the [int] casts below cannot overflow and throw.
        $p = $part.Trim()
        if ($p -match '^(\d{1,9})$') {
            $a = [int]$Matches[1]; $b = $a
        } elseif ($p -match '^(\d{1,9})\s*-\s*(\d{1,9})$') {
            $a = [int]$Matches[1]; $b = [int]$Matches[2]
        } else {
            return $null
        }
        if ($a -lt 1 -or $b -gt $Max -or $a -gt $b) { return $null }
        foreach ($i in $a..$b) { [void]$picked.Add($i) }
    }
    return [int[]]@($picked)
}

function Select-IcPaeVmNumbered {
    <#
      Typed selection -> the rows whose No matches, in No order. 'A' or 'ALL'
      takes every row given. $null when the text is malformed or names a
      number that is not among the rows (for example one already removed).
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Text,
        [object[]]$Row = @()
    )

    if ([string]::IsNullOrWhiteSpace($Text) -or $Row.Count -eq 0) { return $null }
    if ($Text.Trim() -match '^(?i)(a|all)$') { return , @($Row) }

    $byNo = @{}
    foreach ($r in $Row) {
        $n = 0
        if ([int]::TryParse([string]$r.No, [ref]$n) -and $n -gt 0) { $byNo[$n] = $r }
    }
    if ($byNo.Count -eq 0) { return $null }

    $max = ($byNo.Keys | Measure-Object -Maximum).Maximum
    $picked = ConvertFrom-IcIndexSelection -Text $Text -Max ([int]$max)
    if ($null -eq $picked) { return $null }

    $out = [System.Collections.Generic.List[object]]::new()
    foreach ($n in $picked) {
        if (-not $byNo.ContainsKey($n)) { return $null }
        $out.Add($byNo[$n])
    }
    return , $out.ToArray()
}

function Backup-IcAdamBeforeChange {
    <#
      vdmexport to Exports\, returning $true only when the file exists and is
      at least 1 KB. The caller must not change ADAM on $false.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param([string]$Reason = 'pre-change')

    if (-not $script:Ctx.Tools.ContainsKey('vdmexport.exe')) {
        Write-IcLog 'vdmexport.exe not found - refusing to change ADAM without a backup.' -Level ERROR
        Write-IcResult -Item "ADAM backup ($Reason)" -Status Fail -Detail 'vdmexport.exe missing' | Out-Null
        return $false
    }

    $file = Join-Path $script:Ctx.Dirs.Exports ('adam-backup_{0}_{1}_{2}.ldf' -f $env:COMPUTERNAME, $Reason, (Get-Date).ToString('yyyyMMdd-HHmmss'))
    Write-IcLog "Backing up ADAM to $file" -Level INFO
    $res = Invoke-IcTool -Label "vdmexport_$Reason" -FilePath $script:Ctx.Tools['vdmexport.exe'] -ArgumentList @('-f', $file)

    if ($res.Succeeded -and (Test-Path -LiteralPath $file) -and (Get-Item -LiteralPath $file).Length -ge 1KB) {
        $kb = [math]::Round((Get-Item -LiteralPath $file).Length / 1KB, 1)
        Write-IcLog "ADAM backup written ($kb KB). It is encrypted with the data recovery password." -Level OK
        Write-IcLog "Restore is a full LDAP restore (see RUNNING.md): vdmimport -d -p <data recovery password> -f `"$file`" > decrypted.LDF, then vdmimport -f decrypted.LDF" -Level INFO
        Write-IcResult -Item "ADAM backup ($Reason)" -Status Pass -Detail "$file ($kb KB)" | Out-Null
        return $true
    }

    Write-IcLog "ADAM backup failed or is too small (exit $($res.ExitCode)); see $($res.LogPath)." -Level ERROR
    Write-IcResult -Item "ADAM backup ($Reason)" -Status Fail -Detail "exit $($res.ExitCode); log $($res.LogPath)" | Out-Null
    return $false
}

function Remove-IcPaeVmEntry {
    <#
      Delete one pae-VM leaf by DN. Refuses a DN not directly under
      OU=Servers, an object that is not pae-VM, and an object with children
      (no tree delete). Throws on any failure.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$DistinguishedName,
        [string]$Server = 'localhost:389'
    )

    if ($DistinguishedName -notmatch '^CN=[^,]+,OU=Servers,') {
        throw "Refusing to delete '$DistinguishedName': not a direct child of OU=Servers."
    }
    $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$DistinguishedName")
    $parent = $null
    try {
        if (@($entry.Properties['objectClass']) -notcontains 'pae-VM') {
            throw "Refusing to delete '$DistinguishedName': it is not a pae-VM object."
        }
        $hasChild = $false
        foreach ($child in $entry.Children) {
            $hasChild = $true
            $child.Dispose()
            break
        }
        if ($hasChild) {
            throw "Refusing to delete '$DistinguishedName': it has child objects."
        }
        $parent = $entry.Parent
        $parent.Children.Remove($entry)
    } finally {
        if ($parent) { $parent.Dispose() }
        $entry.Dispose()
    }
}

function Get-IcPaeVmRdnValue {
    <# 'CN=abc,OU=Servers,DC=...' -> 'abc'; '' for anything else. #>
    [OutputType([string])]
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string]$DistinguishedName)

    if ($DistinguishedName -match '^\s*CN=([^,]+),\s*OU=Servers,') { return $Matches[1].Trim().ToLowerInvariant() }
    return ''
}

function ConvertTo-IcPaeVmPoolMap {
    <#
      Pools (Id, Name, DN, Members = pae-MemberDN values) -> lookup by the
      member's CN. A machine listed in two pools keeps the first one.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param([object[]]$Pool = @())

    $map = @{ Pools = @(); ByCn = @{} }
    $list = [System.Collections.Generic.List[object]]::new()
    foreach ($p in $Pool) {
        $name = if ($p.Name) { [string]$p.Name } else { [string]$p.Id }
        $entry = [pscustomobject]@{ Id = [string]$p.Id; Name = $name; DN = [string]$p.DN }
        $list.Add($entry)
        foreach ($m in @($p.Members)) {
            $cn = Get-IcPaeVmRdnValue ([string]$m)
            if ($cn -and -not $map.ByCn.ContainsKey($cn)) { $map.ByCn[$cn] = $entry }
        }
    }
    $map.Pools = @($list | Sort-Object Name)
    return $map
}

function Read-IcPaeVmPool {
    <#
      Pools under OU=Server Groups with every pae-MemberDN value (read in
      ranges when the server splits them), as a pool map. $null when ADAM
      could not be read.
    #>
    [CmdletBinding()]
    param(
        [string]$Server = 'localhost:389',
        [string]$NamingContext
    )

    $vdi = if ($NamingContext) { $NamingContext } else { Resolve-IcHorizonNamingContext -Server $Server }
    if (-not $vdi) { return $null }

    $base = "OU=Server Groups,$vdi"
    $entry = $null; $searcher = $null; $results = $null
    try {
        $entry    = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$Server/$base")
        $searcher = New-Object System.DirectoryServices.DirectorySearcher($entry)
        $searcher.Filter      = '(objectClass=pae-ServerPool)'
        $searcher.SearchScope = [System.DirectoryServices.SearchScope]::OneLevel
        $searcher.PageSize    = 1000
        foreach ($p in 'distinguishedname', 'cn', 'pae-displayname', 'pae-memberdn') {
            $searcher.PropertiesToLoad.Add($p) | Out-Null
        }
        $results = $searcher.FindAll()
        $pools = foreach ($r in $results) {
            $dn = [string](Get-IcLdapFirstValue $r.Properties 'distinguishedname')
            [pscustomobject]@{
                Id      = [string](Get-IcLdapFirstValue $r.Properties 'cn')
                Name    = [string](Get-IcLdapFirstValue $r.Properties 'pae-displayname')
                DN      = $dn
                Members = (Get-IcPaeVmPoolMemberValue -Properties $r.Properties -Server $Server -DistinguishedName $dn)
            }
        }
        $map = ConvertTo-IcPaeVmPoolMap -Pool @($pools)
        Write-IcLog "$(@($map.Pools).Count) pool(s) found in $base." -Level INFO
        return $map
    } catch {
        Write-IcLog "LDAP read of $base failed: $($_.Exception.Message)" -Level ERROR
        return $null
    } finally {
        if ($null -ne $results) { $results.Dispose() }
        if ($searcher) { $searcher.Dispose() }
        if ($entry)    { $entry.Dispose() }
    }
}

function ConvertFrom-IcPaeVmPoolSelection {
    <#
      Pool menu answer -> @{ All; Indexes; Unassigned }, or $null if invalid.
      '' or 'A' = all; 'N' = not in any pool; numbers and ranges; e.g. '2,5-6,N'.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Text,
        [int]$Max = 0
    )

    if ([string]::IsNullOrWhiteSpace($Text) -or $Text.Trim() -match '^(?i)(a|all)$') {
        return @{ All = $true; Indexes = @(); Unassigned = $false }
    }
    $parts = @($Text -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $unassigned = [bool](@($parts | Where-Object { $_ -match '^(?i)n$' }).Count)
    $numbers = @($parts | Where-Object { $_ -notmatch '^(?i)n$' })

    $indexes = @()
    if ($numbers.Count) {
        if ($Max -lt 1) { return $null }
        $indexes = ConvertFrom-IcIndexSelection -Text ($numbers -join ',') -Max $Max
        if ($null -eq $indexes -or @($numbers | Where-Object { $_ -match '^(?i)(a|all)$' }).Count) { return $null }
    }
    if (-not $unassigned -and @($indexes).Count -eq 0) { return $null }
    return @{ All = $false; Indexes = @($indexes); Unassigned = $unassigned }
}

function Select-IcPaeVmPoolScope {
    <#
      Menu of pools (with how many pae-VM records each has); Enter = all.
      Returns @{ All; PoolIds (HashSet); Unassigned; Label }.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][hashtable]$PoolMap,
        [object[]]$Row = @()
    )

    $all = @{ All = $true; PoolIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase); Unassigned = $false; Label = 'all pools' }

    $counts = @{}; $unassignedCount = 0
    foreach ($r in $Row) {
        $p = $PoolMap.ByCn[(Get-IcPaeVmRdnValue $r.DN)]
        if ($p) { $counts[$p.Id] = 1 + [int]$counts[$p.Id] } else { $unassignedCount++ }
    }
    $pools = @($PoolMap.Pools)

    if (-not (Test-IcInteractive)) {
        Write-IcLog 'Non-interactive: scanning all pools.' -Level INFO
        return $all
    }

    Write-Host ''
    Write-Host '  Which pool?' -ForegroundColor White
    Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
    Write-Host '     A  All pools (default)'
    $i = 0
    foreach ($p in $pools) {
        $i++
        $idText = if ($p.Id -ne $p.Name) { "($($p.Id))" } else { '' }
        Write-Host ('  {0,4}  {1,-36} {2,-28} {3,5} record(s)' -f $i, $p.Name, $idText, [int]$counts[$p.Id])
    }
    Write-Host ('     N  {0,-65} {1,5} record(s)' -f 'Not in any pool (no pool lists it)', $unassignedCount)
    Write-Host ''

    $max = $pools.Count
    $answer = Read-IcLine -Prompt 'Pool (Enter = all; a number, several like 1,3, or N)' -AllowEmpty `
                          -Validate { param($t) $null -ne (ConvertFrom-IcPaeVmPoolSelection -Text $t -Max $max) } `
                          -ValidateHelp "Use A, N, or numbers between 1 and $max."
    $sel = ConvertFrom-IcPaeVmPoolSelection -Text $answer -Max $max
    if ($null -eq $sel -or $sel.All) {
        Write-IcLog 'Scope: all pools.' -Level INFO
        return $all
    }

    $scope = @{ All = $false; PoolIds = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase); Unassigned = $sel.Unassigned; Label = '' }
    $names = foreach ($n in $sel.Indexes) { $p = $pools[$n - 1]; [void]$scope.PoolIds.Add($p.Id); $p.Name }
    if ($sel.Unassigned) { $names = @($names) + 'not in any pool' }
    $scope.Label = @($names) -join ', '
    Write-IcLog "Scope: $($scope.Label)" -Level INFO
    return $scope
}

function Test-IcPaeVmInScope {
    <# Is a record with this pool id (or '' for none) inside the chosen scope? #>
    [OutputType([bool])]
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$PoolId,
        [Parameter(Mandatory)][hashtable]$Scope
    )

    if ($Scope.All) { return $true }
    if (-not $PoolId) { return [bool]$Scope.Unassigned }
    return $Scope.PoolIds.Contains($PoolId)
}

function Show-IcPaeVmNotes {
    [CmdletBinding()] param()

    $lines = @(
        'What this does'
        '  Finds the Horizon partition at run time: the naming context that holds'
        '  OU=Servers and OU=Server Groups (DC=vdi,DC=vmware,DC=int, or'
        '  DC=vdi,DC=horizon,DC=internal from 2503). Checks the schema has pae-VM,'
        '  pae-ServerPool and every attribute read. Then compares every pae-VM'
        '  record in OU=Servers with the Horizon REST inventory (machines and RDS'
        '  hosts) and with vCenter. A record is an orphan only when it has a name,'
        '  is in neither, and is older than OrphanAgeDays (Settings, UTC).'
        ''
        'Before you remove anything'
        '  1. Try the supported route first: menu 10, horizondbchk --scanMachines,'
        '     then --removeMachine (KB 2118050). The published manual pae-VM'
        '     cleanup was written for Composer linked clones.'
        '  2. The Horizon account needs MACHINE_VIEW on every pool''s access group,'
        '     MACHINE_VIEW or POOL_VIEW on every farm''s access group, and'
        '     GLOBAL_CONFIG_VIEW if there are unmanaged machines. The vCenter'
        '     accounts must see every VM. A scoped account hides machines, and'
        '     hidden machines look like orphans. The scan asks you to confirm.'
        '  3. Add every vCenter that hosts machines for this pod to the scan.'
        '  4. Disable provisioning on the affected pools. Removal asks.'
        '  5. Read the CSV. Removal only works from a trusted scan made in this'
        '     session in the last 60 minutes.'
        ''
        'Choosing a pool'
        '  After ADAM is read, the scan lists the pools. Enter scans all of them;'
        '  pick numbers (1,3) for some, or N for records not in any pool. Horizon'
        '  and vCenter are still checked in full, so a machine that moved pools'
        '  is not mistaken for an orphan. Removal offers only the scanned scope.'
        ''
        'What removal does'
        '  Pick records by the No column -> confirm provisioning is disabled ->'
        '  type DELETE -> vdmexport backup (aborts if it fails) -> delete one'
        '  record at a time. Only a pae-VM with no child objects is deleted;'
        '  nothing else in ADAM is changed. Each step is logged and recorded.'
        '  Dry-run and -Task runs never delete.'
        ''
        'Afterwards'
        '  Re-enable provisioning, run horizondbchk --scanMachines (menu 10), and'
        '  remove computer accounts for the deleted machines that are still in'
        '  Active Directory.'
        ''
        'Undoing a removal'
        '  The vdmexport file is encrypted with the data recovery password.'
        '  Restoring it is a full LDAP restore, not a per-record undo: decrypt with'
        '  vdmimport -d -p <data recovery password> -f <file> > decrypted.LDF, then'
        '  vdmimport -f decrypted.LDF, inside the Omnissa restore procedure'
        '  (uninstall the Connection Servers, install one, stop its service,'
        '  import, reinstall). See RUNNING.md.'
        ''
        'Records with no name, and records whose VM still exists in vCenter, are'
        'never offered for removal.'
    )
    Write-Host ''
    foreach ($l in $lines) { Write-Host "  $l" }
}

function Show-IcPaeVmReport {
    <# Print the last scan's summary and its orphans, numbered as in the CSV's No column. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Report)

    $rows    = @($Report.Rows)
    $orphans = @($rows | Where-Object { $_.Orphan })
    $noName  = @($rows | Where-Object { $_.NoName })

    Write-Host ''
    Write-IcLog ("Scan {0}: {1} record(s), {2} orphan(s), {3} with no name. Trusted: {4}" -f
        $Report.Created.ToString('HH:mm:ss'), $rows.Count, $orphans.Count, $noName.Count, $Report.Trusted) -Level INFO
    $scopeLabel = if ($Report.Scope) { $Report.Scope } else { 'all pools' }
    Write-IcLog "  Scope: $scopeLabel" -Level INFO
    if ($Report.NamingContext) { Write-IcLog "  Partition: $($Report.NamingContext) on $($Report.LdapServer)" -Level INFO }
    Write-IcLog "  Horizon $($Report.HorizonServer): $($Report.HorizonCount) item(s); vCenter $($Report.VCenters -join ', '): $($Report.VCenterCount) VM(s)" -Level INFO
    if (-not $Report.Trusted) { Write-IcLog "  Not trusted: $($Report.Reason)" -Level WARN }

    if ($orphans.Count) {
        Write-IcLog ('  {0,4}  {1,-30} {2,-30} {3,-24} {4}' -f 'No', 'Display name', 'ipHostNumber', 'Pool', 'Created (UTC)') -Level INFO
    }
    foreach ($o in ($orphans | Select-Object -First 50)) {
        $no   = if ($o.PSObject.Properties['No']) { $o.No } else { '' }
        $ip   = if ($o.PSObject.Properties['IpHostNumber']) { $o.IpHostNumber } else { '' }
        $pool = if ($o.PSObject.Properties['Pool'] -and $o.Pool) { $o.Pool } else { '-' }
        Write-IcLog ('  {0,4}  {1,-30} {2,-30} {3,-24} {4}' -f $no, $o.DisplayName, $ip, $pool, $o.WhenCreated) -Level INFO
    }
    if ($orphans.Count -gt 50) { Write-IcLog "  ... and $($orphans.Count - 50) more (see the No column in the CSV)" -Level INFO }
    if ($noName.Count) { Write-IcLog "$($noName.Count) record(s) have no name and were not marked orphan - review them in the CSV." -Level WARN }
    Write-IcLog "Report: $($Report.Csv)" -Level INFO
}

#endregion

#region ---- PRIVATE\IcPaeVmCleanup.ps1 --------------------------------------

<#
  The two actions behind menu item 23: scan (read-only, writes a CSV and
  keeps the result for this session) and remove (from that scan only).
#>

function Invoke-IcPaeVmScan {
    <#
      Find the Horizon partition, check the schema, read ADAM, Horizon and
      vCenter, classify every pae-VM, write the CSV.
    #>
    [CmdletBinding()]
    param([string]$LdapServer = 'localhost:389')

    Invoke-IcTask -Name 'PaeVmScan' -Body {
        # A failed or abandoned rescan must not leave an older report usable.
        $script:Ctx['PaeVmReport'] = $null

        $nc = Resolve-IcHorizonNamingContext -Server $LdapServer
        if (-not $nc) {
            Write-IcResult -Item 'pae-VM scan' -Status Fail -Detail 'no single naming context holds OU=Servers and OU=Server Groups' | Out-Null
            return
        }
        $schema = Test-IcPaeVmSchema -Server $LdapServer
        if (-not $schema.CanScan) {
            Write-IcResult -Item 'pae-VM scan' -Status Fail -Detail ('schema check: {0}' -f (@($schema.Reasons) -join '; ')) | Out-Null
            return
        }
        $reasons = @($schema.Reasons)

        $ldap = Read-IcPaeVmEntry -Server $LdapServer -NamingContext $nc
        if ($null -eq $ldap) {
            Write-IcResult -Item 'pae-VM scan' -Status Fail -Detail 'ADAM could not be read' | Out-Null
            return
        }
        $records = @($ldap)
        if ($records.Count -eq 0) {
            Write-IcLog 'No pae-VM objects under OU=Servers - nothing to check.' -Level OK
            Write-IcResult -Item 'pae-VM scan' -Status Pass -Detail 'no pae-VM objects' | Out-Null
            return
        }

        $poolMap = Read-IcPaeVmPool -Server $LdapServer -NamingContext $nc
        if ($null -eq $poolMap) {
            Write-IcLog 'Pool membership (OU=Server Groups) could not be read; scanning all pools, and removal will be refused.' -Level WARN
            $reasons += 'pool membership could not be read'
            $poolMap = ConvertTo-IcPaeVmPoolMap
        }
        $scope = Select-IcPaeVmPoolScope -PoolMap $poolMap -Row $records

        $inScope = @(foreach ($r in $records) {
            $p = $poolMap.ByCn[(Get-IcPaeVmRdnValue $r.DN)]
            $poolId = if ($p) { $p.Id } else { '' }
            if (Test-IcPaeVmInScope -PoolId $poolId -Scope $scope) { $r }
        })
        Write-IcLog "$($inScope.Count) of $($records.Count) record(s) in scope ($($scope.Label))." -Level INFO
        if ($inScope.Count -eq 0) {
            Write-IcResult -Item 'pae-VM scan' -Status Pass -Detail "no pae-VM records in $($scope.Label)" | Out-Null
            return
        }

        $visible = Read-IcYesNo -Prompt 'Does the Horizon account have MACHINE_VIEW on every pool''s access group, MACHINE_VIEW or POOL_VIEW on every farm''s access group (and GLOBAL_CONFIG_VIEW if there are unmanaged machines), and can every vCenter account see every VM?' -Default $false
        if (-not $visible) {
            Write-IcLog 'Full visibility not confirmed. A scoped account hides machines, and hidden machines look orphaned, so this scan is a report only.' -Level WARN
            $reasons += 'full Horizon and vCenter visibility was not confirmed'
        }

        Write-IcLog 'Step 1 of 2: Horizon REST inventory' -Level STEP
        $hv = Get-IcPaeVmHorizonInventory
        if (-not $hv.Ok -and -not (Read-IcYesNo -Prompt 'Horizon inventory is incomplete. Continue for a report only (removal will be refused)?' -Default $true)) {
            Write-IcResult -Item 'pae-VM scan' -Status Skipped -Detail 'stopped after Horizon inventory failed' | Out-Null
            return
        }

        Write-IcLog 'Step 2 of 2: vCenter inventory (add every vCenter this pod uses)' -Level STEP
        $vc = Get-IcPaeVmVCenterInventory

        $ageDays = 1
        try { $ageDays = [int]$script:Ctx.Config.OrphanAgeDays } catch { $ageDays = 1 }
        # whenCreated is UTC, so the cutoff is too.
        $cutoff = (Get-Date).ToUniversalTime().AddDays(-$ageDays)

        $index = New-IcPaeVmIndex -HorizonItem @($hv.Items) -VCenterVm @($vc.Vms)
        # Horizon and vCenter are matched in full whatever the scope, so a
        # machine that moved to another pool is still found.
        $rows  = @(foreach ($r in $inScope) {
            $p = $poolMap.ByCn[(Get-IcPaeVmRdnValue $r.DN)]
            Test-IcPaeVmOrphan -Row $r -Index $index -Cutoff $cutoff |
                Add-Member -PassThru -NotePropertyMembers ([ordered]@{
                    Pool   = if ($p) { $p.Name } else { '' }
                    PoolId = if ($p) { $p.Id } else { '' }
                    PoolDN = if ($p) { $p.DN } else { '' }
                })
        })

        if (-not $hv.Ok) { $reasons += 'Horizon inventory failed or was empty' }
        if (-not $vc.Ok) { $reasons += 'vCenter inventory failed, was empty, or no vCenter was queried' }

        # One order for the screen, the CSV and removal: orphans first, numbered
        # 1..n in the No column. Removal takes these numbers.
        $sorted = @($rows | Sort-Object -Property @{ Expression = 'Orphan'; Descending = $true }, DisplayName, CN)
        $n = 0
        foreach ($r in $sorted) {
            $no = ''
            if ($r.Orphan) { $n++; $no = $n }
            $r | Add-Member -NotePropertyName No -NotePropertyValue $no -Force
        }

        $columns = 'No', 'DisplayName', 'IpHostNumber', 'Pool', 'PoolId', 'WhenCreated', 'Orphan', 'Verdict',
                   'InHorizon', 'InVCenter', 'NoName', 'MOID', 'VmPath', 'CN', 'DN', 'PoolDN'
        $csv = Join-Path $script:Ctx.Dirs.Results ('paevm-orphans_{0}.csv' -f (Get-Date).ToString('yyyyMMdd-HHmmss'))
        try {
            $sorted | Select-Object -Property $columns |
                Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding utf8 -ErrorAction Stop
        } catch {
            Write-IcLog "Could not write $csv : $($_.Exception.Message)" -Level ERROR
            $reasons += 'the report CSV could not be written'
        }

        $report = @{
            Created       = Get-Date
            Scope         = $scope.Label
            Rows          = $sorted
            Csv           = $csv
            Trusted       = ($reasons.Count -eq 0)
            Reason        = ($reasons -join '; ')
            HorizonServer = [string]$hv.Server
            HorizonCount  = @($hv.Items).Count
            VCenters      = @($vc.VCenters)
            VCenterCount  = @($vc.Vms).Count
            LdapServer    = $LdapServer
            NamingContext = $nc
        }
        $script:Ctx['PaeVmReport'] = $report

        Show-IcPaeVmReport -Report $report

        $orphans = @($sorted | Where-Object { $_.Orphan }).Count
        $status  = if (-not $report.Trusted) { 'Warn' } elseif ($orphans) { 'Warn' } else { 'Pass' }
        Write-IcResult -Item 'pae-VM scan' -Status $status `
                       -Detail ("{0}: {1} record(s), {2} orphan(s), trusted={3} -> {4}" -f $scope.Label, $sorted.Count, $orphans, $report.Trusted, $csv) | Out-Null
    }
}

function Invoke-IcPaeVmRemoval {
    <# Delete chosen orphans from the last trusted scan, after a backup and a typed DELETE. #>
    [CmdletBinding()]
    param([int]$MaxReportAgeMinutes = 60)

    Invoke-IcTask -Name 'PaeVmRemove' -Body {
        $report = $script:Ctx['PaeVmReport']
        if (-not $report) {
            Write-IcLog 'No scan in this session. Run S (scan) first.' -Level WARN
            Write-IcResult -Item 'pae-VM removal' -Status Skipped -Detail 'no scan in this session' | Out-Null
            return
        }
        if (-not $report.Trusted) {
            Write-IcLog "The last scan is not trusted ($($report.Reason)). Fix that and scan again." -Level ERROR
            Write-IcResult -Item 'pae-VM removal' -Status Skipped -Detail "untrusted scan: $($report.Reason)" | Out-Null
            return
        }
        $age = (Get-Date) - $report.Created
        if ($age.TotalMinutes -gt $MaxReportAgeMinutes) {
            Write-IcLog ("The last scan is {0:n0} minute(s) old; the limit is {1}. Scan again." -f $age.TotalMinutes, $MaxReportAgeMinutes) -Level WARN
            Write-IcResult -Item 'pae-VM removal' -Status Skipped -Detail 'scan too old' | Out-Null
            return
        }

        $orphans = @($report.Rows | Where-Object { $_.Orphan -and -not $_.NoName } | Sort-Object -Property { [int]$_.No })
        if ($orphans.Count -eq 0) {
            Write-IcLog 'The last scan found no orphans to remove.' -Level OK
            Write-IcResult -Item 'pae-VM removal' -Status Info -Detail 'nothing to remove' | Out-Null
            return
        }

        Show-IcPaeVmReport -Report $report

        if ($script:Ctx.DryRun) {
            foreach ($o in $orphans) {
                Write-IcLog "[DRY-RUN] would delete $($o.DN)" -Level WARN
                Write-IcResult -Item $o.DN -Status DryRun -Detail 'would delete pae-VM' | Out-Null
            }
            return
        }
        if (-not (Test-IcInteractive)) {
            Write-IcLog 'Unattended runs never delete pae-VM records.' -Level WARN
            Write-IcResult -Item 'pae-VM removal' -Status Skipped -Detail 'non-interactive' | Out-Null
            return
        }

        # No GetNewClosure here: that would unbind the block from the module and
        # hide Select-IcPaeVmNumbered. $orphans is found by dynamic scope.
        $answer = Read-IcLine -Prompt "Records to remove: A = all $($orphans.Count), or numbers from the No column like 1,3,5-7 (blank cancels)" -AllowEmpty `
                              -Validate { param($t) $null -ne (Select-IcPaeVmNumbered -Text $t -Row $orphans) } `
                              -ValidateHelp 'Use A, or numbers and ranges from the No column of the list above.'
        $chosen = @()
        if (-not [string]::IsNullOrWhiteSpace($answer)) {
            $selection = Select-IcPaeVmNumbered -Text $answer -Row $orphans
            if ($null -ne $selection) { $chosen = @($selection) }
        }
        if ($chosen.Count -eq 0) {
            Write-IcLog 'Nothing selected - cancelled.' -Level INFO
            Write-IcResult -Item 'pae-VM removal' -Status Skipped -Detail 'nothing selected' | Out-Null
            return
        }

        # The published manual cleanup disables provisioning before it deletes
        # machine records, so a pool cannot recreate or reuse one mid-delete.
        $pools = @($chosen | ForEach-Object { if ($_.PSObject.Properties['Pool']) { [string]$_.Pool } } |
                   Where-Object { $_ } | Sort-Object -Unique)
        if ($pools.Count -gt 0) {
            $disabled = Read-IcYesNo -Prompt ("Provisioning must be disabled before these records are deleted. Is provisioning disabled on: {0}?" -f ($pools -join ', ')) -Default $false
            if (-not $disabled) {
                Write-IcLog 'Disable provisioning on those pools in Horizon Console, then run R again.' -Level WARN
                Write-IcResult -Item 'pae-VM removal' -Status Skipped -Detail 'provisioning not confirmed disabled' | Out-Null
                return
            }
        }

        $preview = (@($chosen | Select-Object -First 5 | ForEach-Object { $_.DisplayName }) -join ', ')
        if ($chosen.Count -gt 5) { $preview += ", ... (+$($chosen.Count - 5))" }
        $scopeLabel = if ($report.Scope) { $report.Scope } else { 'all pools' }
        $confirmed = Confirm-IcDestructive -Action 'delete pae-VM records from ADAM' -Target "$($chosen.Count) record(s) in $scopeLabel`: $preview" `
                                           -Impact 'The machine records are deleted from the Horizon LDAP. Restore needs the vdmexport backup taken next.' `
                                           -Phrase 'DELETE'
        if (-not $confirmed) { return }

        if (-not (Backup-IcAdamBeforeChange -Reason 'paevm')) {
            Write-IcLog 'Removal aborted: no verified ADAM backup.' -Level ERROR
            Write-IcResult -Item 'pae-VM removal' -Status Fail -Detail 'aborted - backup failed' | Out-Null
            return
        }

        $done = 0; $failed = 0
        for ($i = 0; $i -lt $chosen.Count; $i++) {
            $o = $chosen[$i]
            try {
                Remove-IcPaeVmEntry -DistinguishedName $o.DN -Server $report.LdapServer
                $done++
                $o.Orphan  = $false
                $o.Verdict = 'removed'
                Write-IcLog "Deleted $($o.DisplayName) [$($o.DN)]" -Level OK
                Write-IcResult -Item $o.DN -Status Changed -Detail "deleted pae-VM $($o.DisplayName)" | Out-Null
            } catch {
                $failed++
                Write-IcLog "Delete failed for $($o.DN): $($_.Exception.Message)" -Level ERROR
                Write-IcResult -Item $o.DN -Status Fail -Detail $_.Exception.Message | Out-Null
                $left = $chosen.Count - $i - 1
                if ($left -gt 0 -and -not (Read-IcYesNo -Prompt "Continue with the remaining $left record(s)?" -Default $false)) {
                    Write-IcLog "Stopped; $left record(s) not attempted." -Level WARN
                    break
                }
            }
        }

        $level = if ($failed) { 'WARN' } else { 'OK' }
        Write-IcLog "pae-VM removal: $done deleted, $failed failed, $($chosen.Count - $done - $failed) not attempted." -Level $level
        if ($pools.Count -gt 0) { Write-IcLog "Next: re-enable provisioning on $($pools -join ', ')." -Level INFO }
        Write-IcLog 'Next: run horizondbchk --scanMachines (menu 10), check the pools in Horizon Console, and remove computer accounts for the deleted machines that are still in Active Directory.' -Level INFO
    }
}

#endregion

#region ---- PRIVATE\IcParentVm.ps1 ------------------------------------------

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

#endregion

#region ---- PRIVATE\IcProcess.ps1 -------------------------------------------

<#
  Invoke-IcTool: run an external Horizon utility with full stdout/stderr
  capture, optional scripted stdin, and a per-invocation process log.
#>

function ConvertTo-IcCommandLine {
    <#
      Join arguments into one command-line string, quoting the ones that need
      it (MSVCRT rules), for Start-Process -ArgumentList.

      Wildcards are quoted too: the Java launcher on Windows expands an
      unquoted * or ? into file names, so lmvutil/vdmutil --authPassword *
      must arrive as "*". MSVCRT strips the quotes again for native tools.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param([string[]]$ArgumentList = @())

    $parts = foreach ($a in $ArgumentList) {
        if ($null -eq $a) { continue }
        if ($a -ne '' -and $a -notmatch '[\s"*?]') { $a; continue }
        $escaped = $a -replace '(\\*)"', '$1$1\"'
        $escaped = $escaped -replace '(\\+)$', '$1$1'
        '"' + $escaped + '"'
    }
    return (@($parts) -join ' ')
}

function Start-IcExternalProcess {
    <#
      Start a process that shares this console - stdin, stdout and stderr are
      NOT redirected - wait for it and return its exit code.

      This is the only way a Java utility that reads a password through
      System.console() can work: Java returns a null console as soon as its
      output is piped, and the utility stops with "console required to read
      passwords". Kept separate so tests can mock it.
    #>
    [OutputType([int])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string]$ArgumentLine = '',
        [string]$WorkingDirectory
    )

    $startParams = @{
        FilePath    = $FilePath
        NoNewWindow = $true
        PassThru    = $true
    }
    if ($ArgumentLine)     { $startParams['ArgumentList'] = $ArgumentLine }
    if ($WorkingDirectory) { $startParams['WorkingDirectory'] = $WorkingDirectory }

    $proc = Start-Process @startParams
    # Touching Handle keeps it open, so ExitCode is still readable after exit.
    $null = $proc.Handle
    $proc.WaitForExit()
    return [int]$proc.ExitCode
}

function Invoke-IcTool {
    <#
      Run an external Horizon utility, streaming stdout+stderr live to the
      console and capturing every line to a per-invocation process log.

      stdin is left attached to the console unless -StdInLines is supplied, so
      utilities that prompt (password, "are you sure?") still work
      interactively. Supply -StdInLines to drive one fully unattended.

      -Console runs the utility attached to this console with nothing
      captured. Use it for IcMaint.cmd and any other utility that reads its
      password through Java's System.console(), which is null under capture.
      The process log then holds the command, exit code and timing only.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Label,
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string[]]$StdInLines,
        [string]$DisplayOverride,
        [switch]$Quiet,
        [switch]$Console,
        [string]$WorkingDirectory
    )

    $logPath = New-IcProcessLogPath -Label $Label
    $display = if ($DisplayOverride) { $DisplayOverride }
               else { '"{0}" {1}' -f $FilePath, ($ArgumentList -join ' ') }

    if (-not (Test-Path -LiteralPath $FilePath)) {
        Write-IcLog "Utility not found: $FilePath" -Level ERROR
        return [pscustomobject]@{
            Label = $Label; Command = $display; ExitCode = -2; Succeeded = $false
            Output = @(); OutputText = ''; LogPath = $null; Seconds = 0
        }
    }

    Write-IcLog "Running: $display" -Level INFO
    Write-IcLog "Process log: $logPath" -Level DEBUG

    $lines  = [System.Collections.Generic.List[string]]::new()
    $writer = $null
    $exit   = $null
    $sw     = [System.Diagnostics.Stopwatch]::StartNew()

    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'

    try {
        $writer = [System.IO.StreamWriter]::new($logPath, $true, [System.Text.UTF8Encoding]::new($false))
        $writer.AutoFlush = $true
        $writer.WriteLine('=' * 100)
        $writer.WriteLine("Label     : $Label")
        $writer.WriteLine("Command   : $display")
        $writer.WriteLine("Directory : $(Get-Location)")
        $writer.WriteLine("Started   : $((Get-Date).ToString('u'))")
        $stdinText = if ($Console) { 'console (attached)' }
                     elseif ($StdInLines) { "$($StdInLines.Count) scripted line(s)" }
                     else { 'console (interactive)' }
        $writer.WriteLine("Stdin     : $stdinText")
        $writer.WriteLine('=' * 100)

        if ($Console) {
            # Nothing is captured, so there is nothing secret to keep out of the log.
            if ($StdInLines) { Write-IcLog 'Scripted stdin is ignored for a console-attached run.' -Level WARN }
            $writer.WriteLine('Output    : not captured (console-attached run; the utility reads its prompts from the console)')
            Write-IcLog 'Console-attached run: answer the utility''s own prompts below. Its output is not captured to the log.' -Level INFO
            $wd = if ($WorkingDirectory) { $WorkingDirectory } else { Split-Path -Parent $FilePath }
            $exit = Start-IcExternalProcess -FilePath $FilePath -ArgumentLine (ConvertTo-IcCommandLine -ArgumentList $ArgumentList) `
                                            -WorkingDirectory $wd
        } else {
            $handler = {
                $text = if ($_ -is [System.Management.Automation.ErrorRecord]) { $_.ToString() } else { [string]$_ }
                $lines.Add($text)
                $writer.WriteLine($text)
                Write-IcLog $text -Level TOOL -NoConsole:$Quiet
            }

            if ($StdInLines -and $StdInLines.Count -gt 0) {
                $StdInLines | & $FilePath @ArgumentList 2>&1 | ForEach-Object $handler
            } else {
                & $FilePath @ArgumentList 2>&1 | ForEach-Object $handler
            }
            $exit = $LASTEXITCODE
        }
    } catch {
        Write-IcLog "Failed to launch '$FilePath': $($_.Exception.Message)" -Level ERROR
        if ($writer) { $writer.WriteLine("LAUNCH FAILURE: $($_.Exception.Message)") }
        $exit = -1
    } finally {
        $ErrorActionPreference = $prevEap
        $sw.Stop()
        if ($writer) {
            $writer.WriteLine('=' * 100)
            $writer.WriteLine("Exit code : $exit")
            $writer.WriteLine("Duration  : $([math]::Round($sw.Elapsed.TotalSeconds,1))s")
            $writer.WriteLine("Finished  : $((Get-Date).ToString('u'))")
            $writer.Dispose()
        }
    }

    if ($null -eq $exit) { $exit = 0 }
    $ok = ($exit -eq 0)

    if ($ok) { Write-IcLog ('Exit code 0 after {0:n1}s' -f $sw.Elapsed.TotalSeconds) -Level OK }
    else     { Write-IcLog ('Exit code {0} after {1:n1}s - see {2}' -f $exit, $sw.Elapsed.TotalSeconds, $logPath) -Level ERROR }

    [pscustomobject]@{
        Label      = $Label
        Command    = $display
        ExitCode   = $exit
        Succeeded  = $ok
        Output     = $lines.ToArray()
        OutputText = ($lines -join [Environment]::NewLine)
        LogPath    = $logPath
        Seconds    = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    }
}

#endregion

#region ---- PRIVATE\IcPrompt.ps1 --------------------------------------------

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

#endregion

#region ---- PRIVATE\IcRestClient.ps1 ----------------------------------------

<#
  Horizon REST API client: login, API-version fallback, paging, logout.
#>

function Connect-IcHorizonApi {
    <# Log in to the Horizon REST API on a Connection Server and cache the bearer token. #>
    [CmdletBinding()] param()

    $server = Read-IcLine -Prompt 'Connection Server FQDN for the REST API' `
                          -Default ([string]$script:Ctx.Config.ApiServer) `
                          -Pattern '^[A-Za-z0-9\.\-_]+$' -PatternHelp 'Host name only, no https:// prefix.'
    $domain = Read-IcLine -Prompt 'Horizon admin domain (NetBIOS or FQDN)' -Default ([string]$script:Ctx.Config.ApiDomain)
    $cred   = Get-IcCredential -Message "Horizon administrator for $server" -UserName ([string]$script:Ctx.Config.ApiUser)

    if (-not $cred) { Write-IcLog 'No credential supplied - REST API tasks skipped.' -Level WARN; return $false }

    # POST /rest/login takes domain and username as separate fields.
    if ($cred.UserName -match '[\\@]') {
        Write-IcLog 'Enter the user name only and put the domain in the domain prompt. The Horizon REST API login takes them separately; DOMAIN\user and UPN forms are refused here.' -Level ERROR
        Write-IcResult -Item 'REST API login' -Status Fail -Detail 'user name contains \ or @' | Out-Null
        return $false
    }

    $script:Ctx.Config.ApiServer = $server
    $script:Ctx.Config.ApiDomain = $domain
    $script:Ctx.Config.ApiUser   = $cred.UserName

    $skipCert = Read-IcYesNo -Prompt 'Skip certificate validation for the API connection?' -Default $true

    $body = @{
        domain   = $domain
        username = $cred.UserName
        password = $cred.GetNetworkCredential().Password
    } | ConvertTo-Json

    $params = @{
        Uri         = "https://$server/rest/login"
        Method      = 'Post'
        Body        = $body
        ContentType = 'application/json'
        ErrorAction = 'Stop'
    }
    if ($skipCert) { $params['SkipCertificateCheck'] = $true }

    try {
        Write-IcLog "Authenticating to https://$server/rest/login ..." -Level INFO
        $resp = Invoke-RestMethod @params
        if (-not $resp.access_token) { throw 'the server returned no access_token' }

        $script:Ctx.Api = @{
            Server   = $server
            SkipCert = $skipCert
            Headers  = @{ Authorization = "Bearer $($resp.access_token)"; Accept = 'application/json' }
            Refresh  = $resp.refresh_token
            LoggedIn = Get-Date
        }
        Write-IcLog "Authenticated to the Horizon REST API as $($cred.UserName)" -Level OK
        Write-IcResult -Item 'REST API login' -Status Pass -Detail "$server as $($cred.UserName)" | Out-Null
        return $true
    } catch {
        Write-IcLog "REST API login failed: $($_.Exception.Message)" -Level ERROR
        Write-IcLog 'Check the account has a Horizon administrator role, the domain form is right, and the REST API is reachable on 443.' -Level INFO
        Write-IcResult -Item 'REST API login' -Status Fail -Detail $_.Exception.Message | Out-Null
        return $false
    } finally {
        $body = $null
    }
}

function Disconnect-IcHorizonApi {
    [CmdletBinding()] param()
    if (-not $script:Ctx.Api) { return }
    try {
        $params = @{
            Uri         = "https://$($script:Ctx.Api.Server)/rest/logout"
            Method      = 'Post'
            Headers     = $script:Ctx.Api.Headers
            Body        = (@{ refresh_token = $script:Ctx.Api.Refresh } | ConvertTo-Json)
            ContentType = 'application/json'
            ErrorAction = 'Stop'
        }
        if ($script:Ctx.Api.SkipCert) { $params['SkipCertificateCheck'] = $true }
        Invoke-RestMethod @params | Out-Null
        Write-IcLog 'REST API session closed.' -Level DEBUG
    } catch {
        Write-IcLog "Logout returned: $($_.Exception.Message)" -Level DEBUG
    } finally {
        $script:Ctx.Api = $null
    }
}

function Invoke-IcApiGet {
    <#
      GET a Horizon REST collection, trying each API version until one answers,
      and following HAS_MORE_RECORDS paging. Endpoint versions move between
      Horizon releases, so never hard-code just one.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$PathTemplate,                  # e.g. 'inventory/{v}/desktop-pools'
        [string[]]$Versions = (Get-IcPattern -Name 'ApiVersions'),
        [switch]$NoPaging,
        [int]$PageSize = 500
    )

    if (-not $script:Ctx.Api) { Write-IcLog 'Not connected to the REST API.' -Level WARN; return @() }

    foreach ($v in $Versions) {
        $path = $PathTemplate -replace '\{v\}', $v
        $page = 1
        $all  = [System.Collections.Generic.List[object]]::new()

        while ($true) {
            $uri = "https://$($script:Ctx.Api.Server)/rest/$path"
            if (-not $NoPaging) {
                $sep = if ($uri -match '\?') { '&' } else { '?' }
                $uri = "$uri${sep}page=$page&size=$PageSize"
            }

            $params = @{
                Uri         = $uri
                Method      = 'Get'
                Headers     = $script:Ctx.Api.Headers
                ErrorAction = 'Stop'
            }
            if ($script:Ctx.Api.SkipCert) { $params['SkipCertificateCheck'] = $true }

            try {
                $resp = Invoke-WebRequest @params
            } catch {
                $message = $_.Exception.Message
                $code = try { [int]$_.Exception.Response.StatusCode } catch { 0 }
                if ($page -eq 1 -and $code -in 400,404,405) {
                    Write-IcLog "$path -> HTTP $code, trying the next API version." -Level DEBUG
                    $all = $null
                    break
                }
                # A later page failing, or any other error, leaves this collection
                # incomplete. Another API version would hide that, so stop here.
                Write-IcLog "GET $path (page $page) failed: $message" -Level WARN
                return @()
            }

            $data = @()
            if ($resp.Content) {
                try {
                    $data = @($resp.Content | ConvertFrom-Json -ErrorAction Stop)
                } catch {
                    Write-IcLog "GET $path (page $page) returned a body that is not JSON: $($_.Exception.Message)" -Level WARN
                    return @()
                }
            }
            foreach ($d in $data) { $all.Add($d) }

            $more = $false
            try {
                $hdr = $resp.Headers['HAS_MORE_RECORDS']
                if ($hdr) { $more = ([string]@($hdr)[0] -eq 'true') }
            } catch { $more = $false }

            if ($NoPaging -or -not $more) { break }
            $page++
            if ($page -gt 200) { Write-IcLog "Stopped paging $path at 200 pages." -Level WARN; break }
        }

        if ($null -ne $all) {
            Write-IcLog "GET /rest/$path returned $($all.Count) record(s)" -Level DEBUG
            return $all.ToArray()
        }
    }

    Write-IcLog "No API version answered for $PathTemplate (tried: $($Versions -join ', '))" -Level WARN
    return @()
}

function Get-IcProp {
    <# Read a property that may or may not exist on a REST object. #>
    param($Object, [string[]]$Name, $Default = '')
    if ($null -eq $Object) { return $Default }
    foreach ($n in $Name) {
        $p = $Object.PSObject.Properties[$n]
        if ($p -and $null -ne $p.Value -and "$($p.Value)" -ne '') { return $p.Value }
    }
    return $Default
}

#endregion

#region ---- PRIVATE\IcToolHelp.ps1 ------------------------------------------

<#
  Read each utility's own usage text once per run and validate switch
  spellings against it, so a renamed flag is caught before it is sent.
#>

function Get-IcToolHelp {
    <# Capture (once per session) a utility's own usage text, for switch validation. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ToolName,
        [switch]$Show,
        [switch]$Refresh
    )

    if ($script:ToolNoHelp -and $script:ToolNoHelp.Contains($ToolName)) {
        $level = if ($Show) { 'INFO' } else { 'DEBUG' }
        Write-IcLog "$ToolName has no documented help switch, so it is not launched to read usage text; switch validation is skipped for it." -Level $level
        $script:Ctx.HelpCache[$ToolName] = ''
        return ''
    }

    if (-not $Refresh -and $script:Ctx.HelpCache.ContainsKey($ToolName)) {
        $cached = $script:Ctx.HelpCache[$ToolName]
        if ($Show -and $cached) { $cached -split "`r?`n" | ForEach-Object { Write-IcLog $_ -Level TOOL } }
        return $cached
    }

    $path = $script:Ctx.Tools[$ToolName]
    if (-not $path) {
        Write-IcLog "$ToolName is not present in $($script:Ctx.ToolsPath) - cannot read its help." -Level WARN
        $script:Ctx.HelpCache[$ToolName] = ''
        return ''
    }

    $helpArgs = if ($script:ToolHelpArgs.ContainsKey($ToolName)) { $script:ToolHelpArgs[$ToolName] } else { @('--help') }
    $res = Invoke-IcTool -Label "help_$ToolName" -FilePath $path -ArgumentList $helpArgs -Quiet:(-not $Show)
    $text = $res.OutputText
    $script:Ctx.HelpCache[$ToolName] = $text

    if ([string]::IsNullOrWhiteSpace($text)) {
        Write-IcLog "$ToolName produced no usage text; switch validation will be skipped for it." -Level WARN
    } else {
        Write-IcLog "Captured $($res.Output.Count) line(s) of usage text for $ToolName ($($res.LogPath))" -Level DEBUG
    }
    return $text
}

function Test-IcToolFlag {
    <#
      Warn (and let the operator decide) when a switch this script wants to pass
      does not appear in the utility's own usage text. Switch names differ
      between Horizon builds, so this is a guard rail, not a hard gate.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ToolName,
        [Parameter(Mandatory)][string[]]$Flag
    )

    $help = Get-IcToolHelp -ToolName $ToolName
    if ([string]::IsNullOrWhiteSpace($help)) { return $true }

    $missing = @()
    foreach ($f in $Flag) {
        $token = [regex]::Escape($f.TrimStart('-'))
        if ($help -notmatch "(?i)-{1,2}$token\b") { $missing += $f }
    }

    if ($missing.Count -eq 0) { return $true }

    Write-IcLog ("$ToolName usage text does not mention: " + ($missing -join ', ')) -Level WARN
    Write-IcLog 'This build may spell the switch differently. Review the captured help before continuing.' -Level WARN
    if (-not (Test-IcInteractive)) { return $false }
    return (Read-IcYesNo -Prompt 'Send the command anyway?' -Default $false)
}

function Resolve-IcFlagSpelling {
    <#
      Pull a switch's exact spelling out of a utility's own usage text, so this
      script does not care whether the build wants -skipCertVeri,
      -skipcertverification or something else again.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ToolName,
        [Parameter(Mandatory)][string]$Regex,
        [Parameter(Mandatory)][string]$Fallback
    )
    $help = Get-IcToolHelp -ToolName $ToolName
    if ($help) {
        $m = [regex]::Match($help, $Regex)
        if ($m.Success) {
            $found = $m.Groups[1].Value
            Write-IcLog "Using '$found' (spelling taken from $ToolName usage text)" -Level DEBUG
            return $found
        }
    }
    Write-IcLog "Falling back to documented spelling '$Fallback' for $ToolName" -Level DEBUG
    return $Fallback
}

#endregion

#region ---- PRIVATE\IcUi.ps1 ------------------------------------------------

<#
  Everything that draws on the console: the cleanup crib sheet, the banner,
  the data-driven main menu and the end-of-session summary.
#>

function Show-IcCleanupGuidance {
    Write-Host ''
    Write-Host '    Instant-clone internal objects and what they are' -ForegroundColor White
    Write-Host '    ------------------------------------------------' -ForegroundColor DarkGray
    Write-Host '      cp-template-*   internal template VM used to fork clones' -ForegroundColor Gray
    Write-Host '      cp-replica-*    replica of the golden image snapshot' -ForegroundColor Gray
    Write-Host '      cp-parent-*     running parent VM the clones fork from' -ForegroundColor Gray
    Write-Host '      cp-im-*         internal image-management objects' -ForegroundColor Gray
    Write-Host ''
    Write-Host '    They live in the ClonePrep internal VM folders and are protected against' -ForegroundColor Gray
    Write-Host '    deletion, which is why vCenter refuses to remove them. They only become' -ForegroundColor Gray
    Write-Host '    orphans when Horizon loses its database reference to them (failed pool' -ForegroundColor Gray
    Write-Host '    delete, vCenter restore, interrupted image push).' -ForegroundColor Gray
    Write-Host ''
    Write-Host '    iccleanup command grammar (Omnissa Instant-Clone Maintenance Utilities guide)' -ForegroundColor White
    Write-Host '    -----------------------------------------------------------------------------' -ForegroundColor DarkGray
    Write-Host '      Top level:   list | unprotect | delete | exit' -ForegroundColor Gray
    Write-Host '        list                  internal VM groups, each with an index number' -ForegroundColor Gray
    Write-Host '        list -all             list ALL internal VM groups' -ForegroundColor Gray
    Write-Host '        list -D | --detect    ONLY groups with a missing priming tag or snapshot' -ForegroundColor Green
    Write-Host '                              - this is the orphan shortlist, start here' -ForegroundColor Green
    Write-Host ''
    Write-Host '      After list, the prompt accepts (unprotect/delete/output/back):' -ForegroundColor Gray
    Write-Host '        unprotect -I <n>      unprotect that group   (-I = --index in this context)' -ForegroundColor Gray
    Write-Host '        delete    -I <n>      unprotect and delete that group' -ForegroundColor Gray
    Write-Host '        delete    -all        every listed group' -ForegroundColor Gray
    Write-Host '        output -F <file>      write the group listing to a disk file' -ForegroundColor Gray
    Write-Host '        back                  return to the top-level menu' -ForegroundColor Gray
    Write-Host ''
    Write-Host '      CAUTION: -I means --index ONLY inside the post-list context. At the top' -ForegroundColor Yellow
    Write-Host '      level, unprotect/delete read -I as --includeFolders, and filter instead on' -ForegroundColor Yellow
    Write-Host '      -N/--name, -T/--vmType (template|replica|parent), -H/--host,' -ForegroundColor Yellow
    Write-Host '      -D/--datastore, -A/--adDomain, -all. Always run list first.' -ForegroundColor Yellow
    Write-Host ''
    Write-Host '      The index is the position of the internal template VM in the listing,' -ForegroundColor Gray
    Write-Host '      counted from the top. Cross-check it in vCenter before deleting.' -ForegroundColor Gray
    Write-Host ''
    Write-Host '    Order of operations that avoids self-inflicted damage:' -ForegroundColor White
    Write-Host '      1. Back up ADAM (menu item 2) and snapshot / back up vCenter first.' -ForegroundColor Gray
    Write-Host '      2. Make sure the pool that owned the objects really is gone from Horizon.' -ForegroundColor Gray
    Write-Host '      3. list --detect, and identify the index of the group you mean to remove.' -ForegroundColor Gray
    Write-Host '      4. Delete that index only. Never use -all on a production pod that still' -ForegroundColor Gray
    Write-Host '         has live pools - it will take working objects with it.' -ForegroundColor Gray
    Write-Host '      5. There is no supported way to re-protect a VM after unprotecting it.' -ForegroundColor Gray
    Write-Host ''
}

function Show-IcSessionSummary {
    [CmdletBinding()] param()

    $results = @($script:Ctx.Results)
    Write-Host ''
    Write-Host ('  ' + ('=' * 74)) -ForegroundColor Cyan
    Write-Host '  Session summary' -ForegroundColor Cyan
    Write-Host ('  ' + ('=' * 74)) -ForegroundColor Cyan

    if ($results.Count -gt 0) {
        foreach ($g in ($results | Group-Object Status | Sort-Object Name)) {
            $color = switch ($g.Name) {
                'Pass'    { 'Green'  }
                'Changed' { 'Cyan'   }
                'Warn'    { 'Yellow' }
                'Fail'    { 'Red'    }
                'DryRun'  { 'Magenta'}
                default   { 'Gray'   }
            }
            Write-Host ('    {0,-9} {1,5}' -f $g.Name, $g.Count) -ForegroundColor $color
        }

        $bad = @($results | Where-Object { $_.Status -in 'Fail','Warn' })
        if ($bad.Count -gt 0) {
            Write-Host ''
            Write-Host '    Needs attention' -ForegroundColor Yellow
            foreach ($b in ($bad | Select-Object -First 20)) {
                Write-Host ('      {0,-7} {1,-40} {2}' -f $b.Status, $b.Item, $b.Detail) -ForegroundColor Yellow
            }
            if ($bad.Count -gt 20) { Write-Host "      ... and $($bad.Count - 20) more in the results log" -ForegroundColor Yellow }
        }
    } else {
        Write-Host '    No results recorded this session.' -ForegroundColor DarkGray
    }

    Write-Host ''
    Write-Host ('    Errors logged   : {0}' -f $script:Ctx.ErrorCount) -ForegroundColor $(if ($script:Ctx.ErrorCount) { 'Red' } else { 'Green' })
    Write-Host ('    Warnings logged : {0}' -f $script:Ctx.WarnCount)  -ForegroundColor $(if ($script:Ctx.WarnCount)  { 'Yellow' } else { 'Green' })
    Write-Host ('    Elapsed         : {0:hh\:mm\:ss}' -f ((Get-Date) - $script:Ctx.StartTime))
    Write-Host ''
    Write-Host '    Logs' -ForegroundColor White
    Write-Host ('      session : {0}' -f $script:Ctx.SessionLog) -ForegroundColor Gray
    Write-Host ('      results : {0}' -f $script:Ctx.ResultLog)  -ForegroundColor Gray
    Write-Host ('      errors  : {0}' -f $script:Ctx.ErrorLog)   -ForegroundColor Gray
    Write-Host ('      process : {0}' -f $script:Ctx.Dirs.Process) -ForegroundColor Gray
    Write-Host ('  ' + ('=' * 74)) -ForegroundColor Cyan
}

function Export-IcResults {
    [CmdletBinding()] param()
    $results = @($script:Ctx.Results)
    if ($results.Count -eq 0) { return }
    try {
        $json = Join-Path $script:Ctx.Dirs.Results ('results_{0}_{1}.json' -f $script:Ctx.Stamp, $env:COMPUTERNAME)
        $csv  = Join-Path $script:Ctx.Dirs.Results ('results_{0}_{1}.csv'  -f $script:Ctx.Stamp, $env:COMPUTERNAME)
        $results | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $json -Encoding utf8
        $results | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding utf8
        Write-IcLog "Results exported: $json" -Level DEBUG
        Write-IcLog "Results exported: $csv"  -Level DEBUG
    } catch {
        Write-IcLog "Could not export results: $($_.Exception.Message)" -Level WARN
    }
}

function Show-IcBanner {
    <#
      Title block. -Quiet is how the launcher's -NoBanner reaches here; the
      original read $NoBanner out of the caller's scope, which only worked
      because everything lived in one file.
    #>
    [CmdletBinding()]
    param([switch]$Quiet)

    if ($Quiet) { return }
    $menu = Get-IcMenuDefinition
    $rule = '  ' + ('=' * 62)

    Write-Host ''
    Write-Host $rule -ForegroundColor Cyan
    Write-Host ('   {0}' -f $menu.Title)    -ForegroundColor Cyan
    Write-Host ('   {0}' -f $menu.Subtitle) -ForegroundColor DarkCyan
    Write-Host ('   v{0}' -f $script:ScriptVersion) -ForegroundColor DarkCyan
    Write-Host $rule -ForegroundColor Cyan
}

function Resolve-IcMenuNote {
    <#
      Fill a menu item's {0} token. Only the tokens named here are
      substituted; an unknown token is left alone rather than rendering an
      empty pair of brackets that looks like a bug in the utility itself.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Item)

    if (-not $Item.Note)      { return '' }
    if (-not $Item.NoteToken) { return $Item.Note }

    switch ($Item.NoteToken) {
        'DbChkTool' {
            $tool = Get-IcDbChkTool
            return ($Item.Note -f ($tool ?? 'NOT FOUND'))
        }
        default { return $Item.Note }
    }
}

function Show-IcMenu {
    <#
      Render menu.psd1. The Note column is aligned by measurement, so
      re-wording an item cannot leave the annotations ragged.
    #>
    [CmdletBinding()] param()

    $menu = Get-IcMenuDefinition
    $ctx  = Get-IcContext

    Write-Host ''
    Write-Host ('  Host {0}   Tools {1}' -f $env:COMPUTERNAME, ($ctx.ToolsPath ?? 'NOT FOUND')) -ForegroundColor DarkGray
    Write-Host ('  Logs {0}' -f $ctx.LogRoot) -ForegroundColor DarkGray
    if ($ctx.DryRun) {
        Write-Host '  DRY-RUN MODE: destructive actions are logged and skipped' -ForegroundColor Magenta
    }

    foreach ($section in $menu.Sections) {
        Write-Host ''
        Write-Host ('   {0}' -f $section.Title) -ForegroundColor White

        foreach ($item in $section.Items) {
            $note = Resolve-IcMenuNote -Item $item
            $line = if ($note) {
                '{0,6}  {1}{2}' -f $item.Key, $item.Text.PadRight($menu.NoteColumn), $note
            } else {
                '{0,6}  {1}' -f $item.Key, $item.Text
            }

            if ($item.Destructive) {
                Write-Host $line -ForegroundColor Yellow
            } else {
                Write-Host $line
            }
        }
    }

    Write-Host ''
    Write-Host ('{0,6}  {1}' -f $menu.QuitKey, $menu.QuitText) -ForegroundColor White
    Write-Host ''
}

function Start-IcMenuLoop {
    <#
      Read a key, run the matching command, repeat. Dispatch comes straight
      from menu.psd1: there is no second switch statement to fall out of
      step with the displayed list.
    #>
    [CmdletBinding()] param()

    $menu = Get-IcMenuDefinition

    while ($true) {
        Show-IcMenu
        $choice = (Read-IcLine -Prompt 'Selection' -Default $menu.QuitKey).Trim().ToUpperInvariant()

        if ($choice -eq $menu.QuitKey) { return }

        if (-not $menu.Keys.Contains($choice)) {
            Write-IcLog "Not a valid selection: '$choice'" -Level WARN
            continue
        }

        $item = $menu.Keys[$choice]

        if (-not (Get-Command -Name $item.Command -CommandType Function -ErrorAction Ignore)) {
            Write-IcLog "Menu item $($item.Key) points at '$($item.Command)', which does not exist in this build." -Level ERROR
            continue
        }

        $splat = if ($item.Arguments) { $item.Arguments } else { @{} }
        & $item.Command @splat

        if ($item.Pause) { Wait-IcKey }
    }
}

#endregion

#region ---- PRIVATE\IcVCenter.ps1 -------------------------------------------

<#
  Build the vCenter connection arguments shared by the Ic* utilities.
#>

function Get-IcVcArgumentList {
    <# Prompt for and build the vCenter connection arguments shared by the Ic* utilities. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$ToolName)

    $vc = Read-IcLine -Prompt 'vCenter Server FQDN or IP' -Default ([string]$script:Ctx.Config.VCenterServer) `
                      -Pattern '^[A-Za-z0-9\.\-_:]+$' -PatternHelp 'Enter a host name or IP address, no scheme or path.'
    $uid = Read-IcLine -Prompt 'vCenter user (UPN form)' -Default ([string]$script:Ctx.Config.VCenterUser)

    $script:Ctx.Config.VCenterServer = $vc
    $script:Ctx.Config.VCenterUser   = $uid

    $skipDefault = [bool]$script:Ctx.Config.SkipCertVerification
    $skip = Read-IcYesNo -Prompt 'Skip vCenter certificate verification?' -Default $skipDefault
    $script:Ctx.Config.SkipCertVerification = $skip

    $argList = @('-vc', $vc, '-uid', $uid)
    if ($skip) {
        $flag = Resolve-IcFlagSpelling -ToolName $ToolName -Regex '(?i)(-{1,2}skip[Cc]?[a-zA-Z]*)' -Fallback '-skipCertVeri'
        $argList += $flag
    }

    # -clientId scopes the utility to the internal VMs owned by ONE pod. On a
    # vCenter shared between pods that is the difference between cleaning up
    # your orphans and deleting another pod's live objects.
    $knownUuid = [string]$script:Ctx.Config.ClientUuid
    if (-not $knownUuid) {
        $knownUuid = Get-IcClientUuid
        if ($knownUuid) {
            Write-IcLog "This pod's client UUID is $knownUuid (pae-GUID on CN=Common,OU=Global,OU=Properties)" -Level INFO
            $script:Ctx.Config.ClientUuid = $knownUuid
        } else {
            Write-IcLog 'Could not read the client UUID automatically. ADSI Edit: pae-GUID on CN=Common,OU=Global,OU=Properties,DC=vdi,...' -Level DEBUG
        }
    }

    $clientPrompt = 'Optional -clientId (scope to one pod; blank to skip)'
    if ($knownUuid) {
        $clientPrompt = "Optional -clientId (Enter = this pod's UUID, '-' to skip)"
    }
    $clientId = Read-IcLine -Prompt $clientPrompt -Default $knownUuid -AllowEmpty
    if ($clientId -eq '-') { $clientId = '' }
    if ($clientId) {
        $argList += @('-clientId', $clientId)
        $script:Ctx.Config.ClientUuid = $clientId
    } elseif ($knownUuid) {
        Write-IcLog 'Running without -clientId: the utility will act on internal VMs from EVERY pod that uses this vCenter.' -Level WARN
    }

    return $argList
}

#endregion

#region ---- PRIVATE\IcVdmAdmin.ps1 ------------------------------------------

<#
  vdmadmin.exe: one argument builder per documented command form, the
  read-only / state-changing classification, and a single runner that gates,
  logs and saves output.

  Built from the Horizon 8 Administration guide (V2606, syntax identical back
  to V2206), vdmadmin Command Usage and Command Options pages. Doc errata are
  handled as noted beside each builder:
    1 -getDCT and -outfile are separate arguments
    2 -domain and -clientid are separate arguments
    3 -markForSpaceReclamation is spelled in lower camel case
    4 -b is never passed to -R or -T
    5 -I -eventSyslog is not offered -b (its syntax lines omit it)
    6 -T -list and -removeall take -owner only
    7 -H always takes -xml; -I -report always takes -xml or -csv

  Forms that put a password on the command line are deliberately not built:
  -Q -clientauth -password, -T -domainauth -add/-update, and
  -I -eventSyslog -user/-password. -b is only ever "-b user *", so vdmadmin
  prompts for the password itself.
#>

function Get-IcVdmAdminAuthArgument {
    <# "-b user *" for running as another Administrators-role user, or nothing. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z]$')][string]$Option,
        [string]$UserName
    )

    if (-not $UserName) { return @() }
    $opt = $Option.ToUpperInvariant()
    if ($opt -in @('R', 'T')) {
        Write-IcLog "vdmadmin -$opt does not accept -b. Run the toolkit as an Administrators-role user instead." -Level WARN
        return @()
    }
    if ($UserName -notmatch (Get-IcPattern -Name 'DomainUserOrUpn')) {
        throw "-b needs DOMAIN\user or user@domain, not '$UserName'."
    }
    return @('-b', $UserName, '*')
}

function Join-IcVdmAdminCommand {
    <#
      The full vdmadmin argument vector. -b goes straight after the option
      letter, except for -Q, whose syntax prints it after the sub-operation
      ("-Q -clientauth -add [-b ...]", "-Q -enable [-b ...]").
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z]$')][string]$Option,
        [AllowNull()][AllowEmptyCollection()][string[]]$AuthArgument = @(),
        [AllowNull()][AllowEmptyCollection()][string[]]$ArgumentList = @()
    )

    $opt  = '-' + $Option.ToUpperInvariant()
    $auth = @($AuthArgument | Where-Object { $_ })
    $rest = @($ArgumentList | Where-Object { $null -ne $_ })
    if ($auth.Count -eq 0) { return @($opt) + $rest }

    $at = 0
    if ($opt -eq '-Q' -and $rest.Count -gt 0) {
        $at = if ($rest[0] -ieq '-clientauth') { [math]::Min(2, $rest.Count) } else { 1 }
    }
    return @($opt) + @($rest | Select-Object -First $at) + $auth + @($rest | Select-Object -Skip $at)
}

function Test-IcVdmAdminStateChange {
    <#
      True when a vdmadmin command changes configuration, AD, LDAP or VM
      state; false when it only displays or reports. Unknown options count as
      state changes, so they are always gated.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z]$')][string]$Option,
        [AllowNull()][AllowEmptyCollection()][string[]]$ArgumentList = @()
    )

    $a = @($ArgumentList | Where-Object { $_ } | ForEach-Object { ([string]$_).ToLowerInvariant() })
    switch ($Option.ToUpperInvariant()) {
        'A' { return (($a -contains '-setloglevel') -or (($a -contains '-override') -and (($a -contains '-i') -or ($a -contains '-r')))) }
        'H' { return $false }
        'I' { return ($a -contains '-eventsyslog') }
        'M' { return ($a -contains '-markforspacereclamation') }
        'N' { return (($a -contains '-add') -or ($a -contains '-remove') -or ($a -contains '-removeall')) }
        'O' { return $false }
        'P' { return $false }
        'Q' { return -not (($a -contains '-clientauth') -and (($a -contains '-getdefaults') -or ($a -contains '-list'))) }
        'R' { return $false }
        'T' { return -not ($a -contains '-list') }
        'U' { return $false }
        'X' { return (($a -contains '-resolve') -or ($a -contains '-seizeschemamaster')) }
        default { return $true }   # F, L, S, V and anything unknown
    }
}

function Get-IcVdmAdminAgentArgument {
    <# -A: agent logging (1a) and IP address override (1b). #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('getstatus', 'getversion', 'getloglevel', 'list', 'getlogfile', 'getDCT', 'setloglevel', 'overrideList', 'overrideSet', 'overrideRemove')]
        [string]$Operation,
        [Parameter(Mandatory)][string]$Desktop,
        [string]$Machine,
        [string]$LogFile,
        [string]$OutFile,
        [string]$Level,
        [string]$Address,
        [switch]$Xml
    )

    if ($Operation -in @('list', 'getlogfile', 'getDCT', 'overrideList', 'overrideSet') -and -not $Machine) {
        throw "-m machine is required for -A $Operation."
    }
    $d = @('-d', $Desktop)
    $m = @()
    if ($Machine) { $m = @('-m', $Machine) }

    switch ($Operation) {
        'getDCT' {
            if (-not $OutFile) { throw '-outfile is required for -getDCT.' }
            return @('-getDCT', '-outfile', $OutFile) + $d + $m
        }
        'getlogfile' {
            if (-not $LogFile) { throw 'The log file name is required for -getlogfile.' }
            if (-not $OutFile) { throw '-outfile is required for -getlogfile.' }
            return @('-getlogfile', $LogFile, '-outfile', $OutFile) + $d + $m
        }
        'list' {
            $x = @()
            if ($Xml) { $x = @('-xml', '-n') }
            return @('-list') + $x + $d + $m
        }
        'setloglevel' {
            if ($Level -notin @('debug', 'normal', 'trace')) { throw '-setloglevel takes debug, normal or trace.' }
            return @('-setloglevel', $Level.ToLowerInvariant()) + $d + $m
        }
        'overrideList' { return @('-override', '-list') + $d + $m }
        'overrideSet' {
            if (-not $Address) { throw '-i ip_or_dns is required to set an override.' }
            return @('-override', '-i', $Address) + $d + $m
        }
        'overrideRemove' { return @('-override', '-r') + $d + $m }
    }

    # getstatus, getversion, getloglevel: [-xml] only, no -w/-n in their syntax.
    $x = @()
    if ($Xml) { $x = @('-xml') }
    return @('-' + $Operation.ToLowerInvariant()) + $x + $d + $m
}

function Get-IcVdmAdminFspArgument {
    <# -F: update foreign security principals for one user, or all users when -User is blank. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param([string]$User)

    if (-not $User) { return @() }
    if ($User -notmatch (Get-IcPattern -Name 'DomainUser')) { throw "-u needs DOMAIN\user, not '$User'." }
    return @('-u', $User)
}

function Get-IcVdmAdminHealthArgument {
    <# -H: health monitors. Every form takes -xml (erratum 7); -n keeps the capture in UTF-8. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [ValidateSet('CBMonitor', 'DBMonitor', 'DomainMonitor', 'SGMonitor', 'VCMonitor')][string]$MonitorId,
        [string]$InstanceId
    )

    if ($InstanceId -and -not $MonitorId) { throw '-instanceid needs -monitorid.' }
    if (-not $MonitorId) { return @('-list', '-xml', '-n') }
    $id = @('CBMonitor', 'DBMonitor', 'DomainMonitor', 'SGMonitor', 'VCMonitor') | Where-Object { $_ -ieq $MonitorId } | Select-Object -First 1
    if (-not $InstanceId) { return @('-list', '-monitorid', $id, '-xml', '-n') }
    return @('-monitorid', $id, '-instanceid', $InstanceId, '-xml', '-n')
}

function Get-IcVdmAdminReportArgument {
    <# -I: list reports, or run one report as XML or CSV (erratum 7). #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('list', 'report')][string]$Operation,
        [string]$Report,
        [string]$View,
        [string]$StartDate,
        [string]$EndDate,
        [ValidateSet('text', 'xml', 'csv')][string]$Format = 'text'
    )

    $fmt = $Format.ToLowerInvariant()
    if ($Operation -eq 'list') {
        if ($fmt -eq 'csv') { throw '-I -list takes -xml, not -csv.' }
        if ($fmt -eq 'xml') { return @('-list', '-xml', '-n') }
        return @('-list')
    }

    if (-not $Report -or -not $View) { throw '-I -report needs a report and a view name (see -I -list).' }
    if ($fmt -eq 'text') { throw '-I -report needs -xml or -csv.' }
    $datePattern = Get-IcPattern -Name 'VdmAdminDate'
    $a = @('-report', $Report, '-view', $View)
    if ($StartDate) {
        if ($StartDate -notmatch $datePattern) { throw "-startdate must be yyyy-MM-dd-HH:mm:ss, not '$StartDate'." }
        $a += @('-startdate', $StartDate)
    }
    if ($EndDate) {
        if ($EndDate -notmatch $datePattern) { throw "-enddate must be yyyy-MM-dd-HH:mm:ss, not '$EndDate'." }
        $a += @('-enddate', $EndDate)
    }
    return $a + @('-n', "-$fmt")
}

function Get-IcVdmAdminSyslogArgument {
    <#
      -I -eventSyslog. The -user/-password form is not built: it puts a
      password on the command line.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('disable', 'enableLocal', 'enablePath')][string]$Operation,
        [string]$Path
    )

    switch ($Operation) {
        'disable'     { return @('-eventSyslog', '-disable') }
        'enableLocal' { return @('-eventSyslog', '-enable', '-localOnly') }
    }
    if (-not $Path -or $Path -notmatch (Get-IcPattern -Name 'UncPath')) { throw "-path needs a UNC path such as \\server\share\events, not '$Path'." }
    return @('-eventSyslog', '-enable', '-path', $Path)
}

function Get-IcVdmAdminAssignArgument {
    <# -L: assign a dedicated machine, or remove assignments by machine or by user. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('assign', 'unassign')][string]$Operation,
        [Parameter(Mandatory)][string]$Desktop,
        [string]$Machine,
        [string]$User
    )

    if ($User -and $User -notmatch (Get-IcPattern -Name 'DomainUser')) { throw "-u needs DOMAIN\user, not '$User'." }
    if ($Operation -eq 'assign') {
        if (-not $Machine -or -not $User) { throw 'Assigning needs both -m machine and -u DOMAIN\user.' }
        return @('-d', $Desktop, '-m', $Machine, '-u', $User)
    }
    if ([bool]$Machine -eq [bool]$User) { throw 'Unassigning needs exactly one of -m machine or -u DOMAIN\user.' }
    if ($Machine) { return @('-d', $Desktop, '-m', $Machine, '-r') }
    return @('-d', $Desktop, '-u', $User, '-r')
}

function Get-IcVdmAdminMachineArgument {
    <# -M: machine information (6a), or mark an instant clone for space reclamation (6b, erratum 3). #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('info', 'reclaim')][string]$Operation,
        [string]$Machine,
        [string]$User,
        [string]$Desktop,
        [ValidateSet('text', 'xml', 'csv')][string]$Format = 'text'
    )

    if ($Operation -eq 'reclaim') {
        if (-not $Desktop -or -not $Machine) { throw '-markForSpaceReclamation needs -d desktop and -m machine.' }
        return @('-d', $Desktop, '-m', $Machine, '-markForSpaceReclamation')
    }

    if ($Machine -and ($User -or $Desktop)) { throw 'Give -m machine, or -u DOMAIN\user with or without -d desktop - not both.' }
    if (-not ($Machine -or $User -or $Desktop)) { throw 'Give -m machine, or -u DOMAIN\user and/or -d desktop.' }
    if ($User -and $User -notmatch (Get-IcPattern -Name 'DomainUser')) { throw "-u needs DOMAIN\user, not '$User'." }

    $a = @()
    if ($Machine) { $a += @('-m', $Machine) }
    if ($User)    { $a += @('-u', $User) }
    if ($Desktop) { $a += @('-d', $Desktop) }
    $fmt = $Format.ToLowerInvariant()
    if ($fmt -ne 'text') { $a += @("-$fmt", '-n') }
    return $a
}

function Get-IcVdmAdminDomainFilterArgument {
    <# -N -domains: list the filters, or change the exclusion, inclusion or search list. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('list', 'listActive', 'add', 'remove', 'removeAll')][string]$Operation,
        [ValidateSet('exclude', 'include', 'search')][string]$List,
        [string]$Domain,
        [string]$Server,
        [switch]$Xml
    )

    $x = @()
    if ($Xml) { $x = @('-xml', '-n') }
    switch ($Operation) {
        'list'       { return @('-domains', '-list') + $x }
        'listActive' { return @('-domains', '-list', '-active') + $x }
    }

    if (-not $List) { throw "-N $Operation needs one of -exclude, -include or -search." }
    $s = @()
    if ($Server) { $s = @('-s', $Server) }
    $l = '-' + $List.ToLowerInvariant()

    if ($Operation -eq 'removeAll') { return @('-domains', $l, '-removeall') + $s }

    if (-not $Domain -or $Domain -notmatch (Get-IcPattern -Name 'NetBiosName')) {
        throw "-domain takes the NetBIOS name of the domain, not '$Domain'."
    }
    return @('-domains', $l, '-domain', $Domain, ('-' + $Operation.ToLowerInvariant())) + $s
}

function Get-IcVdmAdminUnentitledArgument {
    <# -O (machines) and -P (policies) of unentitled users; both take the same arguments. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [ValidateSet('none', 'machine', 'user')][string]$Order = 'none',
        [switch]$Xml,
        [switch]$NoXslt,
        [string]$XsltPath
    )

    if (($NoXslt -or $XsltPath) -and -not $Xml) { throw '-noxslt and -xsltpath only apply with -xml.' }
    if ($NoXslt -and $XsltPath) { throw 'Use -noxslt or -xsltpath, not both.' }

    $a = @()
    switch ($Order) {
        'machine' { $a += '-ld' }
        'user'    { $a += '-lu' }
    }
    if ($Xml) {
        $a += @('-n', '-xml')
        if ($NoXslt)   { $a += '-noxslt' }
        if ($XsltPath) { $a += @('-xsltpath', $XsltPath) }
    }
    return $a
}

function Get-IcVdmAdminKioskArgument {
    <#
      -Q: kiosk mode clients. Accounts are always created or updated with
      -genpassword (erratum 2 handled: -domain and -clientid are separate);
      the -password form is not built. -removeall always carries -force
      because the toolkit has already confirmed it and the utility's own
      prompt would hang a captured run.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('getDefaults', 'list', 'add', 'update', 'remove', 'removeAll', 'setDefaults', 'enable', 'disable')]
        [string]$Operation,
        [string]$Domain,
        [string]$ClientId,
        [string]$OrganizationalUnit,
        [ValidateSet('unchanged', 'expire', 'noexpire')][string]$PasswordExpiry = 'unchanged',
        [string]$Group,
        [switch]$NoGroup,
        [string]$Description,
        [string]$Server,
        [switch]$RequirePassword,
        [switch]$Xml
    )

    if ($Group -and $NoGroup) { throw 'Use -group or -nogroup, not both.' }

    $extra = @()
    if ($OrganizationalUnit) { $extra += @('-ou', $OrganizationalUnit) }
    switch ($PasswordExpiry) {
        'expire'   { $extra += '-expirepassword' }
        'noexpire' { $extra += '-noexpirepassword' }
    }
    if ($Group)   { $extra += @('-group', $Group) }
    if ($NoGroup) { $extra += '-nogroup' }

    $x = @()
    if ($Xml) { $x = @('-xml') }

    switch ($Operation) {
        'getDefaults' { return @('-clientauth', '-getdefaults') + $x }
        'list'        { return @('-clientauth', '-list') + $x }
        'removeAll'   { return @('-clientauth', '-removeall', '-force') }
        'setDefaults' {
            if ($extra.Count -eq 0) { throw '-setdefaults needs at least one of -ou, -expirepassword/-noexpirepassword, -group/-nogroup.' }
            return @('-clientauth', '-setdefaults') + $extra
        }
        'enable' {
            if (-not $Server -or $Server -notmatch (Get-IcPattern -Name 'NetBiosName')) { throw "-s takes the Connection Server NetBIOS name, not '$Server'." }
            $r = @()
            if ($RequirePassword) { $r = @('-requirepassword') }
            return @('-enable', '-s', $Server) + $r
        }
        'disable' {
            if (-not $Server -or $Server -notmatch (Get-IcPattern -Name 'NetBiosName')) { throw "-s takes the Connection Server NetBIOS name, not '$Server'." }
            return @('-disable', '-s', $Server)
        }
    }

    # add, update, remove
    if (-not $Domain) { throw "-Q $Operation needs -domain." }
    if (-not $ClientId -or $ClientId -notmatch (Get-IcPattern -Name 'KioskClientId')) {
        throw "-clientid takes a MAC address or a client name of at most 20 characters, not '$ClientId'."
    }
    $id = @('-domain', $Domain, '-clientid', $ClientId)
    $desc = @()
    if ($Description) { $desc = @('-description', $Description) }

    switch ($Operation) {
        'remove' { return @('-clientauth', '-remove') + $id }
        'update' { return @('-clientauth', '-update') + $id + @('-genpassword') + $desc }
    }
    return @('-clientauth', '-add') + $id + @('-genpassword') + $extra + $desc
}

function Get-IcVdmAdminFirstUserArgument {
    <# -R: first user of a machine, by IP address. Works only with agents older than View Agent 5.1. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Address)

    if ($Address -notmatch (Get-IcPattern -Name 'IpV4Address')) { throw "-R -i takes the machine's IP address, not '$Address'." }
    return @('-i', $Address)
}

function Get-IcVdmAdminServerRemoveArgument {
    <# -S: remove a Connection Server entry from the replicated configuration. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Server)

    if ($Server -notmatch (Get-IcPattern -Name 'NetBiosName')) { throw "-s takes the Connection Server NetBIOS name, not '$Server'." }
    return @('-r', '-s', $Server)
}

function Get-IcVdmAdminDomainAuthArgument {
    <#
      -T -domainauth: list or remove administrator secondary credentials.
      -add and -update take a plain-text -password and are not built.
      -list and -removeall take -owner only (erratum 6).
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('list', 'remove', 'removeAll')][string]$Operation,
        [Parameter(Mandatory)][string]$Owner,
        [string]$User
    )

    $userPattern = Get-IcPattern -Name 'DomainUser'
    if ($Owner -notmatch $userPattern) { throw "-owner needs DOMAIN\user, not '$Owner'." }
    switch ($Operation) {
        'list'      { return @('-domainauth', '-list', '-owner', $Owner) }
        'removeAll' { return @('-domainauth', '-removeall', '-owner', $Owner) }
    }
    if (-not $User -or $User -notmatch $userPattern) { throw "-user needs DOMAIN\user, not '$User'." }
    return @('-domainauth', '-remove', '-owner', $Owner, '-user', $User)
}

function Get-IcVdmAdminUserArgument {
    <# -U: information about a user. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$User,
        [switch]$Xml
    )

    if ($User -notmatch (Get-IcPattern -Name 'DomainUser')) { throw "-u needs DOMAIN\user, not '$User'." }
    $a = @('-u', $User)
    if ($Xml) { $a += @('-n', '-xml') }
    return $a
}

function Get-IcVdmAdminLockArgument {
    <# -V: unlock (-e) or lock (-p) machines, by pool and machine names or by vCenter DN and inventory path. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('unlock', 'lock')][string]$Operation,
        [string]$Desktop,
        [AllowEmptyCollection()][string[]]$Machine = @(),
        [string]$VCenterDn,
        [string]$VmPath
    )

    $flag = if ($Operation -eq 'unlock') { '-e' } else { '-p' }
    $machines = @($Machine | Where-Object { $_ })
    $byPool = [bool]$Desktop -or $machines.Count -gt 0
    $byPath = [bool]$VCenterDn -or [bool]$VmPath

    if ($byPool -and $byPath) { throw 'Use -d/-m or -vcdn/-vmpath, not both.' }
    if ($byPool) {
        if (-not $Desktop -or $machines.Count -eq 0) { throw '-V by pool needs -d desktop and at least one -m machine.' }
        $a = @($flag, '-d', $Desktop)
        foreach ($m in $machines) { $a += @('-m', $m) }
        return $a
    }
    if ($byPath) {
        if (-not $VCenterDn -or -not $VmPath) { throw '-V by path needs both -vcdn and -vmpath.' }
        return @($flag, '-vcdn', $VCenterDn, '-vmpath', $VmPath)
    }
    throw '-V needs -d with -m, or -vcdn with -vmpath.'
}

function Get-IcVdmAdminCollisionArgument {
    <# -X: detect or resolve LDAP entry and schema collisions, or seize the schema master role. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('collisions', 'schemaCollisions', 'seizeSchemaMaster')][string]$Operation,
        [switch]$Resolve,
        [switch]$Global
    )

    switch ($Operation) {
        'collisions' {
            if ($Global) { throw '-collisions does not take -global.' }
            $a = @('-collisions')
            if ($Resolve) { $a += '-resolve' }
            return $a
        }
        'schemaCollisions' {
            $a = @('-schemacollisions')
            if ($Resolve) { $a += '-resolve' }
            if ($Global)  { $a += '-global' }
            return $a
        }
    }
    if ($Resolve) { throw '-seizeSchemaMaster does not take -resolve.' }
    $a = @('-seizeSchemaMaster')
    if ($Global) { $a += '-global' }
    return $a
}

function Invoke-IcVdmAdmin {
    <#
      Run one vdmadmin command. State-changing commands (per
      Test-IcVdmAdminStateChange) go through the typed confirmation gate;
      read-only ones run even under -DryRun. Captured output is saved to the
      results folder. Runs that carry "-b user *", or pass -Console (kiosk
      accounts whose generated password is printed), are attached to the
      console and nothing is captured.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidatePattern('^[A-Za-z]$')][string]$Option,
        [AllowNull()][AllowEmptyCollection()][string[]]$ArgumentList = @(),
        [AllowNull()][AllowEmptyCollection()][string[]]$AuthArgument = @(),
        [string]$Label,
        [string]$Target = '',
        [string]$Impact = '',
        [string]$Phrase = 'YES',
        [switch]$Console
    )

    $opt  = $Option.ToUpperInvariant()
    $item = "vdmadmin -$opt $Target".Trim()
    $tool = 'vdmadmin.exe'
    if (-not $script:Ctx.Tools.ContainsKey($tool)) {
        Write-IcLog 'vdmadmin.exe is not present in the tools folder on this server.' -Level ERROR
        Write-IcResult -Item $item -Status Skipped -Detail 'utility not found' | Out-Null
        return $null
    }

    $auth    = @($AuthArgument | Where-Object { $_ })
    $full    = @(Join-IcVdmAdminCommand -Option $opt -AuthArgument $auth -ArgumentList $ArgumentList)
    $display = 'vdmadmin.exe ' + (ConvertTo-IcCommandLine -ArgumentList $full)
    $lower   = @($full | ForEach-Object { ([string]$_).ToLowerInvariant() })
    Write-IcLog "Command: $display" -Level INFO

    if (Test-IcVdmAdminStateChange -Option $opt -ArgumentList $ArgumentList) {
        $state = $true
        $tgt = if ($Target) { $Target } else { "vdmadmin -$opt" }
        if (-not (Confirm-IcDestructive -Action $display -Target $tgt -Impact $Impact -Phrase $Phrase)) { return $null }
    } else {
        $state = $false
        if ($script:Ctx.DryRun) { Write-IcLog '[DRY-RUN] read-only vdmadmin command still runs.' -Level DEBUG }
    }

    $lbl = if ($Label) { $Label } else { 'vdmadmin_' + $opt.ToLowerInvariant() }
    $useConsole = $Console -or ($auth.Count -gt 0)
    if ($useConsole -and -not (Test-IcInteractive)) {
        Write-IcLog 'This vdmadmin command prompts on the console, so it is not run unattended.' -Level WARN
        Write-IcResult -Item $item -Status Skipped -Detail 'needs an interactive console' | Out-Null
        return $null
    }

    $params = @{
        Label           = $lbl
        FilePath        = $script:Ctx.Tools[$tool]
        ArgumentList    = $full
        DisplayOverride = $display
    }

    if ($useConsole) {
        $res = Invoke-IcTool @params -Console
    } else {
        # -xml without -n is UTF-16 by default; decode it as such while capturing.
        $utf16 = ($lower -contains '-xml') -and -not ($lower -contains '-n')
        $prevEncoding = $null
        if ($utf16) {
            try {
                $prevEncoding = [Console]::OutputEncoding
                [Console]::OutputEncoding = [System.Text.Encoding]::Unicode
            } catch {
                $prevEncoding = $null
            }
        }
        try {
            $res = Invoke-IcTool @params
        } finally {
            if ($prevEncoding) {
                try { [Console]::OutputEncoding = $prevEncoding } catch { Write-IcLog 'Could not restore the console output encoding.' -Level DEBUG }
            }
        }
    }

    $saved = $null
    if (-not $useConsole -and $res.OutputText) {
        $ext = if ($lower -contains '-xml') {
                   if ($opt -in @('O', 'P') -and -not ($lower -contains '-noxslt')) { 'html' } else { 'xml' }
               } elseif ($lower -contains '-csv') { 'csv' } else { 'txt' }
        $saved = Join-Path $script:Ctx.Dirs.Results ('{0}_{1}.{2}' -f $lbl, $script:Ctx.Stamp, $ext)
        Set-Content -LiteralPath $saved -Value $res.OutputText -Encoding utf8
    }

    $detail = "exit $($res.ExitCode); log $($res.LogPath)"
    if ($saved) { $detail += "; output $saved" }

    if (-not $res.Succeeded) {
        Write-IcResult -Item $item -Status Fail -Detail $detail | Out-Null
    } elseif (-not $useConsole -and $res.OutputText -match (Get-IcPattern -Name 'ToolRejectedInput')) {
        Write-IcLog 'vdmadmin returned usage text: the command line was not accepted.' -Level ERROR
        Write-IcResult -Item $item -Status Fail -Detail "rejected command line; $detail" | Out-Null
    } elseif ($state) {
        Write-IcResult -Item $item -Status Changed -Detail $detail | Out-Null
    } else {
        Write-IcResult -Item $item -Status Info -Detail $detail | Out-Null
    }
    return $res
}

#endregion

#region ---- PRIVATE\IcVdmAdminMenu.ps1 --------------------------------------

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

#endregion

#region ---- PRIVATE\IcVdmUtil.ps1 -------------------------------------------

<#
  vdmutil.cmd: True SSO (enrollment servers, connectors, SAML authenticators)
  and URL content redirection settings. Argument builders, the read-only /
  state-changing classification, and the runner. Builders throw on an
  invalid combination, so nothing half-built is ever sent.
#>

function Test-IcVdmUtilStateChange {
    <#
      False for --listURLSetting, --readURLSetting, --help and the --truesso
      --list forms. Everything else, including anything unrecognised, counts
      as a change.
    #>
    [OutputType([bool])]
    [CmdletBinding()]
    param([string[]]$ArgumentList = @())

    $tokens = @($ArgumentList)
    $cmd = Get-IcAdminCliCommandName -ArgumentList $tokens
    if (-not $cmd) { return $true }
    if ($cmd -in @('help', 'listURLSetting', 'readURLSetting')) { return $false }
    if ($cmd -eq 'truesso') {
        $changing = @('--add', '--remove', '--edit', '--delete', '--create')
        if (@($tokens | Where-Object { $_ -in $changing }).Count -gt 0) { return $true }
        return -not ($tokens -contains '--list' -or $tokens -contains '--help')
    }
    return $true
}

function Get-IcVdmUtilConfirmPhrase {
    <# DELETE for a connector or URL setting, REMOVE for an enrollment server, YES otherwise. #>
    [OutputType([string])]
    [CmdletBinding()]
    param([string[]]$ArgumentList = @())

    $tokens = @($ArgumentList)
    $cmd = Get-IcAdminCliCommandName -ArgumentList $tokens
    if ($cmd -eq 'deleteURLSetting') { return 'DELETE' }
    if ($cmd -eq 'truesso') {
        if ($tokens -contains '--delete') { return 'DELETE' }
        if ($tokens -contains '--remove') { return 'REMOVE' }
    }
    return 'YES'
}

function Get-IcVdmUtilEnrollmentArgument {
    <# --truesso --environment: list, add and remove enrollment servers. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('listAll', 'list', 'listDomain', 'add', 'remove')][string]$Operation,
        [string]$EnrollmentServer,
        [string]$Domain
    )

    $base = @('--truesso', '--environment')
    if ($Operation -eq 'listAll') { return $base + @('--list', '--enrollmentServers') }

    Assert-IcFqdn -Value $EnrollmentServer -What 'The enrollment server'
    switch ($Operation) {
        'list' { return $base + @('--list', '--enrollmentServer', $EnrollmentServer) }
        'listDomain' {
            Assert-IcFqdn -Value $Domain -What 'The domain'
            return $base + @('--list', '--enrollmentServer', $EnrollmentServer, '--domain', $Domain)
        }
        'add' { return $base + @('--add', '--enrollmentServer', $EnrollmentServer) }
        'remove' { return $base + @('--remove', '--enrollmentServer', $EnrollmentServer) }
    }
}

function Get-IcVdmUtilConnectorArgument {
    <#
      --truesso connectors: list, create, edit and delete. The create form is
      the one in "Configure Horizon Connection Server for True SSO"; the
      connector command table leaves it out.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('list', 'create', 'edit', 'delete')][string]$Operation,
        [string]$Domain,
        [string]$Template,
        [string]$Mode,
        [string]$PrimaryEnrollmentServer,
        [string]$SecondaryEnrollmentServer,
        [string[]]$CertificateServer = @(),
        [switch]$Detailed
    )

    if ($Operation -eq 'list') {
        $list = @('--truesso', '--list', '--connector')
        if ($Detailed) { $list += '--verbose' }
        return $list
    }

    Assert-IcFqdn -Value $Domain -What 'The connector domain'
    if ($Operation -eq 'delete') { return @('--truesso', '--delete', '--connector', '--domain', $Domain) }

    if ($Mode -and $Mode -notin @('enabled', 'disabled')) { throw "--mode is enabled or disabled, not '$Mode'." }
    if ($PrimaryEnrollmentServer) { Assert-IcFqdn -Value $PrimaryEnrollmentServer -What 'The primary enrollment server' }
    if ($SecondaryEnrollmentServer) { Assert-IcFqdn -Value $SecondaryEnrollmentServer -What 'The secondary enrollment server' }
    $cas = @($CertificateServer | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
    foreach ($ca in $cas) {
        if ($ca -match ',') { throw "A certificate authority name cannot contain a comma: '$ca'" }
    }

    if ($Operation -eq 'create') {
        if (-not $Template) { throw 'A new connector needs the certificate template name (--template).' }
        if (-not $PrimaryEnrollmentServer) { throw 'A new connector needs a primary enrollment server (--primaryEnrollmentServer).' }
        if ($cas.Count -eq 0) { throw 'A new connector needs at least one certificate authority common name (--certificateServer).' }
        if (-not $Mode) { throw 'A new connector needs --mode enabled or disabled.' }
        $list = @('--truesso', '--create', '--connector', '--domain', $Domain, '--template', $Template,
                  '--primaryEnrollmentServer', $PrimaryEnrollmentServer)
        if ($SecondaryEnrollmentServer) { $list += @('--secondaryEnrollmentServer', $SecondaryEnrollmentServer) }
        $list += @('--certificateServer', ($cas -join ','), '--mode', $Mode.ToLowerInvariant())
        return $list
    }

    $list = @('--truesso', '--connector', '--domain', $Domain, '--edit')
    if ($Template) { $list += @('--template', $Template) }
    if ($Mode) { $list += @('--mode', $Mode.ToLowerInvariant()) }
    if ($PrimaryEnrollmentServer) { $list += @('--primaryEnrollmentServer', $PrimaryEnrollmentServer) }
    if ($SecondaryEnrollmentServer) { $list += @('--secondaryEnrollmentServer', $SecondaryEnrollmentServer) }
    if ($cas.Count -gt 0) { $list += @('--certificateServer', ($cas -join ',')) }
    if ($list.Count -eq 5) { throw 'Nothing to change: give at least one connector setting to edit.' }
    return $list
}

function Get-IcVdmUtilAuthenticatorArgument {
    <# --truesso SAML authenticators: list, show one, set the True SSO mode. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('list', 'show', 'edit')][string]$Operation,
        [string]$Name,
        [string]$TrueSsoMode,
        [switch]$Detailed
    )

    if ($Operation -eq 'list') {
        $list = @('--truesso', '--list', '--authenticator')
        if ($Detailed) { $list += '--verbose' }
        return $list
    }

    if (-not $Name -or -not $Name.Trim()) { throw 'Give the authenticator''s label, as the list shows it (--name).' }
    if ($Operation -eq 'show') { return @('--truesso', '--list', '--authenticator', '--name', $Name) }

    if ($TrueSsoMode -notin @('ENABLED', 'ALWAYS', 'DISABLED')) { throw "--truessoMode is ENABLED, ALWAYS or DISABLED, not '$TrueSsoMode'." }
    return @('--truesso', '--edit', '--authenticator', '--name', $Name, '--truessoMode', $TrueSsoMode.ToUpperInvariant())
}

function Get-IcVdmUtilUrlSettingArgument {
    <# URL content redirection settings: every --*URLSetting command. #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('list', 'read', 'create', 'update', 'delete', 'enable', 'disable', 'addUser', 'addGroup', 'removeUser', 'removeGroup')]
        [string]$Operation,
        [string]$SettingName,
        [string]$Scope,
        [string]$Description,
        [string]$UrlScheme,
        [string]$EntitledApplication,
        [string]$EntitledDesktop,
        [string]$AgentUrlPattern,
        [string]$UserName,
        [string]$GroupName
    )

    if ($Operation -eq 'list') { return @('--listURLSetting') }
    if (-not $SettingName -or $SettingName -match '\s') { throw "--urlSettingName takes the setting's name, without spaces: '$SettingName'" }
    $name = @('--urlSettingName', $SettingName)

    switch ($Operation) {
        'read' { return @('--readURLSetting') + $name }
        'delete' { return @('--deleteURLSetting') + $name }
        'enable' { return @('--enableURLSetting') + $name }
        'disable' { return @('--disableURLSetting') + $name }
        'addUser' {
            Assert-IcDomainPrincipal -Value $UserName -What 'The user'
            return @('--addUserURLSetting') + $name + @('--userName', $UserName)
        }
        'addGroup' {
            Assert-IcDomainPrincipal -Value $GroupName -What 'The group'
            return @('--addGroupURLSetting') + $name + @('--groupName', $GroupName)
        }
        'removeUser' {
            Assert-IcDomainPrincipal -Value $UserName -What 'The user'
            return @('--removeUserURLSetting') + $name + @('--userName', $UserName)
        }
        # The published syntax takes --userGroup here, where the add form takes --groupName.
        'removeGroup' {
            Assert-IcDomainPrincipal -Value $GroupName -What 'The group'
            return @('--removeGroupURLSetting') + $name + @('--userGroup', $GroupName)
        }
    }

    if ($Scope -and $Scope -notin @('LOCAL', 'GLOBAL')) { throw "--urlRedirectionScope is LOCAL or GLOBAL, not '$Scope'." }
    if ($Operation -eq 'create' -and -not $Scope) { throw 'A new URL content redirection setting needs --urlRedirectionScope LOCAL or GLOBAL.' }
    if ($EntitledApplication -and $EntitledDesktop) { throw '--entitledApplication and --entitledDesktop cannot be used together.' }
    if ($Description) { Assert-IcCpaDescription -Value $Description }
    if ($UrlScheme -and $UrlScheme -notmatch (Get-IcPattern -Name 'UrlScheme')) {
        throw "--urlScheme takes a scheme name such as http, https, mailto or callto: '$UrlScheme'"
    }

    $verb = if ($Operation -eq 'create') { '--createURLSetting' } else { '--updateURLSetting' }
    $list = @($verb) + $name
    if ($Scope) { $list += @('--urlRedirectionScope', $Scope.ToUpperInvariant()) }
    if ($Description) { $list += @('--description', $Description) }
    if ($UrlScheme) { $list += @('--urlScheme', $UrlScheme.ToLowerInvariant()) }
    if ($EntitledApplication) { $list += @('--entitledApplication', $EntitledApplication) }
    if ($EntitledDesktop) { $list += @('--entitledDesktop', $EntitledDesktop) }
    if ($AgentUrlPattern) { $list += @('--agentURLPattern', $AgentUrlPattern) }
    if ($Operation -eq 'update' -and $list.Count -eq 3) { throw 'Nothing to change: give at least one option to update.' }
    return $list
}

function Invoke-IcVdmUtil {
    <# Classify a vdmutil command, pick its confirmation phrase, and run it through the shared runner. #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string[]]$ArgumentList,
        [Parameter(Mandatory)][string[]]$AuthArgument,
        [string]$Target,
        [string]$Impact = ''
    )

    $words = @($ArgumentList | Where-Object { $_ -match '^--[A-Za-z]+$' -and $_ -ne '--verbose' } | Select-Object -First 3)
    $params = @{
        Tool         = 'vdmutil.cmd'
        ArgumentList = $ArgumentList
        AuthArgument = $AuthArgument
        StateChange  = [bool](Test-IcVdmUtilStateChange -ArgumentList $ArgumentList)
        Label        = ('vdmutil_' + ((@($words | ForEach-Object { $_.Substring(2) }) -join '_').ToLowerInvariant()))
        Target       = $Target
        Impact       = $Impact
        Phrase       = (Get-IcVdmUtilConfirmPhrase -ArgumentList $ArgumentList)
    }
    return (Invoke-IcAdminCli @params)
}

#endregion

#region ---- PRIVATE\IcVdmUtilMenu.ps1 ---------------------------------------

<#
  vdmutil sub-menus: True SSO enrollment servers, connectors and
  authenticators, and URL content redirection settings. Each collects the
  answers for one documented command and hands them to Invoke-IcVdmUtil.
  Builders throw on an invalid combination; Invoke-IcTask catches that and
  records a Fail result.
#>

function Invoke-IcVdmUtilEnrollment {
    <# List, add and remove True SSO enrollment servers. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'vdmutil: True SSO enrollment servers' -Lines @(
        ' 1  List enrollment servers                 --environment --list --enrollmentServers'
        ' 2  Show one enrollment server              --environment --list --enrollmentServer'
        ' 3  Show one server for one domain          --environment --list --enrollmentServer --domain'
        ' 4  Add an enrollment server                --environment --add     [changes state]'
        ' 5  Remove an enrollment server             --environment --remove  [destructive]'
    )
    $ops = @{ '1' = 'listAll'; '2' = 'list'; '3' = 'listDomain'; '4' = 'add'; '5' = 'remove' }
    if (-not $ops.ContainsKey($choice)) { return }
    $op = $ops[$choice]

    Invoke-IcTask -Name "VdmUtil_enrollment_$op" -Body {
        $p = @{ Operation = $op }
        if ($op -ne 'listAll') {
            $p.EnrollmentServer = Read-IcLine -Prompt 'Enrollment server FQDN' -Pattern (Get-IcPattern -Name 'Fqdn') `
                                              -PatternHelp 'Enter a fully qualified name such as es01.corp.example.com.'
        }
        if ($op -eq 'listDomain') {
            $p.Domain = Read-IcLine -Prompt 'Domain FQDN' -Pattern (Get-IcPattern -Name 'Fqdn') -PatternHelp 'Enter a DNS domain name.'
        }
        $impact = if ($op -eq 'remove') { 'Connectors that use this enrollment server stop issuing True SSO certificates through it.' } else { '' }
        Invoke-IcVdmUtil -ArgumentList @(Get-IcVdmUtilEnrollmentArgument @p) -AuthArgument $AuthArgument `
                         -Target "$($p.EnrollmentServer)" -Impact $impact | Out-Null
    }
}

function Invoke-IcVdmUtilConnector {
    <# List, create, edit and delete True SSO connectors (one per domain). #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'vdmutil: True SSO connectors' -Lines @(
        ' 1  List connectors                         --list --connector'
        ' 2  List connectors with details            --list --connector --verbose'
        ' 3  Create a connector for a domain         --create --connector  [changes state]'
        ' 4  Edit a connector                        --connector --edit   [changes state]'
        ' 5  Delete a connector                      --delete --connector [destructive]'
    )
    $ops = @{ '1' = 'list'; '2' = 'listDetailed'; '3' = 'create'; '4' = 'edit'; '5' = 'delete' }
    if (-not $ops.ContainsKey($choice)) { return }
    $op = $ops[$choice]

    Invoke-IcTask -Name "VdmUtil_connector_$op" -Body {
        if ($op -in @('list', 'listDetailed')) {
            $argList = @(Get-IcVdmUtilConnectorArgument -Operation list -Detailed:($op -eq 'listDetailed'))
            Invoke-IcVdmUtil -ArgumentList $argList -AuthArgument $AuthArgument | Out-Null
            return
        }

        $fqdn = Get-IcPattern -Name 'Fqdn'
        $p = @{
            Operation = $op
            Domain    = (Read-IcLine -Prompt 'Domain FQDN' -Pattern $fqdn -PatternHelp 'Enter a DNS domain name such as corp.example.com.')
        }
        if ($op -ne 'delete') {
            $new = $op -eq 'create'
            if (-not $new) { Write-Host '  Press Enter to leave a setting unchanged.' -ForegroundColor Gray }
            $p.Template = Read-IcLine -Prompt 'Certificate template name' -AllowEmpty:(-not $new)
            $p.PrimaryEnrollmentServer = Read-IcLine -Prompt 'Primary enrollment server FQDN' -AllowEmpty:(-not $new) `
                                                     -Pattern $fqdn -PatternHelp 'Enter a fully qualified name.'
            $p.SecondaryEnrollmentServer = Read-IcLine -Prompt 'Secondary enrollment server FQDN (Enter for none)' -AllowEmpty `
                                                       -Pattern $fqdn -PatternHelp 'Enter a fully qualified name.'
            $cas = Read-IcLine -Prompt 'Certificate authority common name(s), comma-separated' -AllowEmpty:(-not $new)
            $p.CertificateServer = @($cas -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
            $p.Mode = Read-IcAdminCliChoice -Prompt 'Mode' -Allowed @('enabled', 'disabled') -Default $(if ($new) { 'enabled' } else { '' }) -AllowEmpty:(-not $new)
        }
        $impact = if ($op -eq 'delete') { 'True SSO stops for users of this domain.' } else { '' }
        Invoke-IcVdmUtil -ArgumentList @(Get-IcVdmUtilConnectorArgument @p) -AuthArgument $AuthArgument `
                         -Target $p.Domain -Impact $impact | Out-Null
    }
}

function Invoke-IcVdmUtilAuthenticator {
    <# List SAML authenticators and set their True SSO mode. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'vdmutil: True SSO authenticators' -Lines @(
        ' 1  List authenticators                     --list --authenticator'
        ' 2  List authenticators with details        --list --authenticator --verbose'
        ' 3  Show one authenticator                  --list --authenticator --name'
        ' 4  Set an authenticator''s True SSO mode    --edit --authenticator --truessoMode  [changes state]'
    )
    $ops = @{ '1' = 'list'; '2' = 'listDetailed'; '3' = 'show'; '4' = 'edit' }
    if (-not $ops.ContainsKey($choice)) { return }
    $op = $ops[$choice]

    Invoke-IcTask -Name "VdmUtil_authenticator_$op" -Body {
        if ($op -in @('list', 'listDetailed')) {
            $argList = @(Get-IcVdmUtilAuthenticatorArgument -Operation list -Detailed:($op -eq 'listDetailed'))
            Invoke-IcVdmUtil -ArgumentList $argList -AuthArgument $AuthArgument | Out-Null
            return
        }
        $p = @{ Operation = $op; Name = (Read-IcLine -Prompt 'Authenticator label, as the list shows it') }
        $impact = ''
        if ($op -eq 'edit') {
            Write-Host '  ENABLED: True SSO when the identity provider sends no password.' -ForegroundColor Gray
            Write-Host '  ALWAYS: True SSO even when a password is available. DISABLED: off.' -ForegroundColor Gray
            $p.TrueSsoMode = Read-IcAdminCliChoice -Prompt 'True SSO mode' -Allowed @('ENABLED', 'ALWAYS', 'DISABLED')
            $impact = "Sets True SSO to $($p.TrueSsoMode) for users signing in through this authenticator."
        }
        Invoke-IcVdmUtil -ArgumentList @(Get-IcVdmUtilAuthenticatorArgument @p) -AuthArgument $AuthArgument `
                         -Target $p.Name -Impact $impact | Out-Null
    }
}

function Invoke-IcVdmUtilUrlSetting {
    <# URL content redirection settings. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$AuthArgument)

    $choice = Read-IcAdminCliPick -Title 'vdmutil: URL content redirection' -Lines @(
        ' 1  List settings                           --listURLSetting'
        ' 2  Show one setting                        --readURLSetting'
        ' 3  Create a setting                        --createURLSetting       [changes state]'
        ' 4  Update a setting                        --updateURLSetting       [changes state]'
        ' 5  Enable a setting                        --enableURLSetting       [changes state]'
        ' 6  Disable a setting                       --disableURLSetting      [changes state]'
        ' 7  Delete a setting                        --deleteURLSetting       [destructive]'
        ' 8  Assign a user                           --addUserURLSetting      [changes state]'
        ' 9  Assign a group                          --addGroupURLSetting     [changes state]'
        '10  Unassign a user                         --removeUserURLSetting   [changes state]'
        '11  Unassign a group                        --removeGroupURLSetting  [changes state]'
    )
    $ops = @{
        '1'  = 'list'
        '2'  = 'read'
        '3'  = 'create'
        '4'  = 'update'
        '5'  = 'enable'
        '6'  = 'disable'
        '7'  = 'delete'
        '8'  = 'addUser'
        '9'  = 'addGroup'
        '10' = 'removeUser'
        '11' = 'removeGroup'
    }
    if (-not $ops.ContainsKey($choice)) { return }
    $op = $ops[$choice]

    Invoke-IcTask -Name "VdmUtil_urlsetting_$op" -Body {
        $p = @{ Operation = $op }
        if ($op -ne 'list') {
            $p.SettingName = Read-IcLine -Prompt 'Setting name (no spaces)' -Pattern '^\S+$' -PatternHelp 'Setting names contain no spaces.'
        }
        switch -Regex ($op) {
            '^(addUser|removeUser)$' { $p.UserName = Read-IcAdminCliPrincipal -Kind User }
            '^(addGroup|removeGroup)$' { $p.GroupName = Read-IcAdminCliPrincipal -Kind Group }
            '^(create|update)$' {
                $new = $op -eq 'create'
                if (-not $new) { Write-Host '  Press Enter to leave a setting unchanged.' -ForegroundColor Gray }
                $p.Scope = Read-IcAdminCliChoice -Prompt 'Redirection scope' -Allowed @('LOCAL', 'GLOBAL') `
                                                 -Default $(if ($new) { 'LOCAL' } else { '' }) -AllowEmpty:(-not $new)
                $p.Description = Read-IcLine -Prompt 'Description (Enter for none)' -AllowEmpty
                $p.UrlScheme = Read-IcLine -Prompt 'URL scheme, such as http or https (Enter for none)' -AllowEmpty `
                                           -Pattern (Get-IcPattern -Name 'UrlScheme') -PatternHelp 'Enter a scheme name such as http.'
                switch (Read-IcAdminCliChoice -Prompt 'Open matching URLs in' -Allowed @('application', 'desktop') -AllowEmpty) {
                    'application' { $p.EntitledApplication = Read-IcLine -Prompt 'Global application entitlement name' }
                    'desktop' { $p.EntitledDesktop = Read-IcLine -Prompt 'Global desktop entitlement name' }
                }
                $p.AgentUrlPattern = Read-IcLine -Prompt 'Agent URL pattern, such as *.example.com (Enter for none)' -AllowEmpty
            }
        }
        $impact = if ($op -eq 'delete') { 'Users assigned to this setting stop having URLs redirected by it.' } else { '' }
        Invoke-IcVdmUtil -ArgumentList @(Get-IcVdmUtilUrlSettingArgument @p) -AuthArgument $AuthArgument `
                         -Target "$($p.SettingName)" -Impact $impact | Out-Null
    }
}

function Show-IcVdmUtilNotes {
    <# Authentication, safety and documentation quirks for the vdmutil menu. #>
    [CmdletBinding()] param()

    $lines = @(
        ''
        '  vdmutil notes'
        '  ------------------------------------------------------------------'
        '  * Sign-in is --authAs <user> --authDomain <domain> --authPassword "*".'
        '    vdmutil asks for the password; it never passes through this toolkit.'
        '    K changes the account.'
        '  * Runs are attached to the console, so vdmutil output is not saved to'
        '    the results folder. The process log records the command and exit code.'
        '  * State changes ask for a typed phrase (DELETE, REMOVE or YES) and are'
        '    skipped under -DryRun.'
        '  * Set up True SSO in order: enrollment servers, then a connector per'
        '    domain, then the SAML authenticator mode.'
        '  * The published syntax unassigns a group from a URL setting with'
        '    --userGroup, not --groupName. If vdmutil rejects it on your build,'
        '    run "vdmutil --help" from the raw tool runner (13).'
        ''
    )
    foreach ($l in $lines) { Write-Host $l -ForegroundColor Gray }
}

#endregion

#region ---- PUBLIC\Invoke-IcAdamBackup.ps1 ----------------------------------

function Invoke-IcAdamBackup {
    <#
      Export the Horizon ADAM/LDAP configuration with vdmexport.exe.
      Always do this before any repair or delete operation.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'AdamBackup' -Body {
        if (-not $script:Ctx.Tools.ContainsKey('vdmexport.exe')) {
            Write-IcLog 'vdmexport.exe not found - cannot back up the ADAM database.' -Level ERROR
            Write-IcResult -Item 'ADAM backup' -Status Fail -Detail 'vdmexport.exe missing' | Out-Null
            return
        }

        $file = Join-Path $script:Ctx.Dirs.Exports ('adam-backup_{0}_{1}.ldf' -f $env:COMPUTERNAME, $script:Ctx.Stamp)
        Write-IcLog "Exporting the Horizon LDAP (ADAM) configuration to:" -Level INFO
        Write-IcLog "  $file" -Level INFO

        if ($script:Ctx.DryRun) {
            Write-IcLog "[DRY-RUN] would run vdmexport.exe -f `"$file`"" -Level WARN
            Write-IcResult -Item 'ADAM backup' -Status DryRun -Detail $file | Out-Null
            return
        }

        $res = Invoke-IcTool -Label 'vdmexport' -FilePath $script:Ctx.Tools['vdmexport.exe'] -ArgumentList @('-f', $file)

        if ($res.Succeeded -and (Test-Path -LiteralPath $file)) {
            $sizeKb = [math]::Round((Get-Item -LiteralPath $file).Length / 1KB, 1)
            if ($sizeKb -lt 1) {
                Write-IcLog "Backup file is suspiciously small ($sizeKb KB) - check $($res.LogPath)" -Level WARN
                Write-IcResult -Item 'ADAM backup' -Status Warn -Detail "$file ($sizeKb KB)" | Out-Null
            } else {
                Write-IcLog "ADAM backup written: $sizeKb KB" -Level OK
                Write-IcResult -Item 'ADAM backup' -Status Pass -Detail "$file ($sizeKb KB)" | Out-Null
            }
            Write-IcLog 'The export is encrypted with the data recovery password (vdmexport default).' -Level INFO
            Write-IcLog 'Restore is a full LDAP restore: vdmimport -d -p <data recovery password> -f <file> > <decrypted>.LDF, then vdmimport -f <decrypted>.LDF, inside the Omnissa restore procedure (see RUNNING.md).' -Level INFO
        } else {
            Write-IcLog "vdmexport failed (exit $($res.ExitCode)). vdmexport needs the Administrators or Administrators (Read only) role on the root access group; see $($res.LogPath)." -Level ERROR
            Write-IcResult -Item 'ADAM backup' -Status Fail -Detail "exit $($res.ExitCode); log $($res.LogPath)" | Out-Null
        }
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcApiInventory.ps1 --------------------------------

function Invoke-IcApiInventory {
    <#
      Pull pods, pools, machines and component health from the REST API, write
      CSV/JSON reports, and single out the machines that need attention.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'ApiInventory' -Body {
        if (-not (Connect-IcHorizonApi)) { return }

        try {
            # --- component health -------------------------------------------
            $cs = Invoke-IcApiGet -PathTemplate 'monitor/{v}/connection-servers' -Versions @('v2','v1','v3') -NoPaging
            foreach ($s in $cs) {
                $name   = Get-IcProp $s @('name','id') 'unknown'
                $status = Get-IcProp $s @('status','state') 'unknown'
                $lvl    = if ($status -match (Get-IcPattern -Name 'HealthyState')) { 'OK' } else { 'WARN' }
                Write-IcLog ("connection server {0,-28} {1}" -f $name, $status) -Level $lvl
                Write-IcResult -Item "connection server: $name" -Status $(if ($lvl -eq 'OK') { 'Pass' } else { 'Warn' }) -Detail "status=$status" | Out-Null
            }

            $vcs = Invoke-IcApiGet -PathTemplate 'monitor/{v}/virtual-centers' -Versions @('v2','v1','v3') -NoPaging
            foreach ($v in $vcs) {
                $name   = Get-IcProp $v @('name','id') 'unknown'
                $status = Get-IcProp $v @('status','state') 'unknown'
                $lvl    = if ($status -match (Get-IcPattern -Name 'HealthyVcState')) { 'OK' } else { 'WARN' }
                Write-IcLog ("vCenter {0,-35} {1}" -f $name, $status) -Level $lvl
                Write-IcResult -Item "vCenter: $name" -Status $(if ($lvl -eq 'OK') { 'Pass' } else { 'Warn' }) -Detail "status=$status" | Out-Null
            }

            # --- pools -------------------------------------------------------
            $pools = Invoke-IcApiGet -PathTemplate 'inventory/{v}/desktop-pools' -Versions @('v6','v5','v4','v3','v2','v1')
            $poolRows = foreach ($p in $pools) {
                [pscustomobject]@{
                    Id             = Get-IcProp $p @('id')
                    Name           = Get-IcProp $p @('name','display_name')
                    DisplayName    = Get-IcProp $p @('display_name','name')
                    Type           = Get-IcProp $p @('type','desktop_pool_type')
                    Source         = Get-IcProp $p @('source','supported_display_protocols_source')
                    Enabled        = Get-IcProp $p @('enabled') 'n/a'
                    Provisioning   = Get-IcProp $p @('provisioning_enabled','enable_provisioning') 'n/a'
                    ImageState     = Get-IcProp $p @('pending_image_state','image_state') ''
                    AccessGroup    = Get-IcProp $p @('access_group_id','access_group') ''
                }
            }
            $poolRows = @($poolRows)
            if ($poolRows.Count -gt 0) {
                $csv = Join-Path $script:Ctx.Dirs.Results ('api-pools_{0}.csv' -f $script:Ctx.Stamp)
                $poolRows | Sort-Object Name | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding utf8
                Write-IcLog "$($poolRows.Count) desktop pool(s) -> $csv" -Level OK
                Write-IcResult -Item 'desktop pools' -Status Info -Detail "$($poolRows.Count) -> $csv" | Out-Null

                $disabled = @($poolRows | Where-Object { "$($_.Enabled)" -eq 'False' -or "$($_.Provisioning)" -eq 'False' })
                foreach ($d in $disabled) {
                    Write-IcLog "pool '$($d.Name)' enabled=$($d.Enabled) provisioning=$($d.Provisioning)" -Level WARN
                    Write-IcResult -Item "pool: $($d.Name)" -Status Warn -Detail "enabled=$($d.Enabled) provisioning=$($d.Provisioning)" | Out-Null
                }
            } else {
                Write-IcLog 'No desktop pools returned.' -Level WARN
            }

            # --- machines ----------------------------------------------------
            $machines = Invoke-IcApiGet -PathTemplate 'inventory/{v}/machines' -Versions @('v3','v2','v1','v4','v5')
            $poolById = @{}
            foreach ($p in $poolRows) { if ($p.Id) { $poolById[[string]$p.Id] = $p.Name } }

            $machineRows = foreach ($m in $machines) {
                $poolId = [string](Get-IcProp $m @('desktop_pool_id','pool_id'))
                [pscustomobject]@{
                    Name        = Get-IcProp $m @('name','machine_name','dns_name')
                    State       = Get-IcProp $m @('state','operation_state')
                    PoolId      = $poolId
                    PoolName    = if ($poolId -and $poolById.ContainsKey($poolId)) { $poolById[$poolId] } else { '' }
                    User        = Get-IcProp $m @('user_id','assigned_user_id','session_user_id')
                    AgentVersion= Get-IcProp $m @('agent_version')
                    Type        = Get-IcProp $m @('type','managed_machine_type')
                    Id          = Get-IcProp $m @('id')
                }
            }
            $machineRows = @($machineRows)

            if ($machineRows.Count -gt 0) {
                $csv = Join-Path $script:Ctx.Dirs.Results ('api-machines_{0}.csv' -f $script:Ctx.Stamp)
                $machineRows | Sort-Object Name | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding utf8
                Write-IcLog "$($machineRows.Count) machine(s) -> $csv" -Level OK

                Write-Host ''
                Write-Host '    Machines by state' -ForegroundColor White
                Write-Host ('    ' + ('-' * 60)) -ForegroundColor DarkGray
                foreach ($g in ($machineRows | Group-Object State | Sort-Object Count -Descending)) {
                    $bad = $g.Name -match (Get-IcPattern -Name 'ProblemStateGroup')
                    Write-Host ('    {0,-40} {1,5}' -f $g.Name, $g.Count) -ForegroundColor $(if ($bad) { 'Yellow' } else { 'Green' })
                    Write-IcResult -Item "machine state: $($g.Name)" -Status $(if ($bad) { 'Warn' } else { 'Info' }) -Detail "$($g.Count) machine(s)" | Out-Null
                }

                $problem = @($machineRows | Where-Object {
                    $_.State -match (Get-IcPattern -Name 'ProblemMachineState')
                })

                if ($problem.Count -gt 0) {
                    $pcsv = Join-Path $script:Ctx.Dirs.Results ('api-problem-machines_{0}.csv' -f $script:Ctx.Stamp)
                    $ptxt = Join-Path $script:Ctx.Dirs.Results ('api-problem-machines_{0}.txt' -f $script:Ctx.Stamp)
                    $problem | Sort-Object PoolName, Name | Export-Csv -LiteralPath $pcsv -NoTypeInformation -Encoding utf8
                    $problem | ForEach-Object { $_.Name } | Set-Content -LiteralPath $ptxt -Encoding utf8

                    Write-Host ''
                    Write-IcLog "$($problem.Count) machine(s) need attention:" -Level WARN
                    foreach ($m in ($problem | Select-Object -First 25)) {
                        Write-IcLog ('  {0,-34} {1,-28} {2}' -f $m.Name, $m.State, $m.PoolName) -Level INFO
                    }
                    if ($problem.Count -gt 25) { Write-IcLog "  ... and $($problem.Count - 25) more (see the CSV)" -Level INFO }

                    Write-IcResult -Item 'problem machines' -Status Warn -Detail "$($problem.Count) -> $pcsv" | Out-Null
                    Write-Host ''
                    Write-IcLog "Name-only list for bulk repair: $ptxt" -Level INFO
                    Write-IcLog "Feed it to menu item 10 -> 8 (remove MANY machines from a list) after a --scanMachines pass." -Level INFO

                    $deleting = @($problem | Where-Object { $_.State -match (Get-IcPattern -Name 'DeletingState') })
                    if ($deleting.Count -gt 0) {
                        Write-IcLog "$($deleting.Count) of those are stuck in the Deleting state. --scanMachines does NOT remove machines in that state." -Level WARN
                        Write-IcLog 'Deal with them from the vCenter side first: menu item 12 (orphan report), then iccleanup (items 5-7) for the internal cp-* objects.' -Level INFO
                    }
                } else {
                    Write-IcLog 'No machines in an error or transitional state.' -Level OK
                    Write-IcResult -Item 'problem machines' -Status Pass -Detail 'none' | Out-Null
                }

                # ADAM vs API cross-check: a strong hint at database drift.
                $ldapCsv = Get-ChildItem -LiteralPath $script:Ctx.Dirs.Results -Filter 'ldap-machines_*.csv' -ErrorAction SilentlyContinue |
                           Sort-Object LastWriteTime -Descending | Select-Object -First 1
                if ($ldapCsv) {
                    $ldapCount = @(Import-Csv -LiteralPath $ldapCsv.FullName).Count
                    $delta = $ldapCount - $machineRows.Count
                    $lvl = if ([math]::Abs($delta) -gt 0) { 'WARN' } else { 'OK' }
                    Write-IcLog "ADAM pae-VM entries: $ldapCount, API machines: $($machineRows.Count), difference: $delta" -Level $lvl
                    Write-IcResult -Item 'ADAM vs API machine count' -Status $(if ($lvl -eq 'OK') { 'Pass' } else { 'Warn' }) `
                                   -Detail "ldap=$ldapCount api=$($machineRows.Count) delta=$delta" | Out-Null
                }
            } else {
                Write-IcLog 'No machines returned by the API.' -Level WARN
            }

            # --- farms and sessions -----------------------------------------
            $farms = Invoke-IcApiGet -PathTemplate 'inventory/{v}/farms' -Versions @('v3','v2','v1')
            if ($farms.Count -gt 0) {
                Write-IcLog "$($farms.Count) RDS farm(s)" -Level INFO
                Write-IcResult -Item 'RDS farms' -Status Info -Detail "$($farms.Count)" | Out-Null
            }

            $sessions = Invoke-IcApiGet -PathTemplate 'inventory/{v}/sessions' -Versions @('v2','v1','v3')
            if ($sessions.Count -gt 0) {
                Write-IcLog "$($sessions.Count) active session(s)" -Level INFO
                Write-IcResult -Item 'active sessions' -Status Info -Detail "$($sessions.Count)" | Out-Null
                Write-IcLog 'Consider running destructive maintenance outside business hours while sessions are live.' -Level WARN
            }

            # --- raw json snapshot -------------------------------------------
            $json = Join-Path $script:Ctx.Dirs.Results ('api-inventory_{0}.json' -f $script:Ctx.Stamp)
            [pscustomobject]@{
                CapturedAt        = (Get-Date).ToString('u')
                Server            = $script:Ctx.Api.Server
                ConnectionServers = $cs
                VirtualCenters    = $vcs
                Pools             = $poolRows
                Machines          = $machineRows
                FarmCount         = $farms.Count
                SessionCount      = $sessions.Count
            } | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $json -Encoding utf8
            Write-IcLog "Full inventory snapshot: $json" -Level OK
        } finally {
            Disconnect-IcHorizonApi
        }
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcCleanupInteractive.ps1 --------------------------

function Invoke-IcCleanupInteractive {
    <#
      Launch iccleanup.cmd with stdin still attached to the console, so the
      password prompt and the interactive list/delete session work normally
      while every line of output is captured to a process log.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'IcCleanup-Interactive' -Body {
        if (-not $script:Ctx.Tools.ContainsKey('iccleanup.cmd')) {
            Write-IcLog 'iccleanup.cmd not found in the tools folder.' -Level ERROR
            Write-IcResult -Item 'iccleanup' -Status Fail -Detail 'utility missing' | Out-Null
            return
        }

        Show-IcCleanupGuidance
        $argList = Get-IcVcArgumentList -ToolName 'iccleanup.cmd'

        Write-Host ''
        Write-IcLog 'In-session commands (Omnissa Instant-Clone Maintenance Utilities guide):' -Level INFO
        Write-IcLog '  list                  internal VM groups with index numbers' -Level INFO
        Write-IcLog '  list --detect         only groups with a missing priming tag or snapshot' -Level INFO
        Write-IcLog '  delete -I <n>         unprotect and delete the group at that index' -Level INFO
        Write-IcLog '  unprotect -I <n>      clear protection without deleting' -Level INFO
        Write-IcLog '  output -F <file>      write the listing to a disk file' -Level INFO
        Write-IcLog '  back                  leave the post-list context' -Level INFO
        Write-IcLog '  exit                  log out of vCenter and quit the utility' -Level INFO
        Write-IcLog 'Run list BEFORE using -I: at the top level -I means --includeFolders, not --index.' -Level WARN
        Write-IcLog 'Each command also accepts -h / --help for its own options.' -Level INFO
        Write-Host ''
        Write-IcLog 'The vCenter password prompt comes from the utility itself; type it at the prompt.' -Level INFO
        Write-IcLog 'Output is buffered through PowerShell, so a prompt can appear a moment late - type anyway.' -Level WARN

        if ($script:Ctx.DryRun) {
            Write-IcLog ('[DRY-RUN] would run: iccleanup.cmd ' + ($argList -join ' ')) -Level WARN
            Write-IcResult -Item 'iccleanup interactive' -Status DryRun -Detail ($argList -join ' ') | Out-Null
            return
        }

        if (-not (Read-IcYesNo -Prompt 'Launch iccleanup.cmd now?' -Default $true)) { return }

        $res = Invoke-IcTool -Label 'iccleanup_interactive' -FilePath $script:Ctx.Tools['iccleanup.cmd'] -ArgumentList $argList

        $status = if ($res.Succeeded) { 'Pass' } else { 'Fail' }
        Write-IcResult -Item 'iccleanup interactive session' -Status $status -Detail "exit $($res.ExitCode); log $($res.LogPath)" | Out-Null

        if ($res.OutputText -match (Get-IcPattern -Name 'AuthFailure')) {
            Write-IcLog 'The utility reported an authentication failure - check the vCenter user, domain form and password.' -Level ERROR
        }
        if ($res.OutputText -match (Get-IcPattern -Name 'CertFailure')) {
            Write-IcLog 'Certificate validation failed - re-run and answer yes to skipping certificate verification.' -Level WARN
        }
        if ($res.OutputText -match '(?i)delete') {
            Write-IcLog 'Deletions appear in the process log. Verify in vCenter that the objects are gone.' -Level INFO
        }
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcCleanupScripted.ps1 -----------------------------

function Invoke-IcCleanupScripted {
    <#
      Drive iccleanup.cmd unattended: the password and a command sequence are
      piped to its stdin and the whole conversation is captured. Useful for a
      repeatable "list only" inventory; the utility may still insist on a real
      console for the password, in which case fall back to the interactive mode.
    #>
    [CmdletBinding()]
    param([switch]$ListOnly)

    $taskName = if ($ListOnly) { 'IcCleanup-List' } else { 'IcCleanup-Scripted' }

    Invoke-IcTask -Name $taskName -Body {
        if (-not $script:Ctx.Tools.ContainsKey('iccleanup.cmd')) {
            Write-IcLog 'iccleanup.cmd not found in the tools folder.' -Level ERROR
            return
        }

        $argList = Get-IcVcArgumentList -ToolName 'iccleanup.cmd'

        $commands = [System.Collections.Generic.List[string]]::new()
        # 'list' moves the utility into the post-list context, which is the only
        # place --index and 'output' are valid. --detect narrows the listing to
        # the groups whose priming tag or snapshot is missing - the orphan shortlist.
        $detect = Read-IcYesNo -Prompt 'Use --detect (list ONLY groups with a missing priming tag or snapshot)?' -Default $false
        $commands.Add($(if ($detect) { 'list --detect' } else { 'list' }))

        # Have the utility write its own group listing to disk - more reliable
        # than scraping the console conversation.
        $groupFile = Join-Path $script:Ctx.Dirs.Results ('iccleanup-groups_{0}.txt' -f $script:Ctx.Stamp)
        $commands.Add('output -F "' + $groupFile + '"')

        if (-not $ListOnly) {
            Write-IcLog 'Enter the utility commands to send, one per line. Blank line ends input.' -Level INFO
            Write-IcLog 'You will be in the post-list context, so: delete -I <index> / unprotect -I <index> / -all' -Level INFO
            $destructive = $false
            while (Test-IcInteractive) {
                $cmd = Read-IcLine -Prompt 'command (blank to finish)' -AllowEmpty
                if (-not $cmd) { break }
                $commands.Add($cmd)
                if ($cmd -match (Get-IcPattern -Name 'DestructiveCleanupCommand')) { $destructive = $true }
                if ($cmd -match (Get-IcPattern -Name 'AllSwitch')) {
                    Write-IcLog 'That command targets EVERY listed object. On a pod with live pools this destroys working objects.' -Level WARN
                }
            }

            if ($destructive) {
                $summary = ($commands | Where-Object { $_ -match (Get-IcPattern -Name 'DestructiveCleanupCommand') }) -join ' ; '
                if (-not (Confirm-IcDestructive -Action 'send instant-clone delete/unprotect commands' `
                                                -Target $summary `
                                                -Impact 'Internal instant-clone objects are unprotected and deleted in vCenter. This cannot be undone, and there is no supported way to re-protect a VM afterwards.')) {
                    return
                }
            }
        }

        # 'back' leaves the post-list context; 'exit' logs out of vCenter and quits.
        $commands.Add('back')
        $commands.Add('exit')

        $secure = Read-IcSecret -Prompt 'vCenter password (piped to the utility, never logged)'
        $plain  = ConvertFrom-IcSecureString -Secure $secure

        $stdin = @($plain) + $commands.ToArray()

        Write-IcLog ('Scripted command sequence: ' + ($commands -join ' | ')) -Level INFO
        if ($script:Ctx.DryRun -and -not $ListOnly) {
            Write-IcLog '[DRY-RUN] not sending the sequence.' -Level WARN
            Write-IcResult -Item 'iccleanup scripted' -Status DryRun -Detail ($commands -join ' | ') | Out-Null
            return
        }

        $res = Invoke-IcTool -Label $taskName -FilePath $script:Ctx.Tools['iccleanup.cmd'] `
                             -ArgumentList $argList -StdInLines $stdin
        $plain = $null
        $stdin = $null

        if ($res.OutputText -match (Get-IcPattern -Name 'AuthFailure')) {
            Write-IcLog 'Authentication failed. Some builds read the password from the console only - use the interactive mode instead.' -Level ERROR
            Write-IcResult -Item 'iccleanup scripted' -Status Fail -Detail 'authentication failure with piped password' | Out-Null
            return
        }
        if ([string]::IsNullOrWhiteSpace($res.OutputText)) {
            Write-IcLog 'The utility produced no output with redirected input - use the interactive mode instead.' -Level WARN
            Write-IcResult -Item 'iccleanup scripted' -Status Warn -Detail 'no output with redirected stdin' | Out-Null
            return
        }

        # Preferred: the file the utility itself wrote via 'output -F'.
        if (Test-Path -LiteralPath $groupFile) {
            $groupLines = @(Get-Content -LiteralPath $groupFile -ErrorAction SilentlyContinue)
            Write-IcLog "Internal VM group listing written by the utility: $groupFile ($($groupLines.Count) line(s))" -Level OK
            Write-IcResult -Item 'iccleanup group listing' -Status Info -Detail "$($groupLines.Count) line(s) -> $groupFile" | Out-Null
        } else {
            Write-IcLog "The utility did not create $groupFile - 'output -F' may not accept a quoted path on this build; using the captured console output instead." -Level DEBUG
        }

        # Fallback: pull the object listing out of the captured conversation.
        $objects = @($res.Output | Where-Object { $_ -match (Get-IcPattern -Name 'InternalVmName') })
        if ($objects.Count -gt 0) {
            $txt = Join-Path $script:Ctx.Dirs.Results ('iccleanup-objects_{0}.txt' -f $script:Ctx.Stamp)
            $objects | Set-Content -LiteralPath $txt -Encoding utf8
            Write-IcLog "$($objects.Count) internal instant-clone object line(s) captured -> $txt" -Level OK
            Write-IcResult -Item 'instant-clone objects listed' -Status Info -Detail "$($objects.Count) line(s) -> $txt" | Out-Null
        } else {
            Write-IcLog 'No cp-* object lines in the output - either nothing is protected or the listing format differs.' -Level INFO
        }

        $status = if ($res.Succeeded) { 'Pass' } else { 'Fail' }
        Write-IcResult -Item "$taskName session" -Status $status -Detail "exit $($res.ExitCode); log $($res.LogPath)" | Out-Null
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcDbChk.ps1 ---------------------------------------

function Invoke-IcDbChk {
    <#
      Single entry point for every horizondbchk / viewdbchk operation: validates
      the switch against the utility's own help, gates destructive operations,
      runs it with full capture, and classifies the outcome.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Operation,          # e.g. --scanMachines
        [string[]]$ExtraArgs = @(),
        [string]$Label,
        [switch]$Destructive,
        [string]$Target = '',
        [string]$Impact = '',
        [string]$Phrase = 'YES',
        [switch]$AutoAnswerYes
    )

    $toolName = Get-IcDbChkTool
    if (-not $toolName) {
        Write-IcLog "No database check utility found (looked for $((Get-IcDbChkToolName) -join ', ')) - cannot run database operations." -Level ERROR
        return $null
    }

    $argList = @($Operation) + $ExtraArgs
    Write-IcLog ("Command: $toolName " + ($argList -join ' ')) -Level INFO
    $flags   = @($argList | Where-Object { $_ -like '-*' })
    if (-not (Test-IcToolFlag -ToolName $toolName -Flag $flags)) {
        Write-IcLog 'Command not sent.' -Level INFO
        return $null
    }

    if ($Destructive) {
        $action     = "$toolName " + ($argList -join ' ')
        # Confirm-IcDestructive refuses an empty target; a call without one acts on every pool.
        $confirmFor = if ($Target) { $Target } else { 'all pools' }
        if (-not (Confirm-IcDestructive -Action $action -Target $confirmFor -Impact $Impact -Phrase $Phrase)) { return $null }
    } elseif ($script:Ctx.DryRun) {
        Write-IcLog ("[DRY-RUN] read-only operation still runs: $toolName " + ($argList -join ' ')) -Level DEBUG
    }

    $lbl = if ($Label) { $Label } else { 'dbchk' + ($Operation -replace '^-+','_') }

    $invokeParams = @{
        Label        = $lbl
        FilePath     = $script:Ctx.Tools[$toolName]
        ArgumentList = $argList
    }
    if ($AutoAnswerYes) {
        # The utility asks "(yes/no):" per change and compares the answer to
        # the whole word "yes" (horizondbchk 8.18.0), so a bare "y" is a no.
        $invokeParams['StdInLines'] = @('yes','yes','yes','yes','yes')
        Write-IcLog 'Confirmation prompts will be auto-answered with yes (already confirmed above).' -Level WARN
    }

    $res = Invoke-IcTool @invokeParams

    # Classify what came back. --help legitimately prints usage text, so it
    # must not fall into the "rejected command line" branch below.
    $text = $res.OutputText
    if ($Operation -eq '--help') {
        $status = if ($res.Succeeded -or $text) { 'Info' } else { 'Fail' }
        Write-IcResult -Item "$toolName --help $Target".Trim() -Status $status -Detail "log $($res.LogPath)" | Out-Null
        return $res
    }
    if ($text -match (Get-IcPattern -Name 'DbChkNoProblems')) {
        Write-IcLog 'The utility reports no problems.' -Level OK
        Write-IcResult -Item "$toolName $Operation $Target".Trim() -Status Pass -Detail "no problems found; log $($res.LogPath)" | Out-Null
    } elseif ($text -match (Get-IcPattern -Name 'ToolRejectedInput')) {
        Write-IcLog 'The utility rejected the command line (usage text returned). Check the switch spelling for this build.' -Level ERROR
        Write-IcResult -Item "$toolName $Operation $Target".Trim() -Status Fail -Detail "rejected command line; log $($res.LogPath)" | Out-Null
    } elseif (-not $res.Succeeded) {
        Write-IcResult -Item "$toolName $Operation $Target".Trim() -Status Fail -Detail "exit $($res.ExitCode); log $($res.LogPath)" | Out-Null
    } else {
        $problems = @($res.Output | Where-Object { $_ -match (Get-IcPattern -Name 'DbChkProblemLine') })
        if ($problems.Count -gt 0) {
            Write-IcLog "$($problems.Count) line(s) mention problems - review $($res.LogPath)" -Level WARN
            $findings = Join-Path $script:Ctx.Dirs.Results ('dbchk-findings_{0}_{1}.txt' -f $script:Ctx.Stamp, ($Operation -replace '^-+',''))
            $problems | Add-Content -LiteralPath $findings -Encoding utf8
            Write-IcResult -Item "$toolName $Operation $Target".Trim() -Status Warn -Detail "$($problems.Count) finding line(s) -> $findings" | Out-Null
        } else {
            Write-IcResult -Item "$toolName $Operation $Target".Trim() -Status Pass -Detail "exit 0; log $($res.LogPath)" | Out-Null
        }
    }

    return $res
}

#endregion

#region ---- PUBLIC\Invoke-IcDbChkBulkRemove.ps1 -----------------------------

function Invoke-IcDbChkBulkRemove {
    <# Remove many machine records, from a file or a pasted list, one invocation each. #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'DbChkBulkRemove' -Body {
        Write-IcLog 'Provide the machine names either as a text file (one name per line) or pasted on one line.' -Level INFO

        $names = @()
        $file = Read-IcLine -Prompt 'Path to a machine list file (blank to type the names instead)' -AllowEmpty
        if ($file) {
            if (-not (Test-Path -LiteralPath $file)) {
                Write-IcLog "File not found: $file" -Level ERROR
                return
            }
            $names = @(Get-Content -LiteralPath $file |
                       ForEach-Object { $_.Trim() } |
                       Where-Object { $_ -and $_ -notmatch '^#' })
            Write-IcLog "Read $($names.Count) name(s) from $file" -Level INFO
        } else {
            $typed = Read-IcLine -Prompt 'Machine names (comma or space separated)'
            $names = @($typed -split '[,;\s]+' | Where-Object { $_ })
        }

        if ($names.Count -eq 0) { Write-IcLog 'No machine names supplied.' -Level WARN; return }

        $pool = Read-IcLine -Prompt 'Owning pool / farm for all of them (blank to let the utility find each)' -AllowEmpty

        Write-Host ''
        Write-IcLog "About to remove $($names.Count) machine record(s):" -Level WARN
        foreach ($n in $names) { Write-IcLog "  $n" -Level INFO }

        if (-not (Confirm-IcDestructive -Action "remove $($names.Count) machine record(s) from the Horizon database" `
                                        -Target ($names -join ', ') `
                                        -Impact 'Database records only; the VMs remain in vCenter. Verify the list before confirming.' `
                                        -Phrase 'REMOVE')) { return }

        $removed = 0; $failed = 0
        $i = 0
        foreach ($n in $names) {
            $i++
            Write-Host ''
            Write-IcLog "[$i/$($names.Count)] $n" -Level STEP
            $extra = @('--machineName', $n)
            if ($pool) { $extra += @('--desktopName', $pool) }
            $extra += '--force'

            $res = Invoke-IcDbChk -Operation '--removeMachine' -ExtraArgs $extra -Label "dbchk_removeMachine_$n" -Target $n -AutoAnswerYes
            if ($res -and $res.Succeeded) { $removed++ } else { $failed++ }
        }

        Write-IcLog "Bulk removal finished: $removed succeeded, $failed failed." -Level $(if ($failed) { 'WARN' } else { 'OK' })
        Write-IcResult -Item 'bulk machine removal' -Status $(if ($failed) { 'Warn' } else { 'Changed' }) `
                       -Detail "$removed removed, $failed failed, of $($names.Count)" | Out-Null
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcDbChkGuidedRepair.ps1 ---------------------------

function Invoke-IcDbChkGuidedRepair {
    <#
      The sequence the Omnissa KB recommends for a pool stuck in deleting or
      error state: back up, disable the pool, scan, remove what is stuck, then
      re-enable. Every step is confirmed and logged.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'DbChkGuidedRepair' -Body {
        $pool = Read-IcLine -Prompt 'Desktop pool / farm name that is stuck'

        Write-Host ''
        Write-IcLog "Guided repair for '$pool':" -Level INFO
        Write-IcLog '  1. ADAM backup' -Level INFO
        Write-IcLog '  2. Locate the pool in the database        (--findDesktop)' -Level INFO
        Write-IcLog '  3. Disable the pool                       (--disableDesktop)' -Level INFO
        Write-IcLog '  4. Scan and auto-repair its machines      (--scanMachines --desktopName)' -Level INFO
        Write-IcLog '  5. Optionally remove machines still stuck (--removeMachine)' -Level INFO
        Write-IcLog '  6. Re-enable the pool                     (--enableDesktop)' -Level INFO
        Write-Host ''
        if (-not (Read-IcYesNo -Prompt 'Run this sequence?' -Default $true)) { return }

        # 1 - backup
        if (Read-IcYesNo -Prompt 'Step 1: back up ADAM now?' -Default $true) { Invoke-IcAdamBackup }

        # 2 - find
        Write-Host ''
        Invoke-IcDbChk -Operation '--findDesktop' -ExtraArgs @('--desktopName', $pool, '--verbose') -Target $pool | Out-Null

        # 3 - disable
        $disabled = $false
        if (Read-IcYesNo -Prompt "Step 3: disable pool '$pool'?" -Default $true) {
            $res = Invoke-IcDbChk -Operation '--disableDesktop' -ExtraArgs @('--desktopName', $pool) `
                                  -Destructive -Target $pool `
                                  -Impact 'Provisioning stops and no new sessions are handed out from this pool until step 6.'
            $disabled = ($null -ne $res -and $res.Succeeded)
        }

        # 4 - scan
        if (Read-IcYesNo -Prompt "Step 4: scan and auto-repair machines in '$pool'?" -Default $true) {
            Invoke-IcDbChk -Operation '--scanMachines' -ExtraArgs @('--desktopName', $pool, '--verbose') -Target $pool | Out-Null
        }

        # 5 - remove stragglers
        if (Read-IcYesNo -Prompt 'Step 5: remove specific machines that are still stuck?' -Default $false) {
            Invoke-IcDbChkBulkRemove
        }

        # 6 - re-enable
        if ($disabled -or (Read-IcYesNo -Prompt "Step 6: re-enable pool '$pool'?" -Default $true)) {
            Invoke-IcDbChk -Operation '--enableDesktop' -ExtraArgs @('--desktopName', $pool) -Target $pool | Out-Null
        } else {
            Write-IcLog "Pool '$pool' is still disabled - re-enable it when the repair is verified." -Level WARN
            Write-IcResult -Item "pool $pool" -Status Warn -Detail 'left disabled after guided repair' | Out-Null
        }

        Write-IcLog 'Guided repair finished. Confirm the pool state in the Horizon Console before handing it back to users.' -Level OK
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcDbChkMenu.ps1 -----------------------------------

function Invoke-IcDbChkMenu {
    <# Sub-menu for the full horizondbchk / viewdbchk command set. #>
    [CmdletBinding()] param()

    $toolName = Get-IcDbChkTool
    if (-not $toolName) {
        Write-IcLog "No database check utility on this host (looked for $((Get-IcDbChkToolName) -join ', '))." -Level ERROR
        Wait-IcKey
        return
    }

    while ($true) {
        Write-Host ''
        Write-Host ('  Database check and repair - ' + $toolName) -ForegroundColor White
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '    1  Show the utility help (captured to a process log)'
        Write-Host '    2  Scan all machines and auto-repair      --scanMachines'
        Write-Host '    3  Find a desktop pool / farm             --findDesktop'
        Write-Host '    4  Find a machine                         --findMachine'
        Write-Host '    5  Disable a pool (stop provisioning)     --disableDesktop'
        Write-Host '    6  Enable a pool                          --enableDesktop'
        Write-Host '    7  Remove ONE machine from the database   --removeMachine   [destructive]' -ForegroundColor Yellow
        Write-Host '    8  Remove MANY machines from a list       --removeMachine   [destructive]' -ForegroundColor Yellow
        Write-Host '    9  Guided stuck-pool repair (disable, scan, remove, enable)' -ForegroundColor Cyan
        Write-Host '   10  Preset: scan all pools, remove up to 1000 --scanMachines --limit 1000 --force --verbose  [destructive]' -ForegroundColor Yellow
        Write-Host '    0  Back'
        Write-Host ''

        $choice = Read-IcLine -Prompt 'Selection' -Default '0'
        switch ($choice) {

            '1' {
                Invoke-IcTask -Name 'DbChkHelp' -Body {
                    # --help on its own lists the commands; --commandName narrows it to one.
                    $cmdName = Read-IcLine -Prompt 'Help for one command (e.g. scanMachines; blank = the command list)' -AllowEmpty
                    if ($cmdName) {
                        $cmdName = $cmdName.TrimStart('-')
                        Invoke-IcDbChk -Operation '--help' -ExtraArgs @('--commandName', $cmdName) `
                                       -Label "dbchk_help_$cmdName" -Target $cmdName | Out-Null
                    } else {
                        Get-IcToolHelp -ToolName $toolName -Show -Refresh | Out-Null
                    }
                }
                Wait-IcKey
            }

            '2' { Invoke-IcDbChkScan; Wait-IcKey }

            '3' {
                Invoke-IcTask -Name 'DbChkFindDesktop' -Body {
                    $pool = Read-IcLine -Prompt 'Desktop pool or farm name (the Horizon ID, not the display name)'
                    $extra = @('--desktopName', $pool)
                    if (Read-IcYesNo -Prompt 'Verbose?' -Default $true) { $extra += '--verbose' }
                    Invoke-IcDbChk -Operation '--findDesktop' -ExtraArgs $extra -Target $pool | Out-Null
                }
                Wait-IcKey
            }

            '4' {
                Invoke-IcTask -Name 'DbChkFindMachine' -Body {
                    $vm = Read-IcLine -Prompt 'Machine name'
                    # The documented form of --findMachine names the pool as well; without
                    # it some builds cannot resolve a machine whose record is already broken.
                    $pool = Read-IcLine -Prompt 'Owning pool / farm name (blank to let the utility search)' -AllowEmpty
                    $extra = @('--machineName', $vm)
                    if ($pool) { $extra += @('--desktopName', $pool) }
                    if (Read-IcYesNo -Prompt 'Verbose?' -Default $true) { $extra += '--verbose' }
                    $tgt = if ($pool) { "$vm in $pool" } else { $vm }
                    Invoke-IcDbChk -Operation '--findMachine' -ExtraArgs $extra -Target $tgt | Out-Null
                }
                Wait-IcKey
            }

            '5' {
                Invoke-IcTask -Name 'DbChkDisableDesktop' -Body {
                    $pool = Read-IcLine -Prompt 'Desktop pool or farm name to disable'
                    Invoke-IcDbChk -Operation '--disableDesktop' -ExtraArgs @('--desktopName', $pool) `
                                   -Destructive -Target $pool `
                                   -Impact 'Provisioning stops and users cannot get new sessions from this pool until it is re-enabled.' | Out-Null
                }
                Wait-IcKey
            }

            '6' {
                Invoke-IcTask -Name 'DbChkEnableDesktop' -Body {
                    $pool = Read-IcLine -Prompt 'Desktop pool or farm name to enable'
                    Invoke-IcDbChk -Operation '--enableDesktop' -ExtraArgs @('--desktopName', $pool) -Target $pool | Out-Null
                }
                Wait-IcKey
            }

            '7' {
                Invoke-IcTask -Name 'DbChkRemoveMachine' -Body {
                    $vm   = Read-IcLine -Prompt 'Machine name to remove from the Horizon database'
                    $pool = Read-IcLine -Prompt 'Owning pool / farm name (blank to let the utility find it)' -AllowEmpty
                    $extra = @('--machineName', $vm)
                    if ($pool) { $extra += @('--desktopName', $pool) }
                    if (Read-IcYesNo -Prompt 'Add --force (skip the utility confirmation)?' -Default $false)       { $extra += '--force' }
                    if (Read-IcYesNo -Prompt 'Add --noErrorCheck (remove even if no error is detected)?' -Default $false) { $extra += '--noErrorCheck' }
                    $auto = -not ($extra -contains '--force')

                    Invoke-IcDbChk -Operation '--removeMachine' -ExtraArgs $extra -Destructive -Target $vm `
                                   -Impact 'The machine record is deleted from the Horizon database. The VM itself is NOT deleted in vCenter - clean that up with iccleanup or manually.' `
                                   -AutoAnswerYes:$auto | Out-Null
                }
                Wait-IcKey
            }

            '8' { Invoke-IcDbChkBulkRemove; Wait-IcKey }

            '9' { Invoke-IcDbChkGuidedRepair; Wait-IcKey }

            '10' { Invoke-IcDbChkScanPreset; Wait-IcKey }

            '0' { return }

            default { Write-IcLog "Not a valid selection: '$choice'" -Level WARN }
        }
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcDbChkScan.ps1 -----------------------------------

function Invoke-IcDbChkScan {
    <# --scanMachines: the main sweep for pool/machine database inconsistencies. #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'DbChkScan' -Body {
        $toolName = Get-IcDbChkTool
        if (-not $toolName) {
            Write-IcLog "No database check utility found (looked for $((Get-IcDbChkToolName) -join ', ')) - scan not run." -Level ERROR
            return
        }

        Write-IcLog 'Scanning for machines whose Horizon LDAP, vCenter and Active Directory records disagree.' -Level INFO
        Write-IcLog 'The utility fixes what it safely can and reports the rest. Back up ADAM first (menu item 2).' -Level INFO

        Write-Host ''
        Write-Host '    Two things about --scanMachines that surprise people' -ForegroundColor White
        Write-Host '    ----------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '      --limit defaults to 1. The scan LISTS every inconsistent machine but' -ForegroundColor Yellow
        Write-Host '      only removes one of them unless you raise the limit. A first pass with' -ForegroundColor Yellow
        Write-Host '      the default is the safe way to see the scale of the problem.' -ForegroundColor Yellow
        Write-Host '      Machines sitting in the "Deleting" state are NOT removed by this' -ForegroundColor Yellow
        Write-Host '      command - those are a vCenter/iccleanup problem, not a database one.' -ForegroundColor Yellow
        Write-Host ''
        Write-Host '    The utility offers to disable the pool before it removes anything and to' -ForegroundColor Gray
        Write-Host '    re-enable it afterwards. Say yes: removing a machine from a pool that is' -ForegroundColor Gray
        Write-Host '    still provisioning invites the same inconsistency straight back.' -ForegroundColor Gray
        Write-Host ''

        $extra = @()
        $pool = Read-IcLine -Prompt 'Limit to one desktop pool or farm (blank = all)' -AllowEmpty
        if ($pool) { $extra += @('--desktopName', $pool) }
        $target = if ($pool) { $pool } else { 'all pools' }

        $limit = Read-IcLine -Prompt 'Max machines to remove this pass (--limit, blank = tool default of 1)' `
                             -AllowEmpty -Pattern '^[1-9][0-9]{0,4}$' `
                             -PatternHelp 'Enter a whole number from 1 to 99999, or leave it blank for the default of 1.'
        if ($limit) { $extra += @('--limit', $limit) }

        $force = $false
        if ($limit -and [int]$limit -gt 1) {
            Write-IcLog "--limit $limit lets this pass remove up to $limit machines from the Horizon database." -Level WARN
            $force = Read-IcYesNo -Prompt "Add --force (remove all $limit WITHOUT asking per machine)?" -Default $false
        } else {
            $force = Read-IcYesNo -Prompt 'Add --force (skip the per-machine confirmation)?' -Default $false
        }
        if ($force) { $extra += '--force' }

        # horizondbchk 8.18.0 (2603) reads only --desktopName, --limit and
        # --force for --scanMachines. --noErrorCheck belongs to --removeMachine
        # and is not offered here. --verbose and --debug are global options.
        if (Read-IcYesNo -Prompt 'Verbose output (--verbose)?' -Default $true) { $extra += '--verbose' }
        if (Read-IcYesNo -Prompt 'Debug output (--debug)?' -Default $false) { $extra += '--debug' }

        Write-IcLog "Starting scan of $target - this can take several minutes on a large pod." -Level INFO

        if ($force) {
            # --force means the utility never asks, so this prompt is the only gate.
            $lim = if ($limit) { $limit } else { '1' }
            Invoke-IcDbChk -Operation '--scanMachines' -ExtraArgs $extra -Label 'dbchk_scanMachines' `
                           -Destructive -Target $target `
                           -Impact "Up to $lim machine(s) are removed from the Horizon database with no further confirmation. Restore needs the ADAM backup from menu item 2." | Out-Null
        } else {
            Invoke-IcDbChk -Operation '--scanMachines' -ExtraArgs $extra -Label 'dbchk_scanMachines' -Target $target | Out-Null
        }
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcFullMaintenance.ps1 -----------------------------

function Invoke-IcFullMaintenance {
    <# The whole read-first sequence, in the order that keeps you out of trouble. #>
    [CmdletBinding()] param()

    Write-Host ''
    Write-Host '  Full guided maintenance run' -ForegroundColor White
    Write-Host '  ---------------------------' -ForegroundColor DarkGray
    Write-Host '    1  Prerequisite and environment check          (read only)'
    Write-Host '    2  ADAM configuration backup                   (safe, recommended)'
    Write-Host '    3  Horizon service health                      (read only)'
    Write-Host '    4  ADAM LDAP health and machine export         (read only)'
    Write-Host '    5  REST API inventory and problem machines     (read only, needs admin credential)'
    Write-Host '    6  Database inconsistency scan                 (repairs what it safely can)'
    Write-Host '    7  Instant-clone internal object inventory     (read only, needs vCenter credential)'
    Write-Host '    8  vCenter orphan cross-reference report       (read only, needs PowerCLI)'
    Write-Host ''
    Write-IcLog 'Each step asks before it runs; answer no to skip one.' -Level INFO

    if (-not (Read-IcYesNo -Prompt 'Start the guided run?' -Default $true)) { return }

    Invoke-IcPrereqCheck

    if (Read-IcYesNo -Prompt 'Step 2: back up the ADAM configuration?' -Default $true)      { Invoke-IcAdamBackup }
    if (Read-IcYesNo -Prompt 'Step 3: check Horizon service health?' -Default $true)        { Invoke-IcServiceHealth }
    if (Read-IcYesNo -Prompt 'Step 4: check ADAM/LDAP health?' -Default $true)              { Invoke-IcLdapCheck }
    if (Read-IcYesNo -Prompt 'Step 5: pull the REST API inventory?' -Default $true)         { Invoke-IcApiInventory }
    if (Read-IcYesNo -Prompt 'Step 6: run the database inconsistency scan?' -Default $true) { Invoke-IcDbChkScan }
    if (Read-IcYesNo -Prompt 'Step 7: list internal instant-clone objects?' -Default $false){ Invoke-IcCleanupScripted -ListOnly }
    if (Read-IcYesNo -Prompt 'Step 8: run the vCenter orphan report?' -Default $false)      { Invoke-IcOrphanReport }

    Write-Host ''
    Write-IcLog 'Guided run finished. Review the results log, then act on findings from the individual menu items.' -Level OK
    Show-IcSessionSummary
}

#endregion

#region ---- PUBLIC\Invoke-IcHorizonAdvisor.ps1 ------------------------------

function Invoke-IcHorizonAdvisor {
    <#
      Launch Omnissa Horizon Advisor (Start-HorizonAdvisor.ps1) from the
      toolkit: its own interactive menu, an unattended pre-check, its help,
      or a list of the pre-check reports it has written.

      Advisor runs attached to this console so it can show its certificate
      and password prompts. Its output is not captured; the process log keeps
      the command line and exit code, and new reports are listed afterwards.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'HorizonAdvisor' -Body {
        $found = Find-IcAdvisorScript -Candidate (Get-IcAdvisorCandidatePath)
        if (-not $found.Path) {
            if ($found.Zip) {
                Write-IcLog "Found the Advisor download but not the extracted script: $($found.Zip)" -Level WARN
                Write-IcLog 'Extract the zip yourself (the toolkit does not), then point it at Start-HorizonAdvisor.ps1.' -Level INFO
            }
            $entered = Read-IcLine -Prompt 'Path to Start-HorizonAdvisor.ps1 or its folder (blank to cancel)' -AllowEmpty
            if ($entered) { $found = Find-IcAdvisorScript -Candidate @($entered) }
        }
        if (-not $found.Path) {
            Write-IcLog 'Start-HorizonAdvisor.ps1 not found.' -Level ERROR
            Write-IcResult -Item 'Horizon Advisor' -Status Skipped -Detail 'script not found' | Out-Null
            return
        }

        $script:Ctx.Config.HorizonAdvisorPath = $found.Path
        Write-IcLog "Horizon Advisor: $($found.Path)" -Level INFO
        Test-IcAdvisorDownloadMark -Path $found.Path | Out-Null

        $shell = Get-IcAdvisorShell
        $reportDir = Get-IcAdvisorReportDir

        Write-Host ''
        Write-Host '  Horizon Advisor' -ForegroundColor White
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '    1  Open the Advisor menu (Pre-Check, AD LDS Ops, Secure Gateway)'
        Write-Host '    2  Unattended pre-check    -Flow precheck -Validation ...'
        Write-Host '    3  Advisor help            -Help'
        Write-Host '    4  List pre-check reports'
        Write-Host '    0  Back'
        Write-Host ''
        Write-Host '    Advisor shows its certificate prompt on every run and asks for any password' -ForegroundColor Gray
        Write-Host '    it needs itself. Pre-checks need the ActiveDirectory module on this server.' -ForegroundColor Gray
        Write-Host ''

        $choice = Read-IcLine -Prompt 'Selection' -Default '0'
        $advisorArgs = $null
        switch ($choice) {
            '1' {
                if ($script:Ctx.DryRun) {
                    Write-IcLog '[DRY-RUN] the Advisor menu can change AD LDS and Secure Gateway settings, so it is not opened.' -Level WARN
                    Write-IcResult -Item 'Horizon Advisor menu' -Status DryRun -Detail 'not opened' | Out-Null
                    return
                }
                Write-IcLog 'The Advisor menu includes AD LDS and Secure Gateway operations that change settings. Advisor asks before it changes anything.' -Level WARN
                $advisorArgs = @()
            }
            '2' {
                $validation = Read-IcLine -Prompt 'Validation (server, activedirectory, vcenter, ldap, all)' -Default 'server' `
                                          -Pattern '^(?i)(server|activedirectory|vcenter|ldap|all)$' -PatternHelp 'Enter server, activedirectory, vcenter, ldap or all.'
                $validation = $validation.ToLowerInvariant()
                $p = @{ Validation = $validation }
                if ($validation -ne 'ldap') {
                    $p['TargetHorizonVersion'] = Read-IcLine -Prompt 'Target Horizon version' -Default '2603' `
                                                             -Pattern (Get-IcPattern -Name 'VersionNumber') -PatternHelp 'Enter a version such as 2603.'
                }
                if ($validation -in @('activedirectory', 'all')) {
                    $p['AdFqdn'] = Read-IcLine -Prompt 'Active Directory domain FQDN'
                    if (-not (Get-Module -ListAvailable -Name 'ActiveDirectory' -ErrorAction SilentlyContinue)) {
                        Write-IcLog 'The ActiveDirectory module is not visible to this session. Advisor needs it for this validation; the toolkit will not install RSAT.' -Level WARN
                    }
                }
                if ($validation -in @('vcenter', 'all')) {
                    $p['VCenterFqdn']    = Read-IcLine -Prompt 'vCenter Server FQDN' -Default ([string]$script:Ctx.Config.VCenterServer)
                    $p['VCenterVersion'] = Read-IcLine -Prompt 'vCenter version (e.g. 8.0.3)' `
                                                       -Pattern (Get-IcPattern -Name 'VersionNumber') -PatternHelp 'Enter a version such as 8.0.3.'
                }
                $user = Read-IcLine -Prompt 'Horizon admin user name (blank = Advisor asks)' -AllowEmpty -Default ([string]$script:Ctx.Config.ApiUser)
                if ($user) {
                    $p['HorizonAdminUsername'] = $user
                    $p['HorizonDomain'] = Read-IcLine -Prompt 'Horizon admin domain' -Default ([string]$script:Ctx.Config.ApiDomain)
                }
                $p['AcceptSelfSignedCertificate'] = [bool](Read-IcYesNo -Prompt 'Pass -AcceptSelfSignedCertificate?' -Default $false)
                try {
                    $advisorArgs = Get-IcAdvisorArgumentList @p
                } catch {
                    Write-IcLog $_.Exception.Message -Level ERROR
                    Write-IcResult -Item 'Horizon Advisor pre-check' -Status Fail -Detail $_.Exception.Message | Out-Null
                    return
                }
                if ($script:Ctx.DryRun) {
                    Write-IcLog '[DRY-RUN] a pre-check only reads, so it still runs.' -Level DEBUG
                }
            }
            '3' { $advisorArgs = Get-IcAdvisorArgumentList -Help }
            '4' {
                $reports = @(Get-IcAdvisorReport -Path $reportDir)
                if ($reports.Count -eq 0) {
                    Write-IcLog "No pre-check reports in $reportDir" -Level INFO
                } else {
                    $reports | Select-Object LastWriteTime, Length, FullName | Format-Table -AutoSize | Out-String | Write-Host
                }
                Write-IcResult -Item 'Horizon Advisor reports' -Status Info -Detail "$($reports.Count) report(s) in $reportDir" | Out-Null
                return
            }
            '0' { return }
            default {
                Write-IcLog "Not a valid selection: '$choice'" -Level WARN
                return
            }
        }

        if (-not (Test-IcInteractive)) {
            Write-IcLog 'Horizon Advisor prompts on the console, so it is not run unattended.' -Level WARN
            Write-IcResult -Item 'Horizon Advisor' -Status Skipped -Detail 'needs an interactive console' | Out-Null
            return
        }

        $started = Get-Date
        $shellArgs = Get-IcAdvisorShellArgument -ScriptPath $found.Path -ArgumentList $advisorArgs
        Write-IcLog ("Command: Start-HorizonAdvisor.ps1 " + ($advisorArgs -join ' ')).Trim() -Level INFO
        $res = Invoke-IcTool -Console -Label 'horizon_advisor' -FilePath $shell -ArgumentList $shellArgs `
                             -WorkingDirectory (Split-Path -Parent $found.Path)

        $new = @(Get-IcAdvisorReport -Path $reportDir -Since $started.AddSeconds(-5))
        foreach ($r in $new) { Write-IcLog "Report: $($r.FullName)" -Level OK }

        $item = if ($choice -eq '2') { 'Horizon Advisor pre-check' } elseif ($choice -eq '3') { 'Horizon Advisor help' } else { 'Horizon Advisor menu' }
        $status = if ($res.Succeeded) { if ($choice -eq '2') { 'Pass' } else { 'Info' } } else { 'Fail' }
        $detail = "exit $($res.ExitCode); $($new.Count) new report(s); log $($res.LogPath)"
        if (-not $res.Succeeded -and $choice -eq '2') { $detail = "Advisor reported errors ($detail)" }
        Write-IcResult -Item $item -Status $status -Detail $detail | Out-Null
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcLdapCheck.ps1 -----------------------------------

function Invoke-IcLdapCheck {
    <#
      Read-only health look at the local ADAM (AD LDS) instance that holds the
      Horizon configuration: bind to RootDSE, count the interesting object
      classes, and export the machine (pae-VM) entries for cross-referencing
      against vCenter and the REST inventory.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'LdapCheck' -Body {
        $server = Read-IcLine -Prompt 'ADAM host:port' -Default 'localhost:389'
        $rootDseOk = $false
        $contexts  = @()

        try {
            $rootDse = [ADSI]"LDAP://$server/RootDSE"
            $contexts = @($rootDse.namingContexts)
            $rootDseOk = $true
            Write-IcLog "Bound to LDAP://$server/RootDSE" -Level OK
            Write-IcLog ("Naming contexts: " + ($contexts -join '; ')) -Level INFO
            Write-IcResult -Item 'ADAM bind' -Status Pass -Detail "$server; contexts: $($contexts -join '; ')" | Out-Null
        } catch {
            Write-IcLog "Cannot bind to LDAP://$server/RootDSE : $($_.Exception.Message)" -Level ERROR
            Write-IcLog 'The Horizon ADAM (AD LDS) instance service must be running, and you must run this on a Connection Server.' -Level INFO
            Write-IcResult -Item 'ADAM bind' -Status Fail -Detail $_.Exception.Message | Out-Null
            return
        }

        if (-not $rootDseOk) { return }

        # Exactly one DC=vdi context, or no counts and no export. Falling back
        # to "the first context" could count and export the wrong partition.
        $vdiMatches = @($contexts | Where-Object { $_ -match (Get-IcPattern -Name 'VdiNamingContext') })
        $vdiContext = if ($vdiMatches.Count -eq 1) { [string]$vdiMatches[0] } else { $null }
        if ($vdiContext) {
            Write-IcLog "Using naming context: $vdiContext" -Level INFO
        } else {
            Write-IcLog ("Expected one Horizon naming context (DC=vdi,DC=vmware,DC=int or DC=vdi,DC=horizon,DC=internal); found {0}. Skipping the object counts and the machine export." -f $vdiMatches.Count) -Level WARN
            Write-IcResult -Item 'ADAM naming context' -Status Warn -Detail ("{0} DC=vdi context(s) among: {1}" -f $vdiMatches.Count, ($contexts -join '; ')) | Out-Null
        }

        if ($vdiContext) {
            $classes = @(
                @{ Class = 'pae-VM';                 Meaning = 'machine / VM entries'            }
                @{ Class = 'pae-DesktopApplication'; Meaning = 'desktop pools and applications'  }
                @{ Class = 'pae-Farm';               Meaning = 'RDS farms'                       }
                @{ Class = 'pae-Server';             Meaning = 'server entries'                  }
                @{ Class = 'pae-ServerGroup';        Meaning = 'server groups / pods'            }
                @{ Class = 'pae-VDMProperties';      Meaning = 'global configuration objects'    }
            )

            $entry = New-Object System.DirectoryServices.DirectoryEntry("LDAP://$server/$vdiContext")
            foreach ($c in $classes) {
                $searcher = $null; $found = $null
                try {
                    $searcher = New-Object System.DirectoryServices.DirectorySearcher($entry)
                    $searcher.Filter    = "(objectClass=$($c.Class))"
                    $searcher.PageSize  = 1000
                    $searcher.SizeLimit = 0
                    $searcher.PropertiesToLoad.Add('cn') | Out-Null
                    $found = $searcher.FindAll()
                    $count = $found.Count
                    Write-IcLog ('{0,-24} {1,6}  ({2})' -f $c.Class, $count, $c.Meaning) -Level INFO
                    Write-IcResult -Item "ldap: $($c.Class)" -Status Info -Detail "$count ($($c.Meaning))" | Out-Null
                } catch {
                    Write-IcLog "Query for $($c.Class) failed: $($_.Exception.Message)" -Level WARN
                } finally {
                    if ($null -ne $found) { $found.Dispose() }
                    if ($searcher) { $searcher.Dispose() }
                }
            }

            # Export machine entries - the authoritative list to compare against vCenter.
            $searcher = $null; $results = $null
            try {
                $searcher = New-Object System.DirectoryServices.DirectorySearcher($entry)
                $searcher.Filter    = '(objectClass=pae-VM)'
                $searcher.PageSize  = 1000
                $searcher.SizeLimit = 0
                foreach ($p in 'cn','distinguishedname','whencreated','pae-displayname','pae-vmpath','pae-servername','pae-dirtyfornewsessions') {
                    $searcher.PropertiesToLoad.Add($p) | Out-Null
                }
                $results = $searcher.FindAll()
                $rows = foreach ($r in $results) {
                    $get = {
                        param($name)
                        if ($r.Properties.Contains($name) -and $r.Properties[$name].Count -gt 0) { [string]$r.Properties[$name][0] } else { '' }
                    }
                    [pscustomobject]@{
                        Cn          = & $get 'cn'
                        DisplayName = & $get 'pae-displayname'
                        VmPath      = & $get 'pae-vmpath'
                        ServerName  = & $get 'pae-servername'
                        WhenCreated = & $get 'whencreated'
                        Dn          = & $get 'distinguishedname'
                    }
                }

                $rows = @($rows)
                if ($rows.Count -gt 0) {
                    $csv = Join-Path $script:Ctx.Dirs.Results ('ldap-machines_{0}.csv' -f $script:Ctx.Stamp)
                    $rows | Sort-Object Cn | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding utf8
                    Write-IcLog "Exported $($rows.Count) machine entries to $csv" -Level OK
                    Write-IcResult -Item 'ldap machine export' -Status Pass -Detail "$($rows.Count) rows -> $csv" | Out-Null
                } else {
                    Write-IcLog 'No pae-VM entries found (an empty or app-only pod).' -Level INFO
                }
            } catch {
                Write-IcLog "Machine entry export failed: $($_.Exception.Message)" -Level WARN
            } finally {
                if ($null -ne $results) { $results.Dispose() }
                if ($searcher) { $searcher.Dispose() }
                $entry.Dispose()
            }
        }

        # Replication health across Connection Servers, if repadmin is available.
        $repadmin = Get-Command 'repadmin.exe' -ErrorAction SilentlyContinue
        if ($repadmin) {
            Write-IcLog 'Checking ADAM replication with repadmin...' -Level INFO
            $res = Invoke-IcTool -Label 'repadmin_showrepl' -FilePath $repadmin.Source -ArgumentList @('/showrepl', $server)
            if ($res.OutputText -match (Get-IcPattern -Name 'GeneralFailure')) {
                Write-IcLog 'repadmin reported errors - review the process log.' -Level WARN
                Write-IcResult -Item 'ADAM replication' -Status Warn -Detail $res.LogPath | Out-Null
            } elseif ($res.Succeeded) {
                Write-IcResult -Item 'ADAM replication' -Status Pass -Detail $res.LogPath | Out-Null
            } else {
                Write-IcResult -Item 'ADAM replication' -Status Info -Detail "repadmin exit $($res.ExitCode)" | Out-Null
            }
        } else {
            Write-IcLog 'repadmin.exe not present (RSAT AD DS tools) - skipping the replication check.' -Level DEBUG
        }
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcLmvUtilMenu.ps1 ---------------------------------

function Invoke-IcLmvUtilMenu {
    <#
      Sub-menu for lmvutil.cmd, the Cloud Pod Architecture utility: pod
      federation, sites, global entitlements, pool associations, user and
      group entitlements, home sites and the Global Data Layer certificate.
      lmvutil prompts for the administrator password itself, so every run is
      console-attached. --join is not offered (it needs a password argument).
    #>
    [CmdletBinding()] param()

    $tool = 'lmvutil.cmd'
    if (-not $script:Ctx.Tools.ContainsKey($tool)) {
        Write-IcLog "$tool is not present in the tools folder on this server." -Level ERROR
        Wait-IcKey
        return
    }

    $auth = @()
    while ($true) {
        $account = if ($auth.Count -eq 6) { "$($auth[3])\$($auth[1])" } else { 'not set' }
        Write-Host ''
        Write-Host '  Cloud Pod Architecture administration (lmvutil)' -ForegroundColor White
        Write-Host "  Account: $account" -ForegroundColor DarkGray
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '    F  Pod federation: initialize, unjoin, eject      [changes state]' -ForegroundColor Yellow
        Write-Host '    S  Sites                                          [changes state]' -ForegroundColor Yellow
        Write-Host '    G  Global desktop and application entitlements    [changes state]' -ForegroundColor Yellow
        Write-Host '    P  Pool associations                              [changes state]' -ForegroundColor Yellow
        Write-Host '    U  Users and groups                               [changes state]' -ForegroundColor Yellow
        Write-Host '    H  Home sites                                     [changes state]' -ForegroundColor Yellow
        Write-Host '    L  Listings: pods, sites, entitlements, assignments'
        Write-Host '    C  Global Data Layer certificate                  [changes state]' -ForegroundColor Yellow
        Write-Host '    K  Change the sign-in account'
        Write-Host '    ?  Authentication, safety and what is not offered'
        Write-Host '    0  Back'
        Write-Host ''

        $choice = Read-IcLine -Prompt 'Selection' -Default '0'
        if ($choice -eq '0') { return }
        if ($choice -eq '?') { Show-IcLmvUtilNotes; Wait-IcKey; continue }
        if ($choice -notin @('F', 'S', 'G', 'P', 'U', 'H', 'L', 'C', 'K')) {
            Write-IcLog "Not a valid selection: '$choice'" -Level WARN
            continue
        }

        if ($choice -eq 'K' -or $auth.Count -eq 0) {
            try {
                $auth = @(Read-IcAdminCliAuth -Tool $tool)
            } catch {
                Write-IcLog $_.Exception.Message -Level ERROR
                $auth = @()
                Wait-IcKey
                continue
            }
            if ($choice -eq 'K') { continue }
        }

        switch ($choice) {
            'F' { Invoke-IcLmvUtilFederation -AuthArgument $auth; Wait-IcKey }
            'S' { Invoke-IcLmvUtilSite -AuthArgument $auth; Wait-IcKey }
            'G' { Invoke-IcLmvUtilEntitlement -AuthArgument $auth; Wait-IcKey }
            'P' { Invoke-IcLmvUtilPool -AuthArgument $auth; Wait-IcKey }
            'U' { Invoke-IcLmvUtilMember -AuthArgument $auth; Wait-IcKey }
            'H' { Invoke-IcLmvUtilHomeSite -AuthArgument $auth; Wait-IcKey }
            'L' { Invoke-IcLmvUtilListing -AuthArgument $auth; Wait-IcKey }
            'C' { Invoke-IcLmvUtilCertificate -AuthArgument $auth; Wait-IcKey }
        }
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcLogMaintenance.ps1 ------------------------------

function Invoke-IcLogMaintenance {
    <# Inspect, archive and prune the instantclonelogs folder. #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'LogMaintenance' -Body {
        $retention = [int]$script:Ctx.Config.LogRetentionDays

        Write-Host ''
        Write-Host ('    {0,-12} {1,7} {2,12}' -f 'FOLDER','FILES','SIZE (MB)') -ForegroundColor White
        Write-Host ('    ' + ('-' * 34)) -ForegroundColor DarkGray
        foreach ($key in $script:Ctx.Dirs.Keys) {
            if ($key -eq 'Root') { continue }
            $dir = $script:Ctx.Dirs[$key]
            $files = @(Get-ChildItem -LiteralPath $dir -File -Recurse -ErrorAction SilentlyContinue)
            $mb = if ($files.Count) { [math]::Round((($files | Measure-Object Length -Sum).Sum) / 1MB, 2) } else { 0 }
            Write-Host ('    {0,-12} {1,7} {2,12}' -f $key, $files.Count, $mb)
            Write-IcResult -Item "log folder: $key" -Status Info -Detail "$($files.Count) file(s), $mb MB" | Out-Null
        }

        Write-Host ''
        Write-IcLog "Current retention setting: $retention day(s)" -Level INFO

        $newRetention = Read-IcLine -Prompt 'Retention in days (blank to keep)' -AllowEmpty -Pattern '^\d*$'
        if ($newRetention) {
            $retention = [int]$newRetention
            $script:Ctx.Config.LogRetentionDays = $retention
            Write-IcLog "Retention set to $retention day(s)." -Level OK
        }

        $cutoff = (Get-Date).AddDays(-$retention)
        $old = @(
            foreach ($key in 'Sessions','Process','Results','Errors') {
                Get-ChildItem -LiteralPath $script:Ctx.Dirs[$key] -File -ErrorAction SilentlyContinue |
                    Where-Object { $_.LastWriteTime -lt $cutoff }
            }
        )

        if ($old.Count -eq 0) {
            Write-IcLog "No log files older than $retention day(s)." -Level OK
        } else {
            $mb = [math]::Round((($old | Measure-Object Length -Sum).Sum) / 1MB, 2)
            Write-IcLog "$($old.Count) log file(s) older than $retention day(s), $mb MB" -Level INFO

            if (Read-IcYesNo -Prompt 'Archive them to a zip and delete the originals?' -Default $false) {
                if (-not $script:Ctx.DryRun) {
                    $zip = Join-Path $script:Ctx.Dirs.Archive ('logs-archived_{0}.zip' -f $script:Ctx.Stamp)
                    try {
                        Compress-Archive -LiteralPath ($old.FullName) -DestinationPath $zip -CompressionLevel Optimal -ErrorAction Stop
                        Write-IcLog "Archived to $zip" -Level OK
                        $old | Remove-Item -Force -ErrorAction SilentlyContinue
                        Write-IcLog "Removed $($old.Count) archived original(s)." -Level OK
                        Write-IcResult -Item 'log archive' -Status Changed -Detail "$($old.Count) file(s) -> $zip" | Out-Null
                    } catch {
                        Write-IcLog "Archiving failed: $($_.Exception.Message)" -Level ERROR
                        Write-IcResult -Item 'log archive' -Status Fail -Detail $_.Exception.Message | Out-Null
                    }
                } else {
                    Write-IcLog "[DRY-RUN] would archive and delete $($old.Count) file(s)" -Level WARN
                }
            }
        }

        $oldZips = @(Get-ChildItem -LiteralPath $script:Ctx.Dirs.Archive -Filter '*.zip' -ErrorAction SilentlyContinue |
                     Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-[int]$retention * 4) })
        if ($oldZips.Count -gt 0) {
            Write-IcLog "$($oldZips.Count) archive(s) older than $([int]$retention * 4) day(s) could be deleted." -Level INFO
            if ((Read-IcYesNo -Prompt 'Delete those archives?' -Default $false) -and -not $script:Ctx.DryRun) {
                $oldZips | Remove-Item -Force -ErrorAction SilentlyContinue
                Write-IcLog "Deleted $($oldZips.Count) old archive(s)." -Level OK
                Write-IcResult -Item 'archive prune' -Status Changed -Detail "$($oldZips.Count) zip(s) deleted" | Out-Null
            }
        }

        if (Read-IcYesNo -Prompt 'Open the log folder in Explorer?' -Default $false) {
            try { Start-Process explorer.exe -ArgumentList $script:Ctx.LogRoot } catch {
                Write-IcLog "Could not open Explorer: $($_.Exception.Message)" -Level WARN
            }
        }
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcMaintHost.ps1 -----------------------------------

function Invoke-IcMaintHost {
    <#
      IcMaint.cmd for one ESXi host: drain the instant-clone parent VMs before
      the host is patched (ON), or return it to service (OFF). For several
      hosts, or the Disable ParentVMs guidance, use Invoke-IcParentVmMenu.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'IcMaint' -Body {
        if (-not (Test-IcIcMaintPresent)) { return }

        Show-IcIcMaintSummary
        Get-IcToolHelp -ToolName 'IcMaint.cmd' -Show | Out-Null

        # IcMaint takes -vc, -uid, -hostName, -maintenance and the optional
        # -skipCertVeri. It has no -clientId and no password option.
        $conn = Read-IcIcMaintConnection

        $esxHost = Read-IcLine -Prompt 'ESXi host name exactly as vCenter shows it (not an IP address)' `
                               -Default ([string]$script:Ctx.Config.EsxiHost) `
                               -Pattern '^[A-Za-z0-9][A-Za-z0-9\.\-_]*$' -PatternHelp 'Enter the host name vCenter displays, no scheme or path.' `
                               -Validate { param($v) $v -notmatch '^\d{1,3}(\.\d{1,3}){3}$' } `
                               -ValidateHelp 'IcMaint needs the host name vCenter shows, not an IP address.'
        $script:Ctx.Config.EsxiHost = $esxHost

        $mode = Read-IcLine -Prompt 'Maintenance (ON or OFF)' -Default 'ON' `
                            -Pattern '^(?i)(ON|OFF)$' -PatternHelp 'Enter ON or OFF.'
        $mode = $mode.ToUpperInvariant()

        if ($mode -eq 'ON') {
            if (-not (Confirm-IcDestructive -Action 'IcMaint.cmd -maintenance ON (remove instant-clone parent VMs)' `
                                            -Target "$esxHost (via $($conn.VCenter))" `
                                            -Impact 'Horizon removes the cp-parent VMs from that host and places no new ones there. Pools that need a parent there re-create one after maintenance is turned OFF.')) { return }
        } else {
            Write-IcLog "Clearing InstantClone.Maintenance on $esxHost so it accepts instant clones again." -Level INFO
            if (-not (Read-IcYesNo -Prompt 'Proceed?' -Default $true)) { return }
        }

        $summary = Invoke-IcIcMaintBatch -VCenter $conn.VCenter -User $conn.User -HostName @($esxHost) `
                                         -Mode $mode -SkipCertVeri:$conn.SkipCertVeri

        if ($summary.Succeeded -gt 0 -and $mode -eq 'ON') {
            Write-IcLog "Check the $esxHost annotation in vCenter: InstantClone.Maintenance should be set, and the cp-parent VMs gone." -Level INFO
            Write-IcLog 'Run this again with OFF once the host is back in service.' -Level WARN
        }
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcOrphanReport.ps1 --------------------------------

function Invoke-IcOrphanReport {
    <#
      Report-only cross-reference between vCenter and Horizon. Deletion is
      deliberately NOT done here: internal cp-* objects must go through
      iccleanup, and desktop VMs through the pool or horizondbchk.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'OrphanReport' -Body {
        $mod = Get-Module -ListAvailable -Name 'VMware.VimAutomation.Core','VCF.PowerCLI.VimAutomation.Core' -ErrorAction SilentlyContinue |
               Select-Object -First 1
        if (-not $mod) {
            Write-IcLog 'PowerCLI is not installed, so vCenter cannot be queried.' -Level ERROR
            Write-IcLog 'Install it with:  Install-Module VMware.PowerCLI -Scope CurrentUser' -Level INFO
            Write-IcLog 'Until then, use the iccleanup list (menu item 6) for the internal-object inventory.' -Level INFO
            Write-IcResult -Item 'orphan report' -Status Skipped -Detail 'PowerCLI not installed' | Out-Null
            return
        }

        try {
            Import-Module $mod.Name -ErrorAction Stop
            Write-IcLog "Loaded $($mod.Name) $($mod.Version)" -Level DEBUG
        } catch {
            Write-IcLog "Could not load PowerCLI: $($_.Exception.Message)" -Level ERROR
            return
        }

        $vc   = Read-IcLine -Prompt 'vCenter Server FQDN' -Default ([string]$script:Ctx.Config.VCenterServer)
        $cred = Get-IcCredential -Message "vCenter credential for $vc" -UserName ([string]$script:Ctx.Config.VCenterUser)
        if (-not $cred) { Write-IcLog 'No vCenter credential supplied.' -Level WARN; return }

        $script:Ctx.Config.VCenterServer = $vc
        $script:Ctx.Config.VCenterUser   = $cred.UserName

        $viServer = $null
        try {
            try {
                Set-PowerCLIConfiguration -InvalidCertificateAction Ignore -Confirm:$false -Scope Session -ErrorAction SilentlyContinue | Out-Null
            } catch { }

            Write-IcLog "Connecting to vCenter $vc ..." -Level INFO
            $viServer = Connect-VIServer -Server $vc -Credential $cred -ErrorAction Stop
            Write-IcLog "Connected to $($viServer.Name) (version $($viServer.Version))" -Level OK

            $ldapNames = @(Get-IcLdapMachineName)
            Write-IcLog "$($ldapNames.Count) machine name(s) read from ADAM for cross-reference" -Level INFO
            $ldapSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($n in $ldapNames) { [void]$ldapSet.Add($n) }

            Write-IcLog 'Enumerating VMs in vCenter (this can take a while on a large inventory)...' -Level INFO
            $allVms = @(Get-VM -ErrorAction Stop)
            Write-IcLog "$($allVms.Count) VM(s) in $vc" -Level INFO

            $ageDays = [int]$script:Ctx.Config.OrphanAgeDays
            $cutoff  = (Get-Date).AddDays(-$ageDays)

            $rows = foreach ($vm in $allVms) {
                $isInternal = $vm.Name -match (Get-IcPattern -Name 'InternalVmNameAnchored')
                $inLdap     = $ldapSet.Contains($vm.Name)
                if (-not $isInternal -and $inLdap) { continue }   # a normal, known desktop

                $created = $null
                try { $created = $vm.ExtensionData.Config.CreateDate } catch { }

                $folder = ''
                try { $folder = $vm.Folder.Name } catch { }

                $verdict =
                    if ($isInternal) {
                        'internal instant-clone object - compare against the iccleanup list; delete only via iccleanup'
                    } elseif ($created -and $created -gt $cutoff) {
                        "not in ADAM but created less than $ageDays day(s) ago - probably still provisioning"
                    } else {
                        'not in ADAM - candidate orphaned desktop, verify before removing'
                    }

                [pscustomobject]@{
                    VmName      = $vm.Name
                    PowerState  = $vm.PowerState
                    Folder      = $folder
                    Created     = if ($created) { $created.ToString('s') } else { '' }
                    IsInternal  = $isInternal
                    InAdam      = $inLdap
                    Verdict     = $verdict
                }
            }
            $rows = @($rows)

            if ($rows.Count -eq 0) {
                Write-IcLog 'Every VM in vCenter has a matching Horizon record, and no internal cp-* objects are present.' -Level OK
                Write-IcResult -Item 'orphan report' -Status Pass -Detail 'nothing to review' | Out-Null
                return
            }

            $csv = Join-Path $script:Ctx.Dirs.Results ('orphan-candidates_{0}.csv' -f $script:Ctx.Stamp)
            $rows | Sort-Object IsInternal, VmName | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding utf8

            $internal = @($rows | Where-Object { $_.IsInternal })
            $desktops = @($rows | Where-Object { -not $_.IsInternal })

            Write-Host ''
            Write-IcLog "$($internal.Count) internal cp-* object(s) and $($desktops.Count) unmatched desktop VM(s)" -Level WARN
            foreach ($r in ($rows | Select-Object -First 30)) {
                Write-IcLog ('  {0,-40} {1,-10} {2}' -f $r.VmName, $r.PowerState, $r.Verdict) -Level INFO
            }
            if ($rows.Count -gt 30) { Write-IcLog "  ... and $($rows.Count - 30) more (see the CSV)" -Level INFO }

            Write-IcLog "Report: $csv" -Level OK
            Write-IcResult -Item 'orphan candidates' -Status Warn `
                           -Detail "$($internal.Count) internal, $($desktops.Count) unmatched desktops -> $csv" | Out-Null

            Write-Host ''
            Write-IcLog 'This report never deletes anything. Next steps:' -Level INFO
            Write-IcLog '  cp-* internal objects  -> menu item 5/6 (iccleanup list, then delete the right index)' -Level INFO
            Write-IcLog '  unmatched desktop VMs  -> confirm the pool is really gone, then remove in vCenter' -Level INFO
            Write-IcLog '  stale Horizon records  -> menu item 10 (--scanMachines, then --removeMachine)' -Level INFO
        } catch {
            Write-IcLog "vCenter query failed: $($_.Exception.Message)" -Level ERROR
            Write-IcResult -Item 'orphan report' -Status Fail -Detail $_.Exception.Message | Out-Null
        } finally {
            if ($viServer) {
                try { Disconnect-VIServer -Server $viServer -Confirm:$false -ErrorAction SilentlyContinue } catch { }
                Write-IcLog 'Disconnected from vCenter.' -Level DEBUG
            }
        }
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcPaeVmCleanupMenu.ps1 ----------------------------

function Invoke-IcPaeVmCleanupMenu {
    <#
      Sub-menu for orphaned machine records (pae-VM objects in ADAM): scan
      against Horizon and vCenter, review, and remove with a backup and a
      typed confirmation.
    #>
    [CmdletBinding()] param()

    while ($true) {
        $report = $script:Ctx['PaeVmReport']
        $status = if ($report) {
            '{0}: {1} records, {2} orphans, trusted={3}, scanned {4}' -f $(if ($report.Scope) { $report.Scope } else { 'all pools' }),
                @($report.Rows).Count, @($report.Rows | Where-Object { $_.Orphan }).Count, $report.Trusted, $report.Created.ToString('HH:mm:ss')
        } else { 'no scan yet' }

        Write-Host ''
        Write-Host '  Orphaned machine records (pae-VM)' -ForegroundColor White
        Write-Host "  Last scan: $status" -ForegroundColor DarkGray
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '    S  Scan a pool (or all) against Horizon and vCenter  [read-only]'
        Write-Host '    V  View the last scan'
        Write-Host '    R  Remove orphans from the last scan              [destructive]' -ForegroundColor Yellow
        Write-Host '    ?  How it decides, and what to do first'
        Write-Host '    0  Back'
        Write-Host ''

        $choice = (Read-IcLine -Prompt 'Selection' -Default '0').ToUpperInvariant()
        switch ($choice) {
            '0' { return }
            '?' { Show-IcPaeVmNotes; Wait-IcKey }
            'S' { Invoke-IcPaeVmScan; Wait-IcKey }
            'V' {
                if ($report) { Show-IcPaeVmReport -Report $report } else { Write-IcLog 'No scan in this session yet.' -Level WARN }
                Wait-IcKey
            }
            'R' { Invoke-IcPaeVmRemoval; Wait-IcKey }
            default { Write-IcLog "Not a valid selection: '$choice'" -Level WARN }
        }
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcParentVmMenu.ps1 --------------------------------

function Invoke-IcParentVmMenu {
    <#
      Sub-menu for patching and upgrading ESXi hosts that run instant clones:
      the Disable ParentVMs guidance, a parent VM host report, IcMaint.cmd ON
      and OFF across a host list, and the KB 80369 cluster opt-out attribute.
    #>
    [CmdletBinding()] param()

    while ($true) {
        Write-Host ''
        Write-Host '  Parent VM and ESXi host maintenance' -ForegroundColor White
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '    1  How to disable parent VMs (Console, IcMaint, KB 80369)'
        Write-Host '    2  Host report: parent VMs and maintenance annotations   (PowerCLI, CSV)'
        Write-Host '    3  Drain parent VMs from host(s)      IcMaint -maintenance ON   [destructive]' -ForegroundColor Yellow
        Write-Host '    4  Return host(s) to service          IcMaint -maintenance OFF'
        Write-Host '    5  Set or clear InstantClone.SkipMaintenance on a cluster   (PowerCLI)' -ForegroundColor Yellow
        Write-Host '    0  Back'
        Write-Host ''

        $choice = Read-IcLine -Prompt 'Selection' -Default '0'
        switch ($choice) {

            '1' {
                Show-IcParentVmGuidance
                Show-IcIcMaintSummary
                Wait-IcKey
            }

            '2' {
                Invoke-IcTask -Name 'ParentVmReport' -Body {
                    $vi = Connect-IcParentVmVCenter -Purpose 'Parent VM host report'
                    if (-not $vi) { return }
                    try {
                        $cluster = Read-IcLine -Prompt 'Cluster name (blank = every cluster)' -AllowEmpty
                        $rows = @(Get-IcParentVmHostReport -Server $vi -ClusterName $cluster)
                        if ($rows.Count -eq 0) {
                            Write-IcLog 'No hosts found.' -Level WARN
                            Write-IcResult -Item 'Parent VM host report' -Status Warn -Detail 'no hosts' | Out-Null
                            return
                        }
                        $rows | Format-Table -AutoSize | Out-String | Write-Host
                        $csv = Join-Path $script:Ctx.Dirs.Results ('parentvm-hosts_{0}.csv' -f $script:Ctx.Stamp)
                        $rows | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding utf8
                        $withParents = @($rows | Where-Object { $_.ParentVmCount -gt 0 }).Count
                        Write-IcResult -Item 'Parent VM host report' -Status Info `
                                       -Detail "$($rows.Count) host(s), $withParents with parent VMs -> $csv" | Out-Null
                    } catch {
                        Write-IcLog "Host report failed: $($_.Exception.Message)" -Level ERROR
                        Write-IcResult -Item 'Parent VM host report' -Status Fail -Detail $_.Exception.Message | Out-Null
                    } finally {
                        Disconnect-IcParentVmVCenter -Server $vi
                    }
                }
                Wait-IcKey
            }

            '3' {
                Invoke-IcTask -Name 'ParentVmDrain' -Body {
                    if (-not (Test-IcIcMaintPresent)) { return }
                    Show-IcIcMaintSummary
                    $conn  = Read-IcIcMaintConnection
                    $hosts = @(Read-IcParentVmHostList -Mode ON)
                    if ($hosts.Count -eq 0) {
                        Write-IcLog 'No hosts to process.' -Level WARN
                        return
                    }
                    Write-IcLog ('Hosts: ' + ($hosts -join ', ')) -Level INFO
                    $ok = Confirm-IcDestructive -Action 'IcMaint.cmd -maintenance ON (remove instant-clone parent VMs)' `
                                                -Target ('{0} host(s) via {1}: {2}' -f $hosts.Count, $conn.VCenter, ($hosts -join ', ')) `
                                                -Impact 'Horizon removes the cp-parent VMs from these hosts and places no new ones there until maintenance is turned OFF.' `
                                                -Phrase 'DISABLE'
                    if (-not $ok) { return }
                    Invoke-IcIcMaintBatch -VCenter $conn.VCenter -User $conn.User -HostName $hosts -Mode ON -SkipCertVeri:$conn.SkipCertVeri | Out-Null
                    Write-IcLog 'Run option 4 (OFF) for each host once patching is finished.' -Level WARN
                }
                Wait-IcKey
            }

            '4' {
                Invoke-IcTask -Name 'ParentVmRestore' -Body {
                    if (-not (Test-IcIcMaintPresent)) { return }
                    $conn  = Read-IcIcMaintConnection
                    $hosts = @(Read-IcParentVmHostList -Mode OFF)
                    if ($hosts.Count -eq 0) {
                        Write-IcLog 'No hosts to process.' -Level WARN
                        return
                    }
                    Write-IcLog ('Clearing InstantClone.Maintenance on: ' + ($hosts -join ', ')) -Level INFO
                    if (-not (Read-IcYesNo -Prompt 'Proceed?' -Default $true)) { return }
                    Invoke-IcIcMaintBatch -VCenter $conn.VCenter -User $conn.User -HostName $hosts -Mode OFF -SkipCertVeri:$conn.SkipCertVeri | Out-Null
                }
                Wait-IcKey
            }

            '5' {
                Invoke-IcTask -Name 'ParentVmSkipMaintenance' -Body {
                    $attr = 'InstantClone.SkipMaintenance'
                    $vi = Connect-IcParentVmVCenter -Purpose $attr
                    if (-not $vi) { return }
                    try {
                        $clusterName = Read-IcLine -Prompt 'Cluster name'
                        $cl = Get-Cluster -Server $vi -Name $clusterName -ErrorAction Stop
                        $current = Get-IcAnnotationValue -Entity $cl -Name $attr
                        Write-IcLog "Current $attr on ${clusterName}: '$current'" -Level INFO

                        $set = Read-IcYesNo -Prompt "Set $attr = 1 (exclude the cluster)? No clears it" -Default ($current -ne '1')
                        $value = if ($set) { '1' } else { '' }
                        $impact = if ($set) { 'Horizon skips instant-clone maintenance handling for every host in this cluster (KB 80369).' }
                                  else { 'Horizon resumes instant-clone maintenance handling for this cluster.' }
                        $ok = Confirm-IcDestructive -Action "set $attr = '$value'" -Target "cluster $clusterName" -Impact $impact
                        if (-not $ok) { return }

                        $ca = Get-CustomAttribute -Server $vi -Name $attr -ErrorAction SilentlyContinue | Select-Object -First 1
                        if (-not $ca) { $ca = New-CustomAttribute -Server $vi -Name $attr -TargetType Cluster -ErrorAction Stop }
                        Set-Annotation -Entity $cl -CustomAttribute $ca -Value $value -ErrorAction Stop | Out-Null
                        Write-IcResult -Item "$attr on $clusterName" -Status Changed -Detail "'$current' -> '$value'" | Out-Null
                    } catch {
                        Write-IcLog "Could not update ${attr}: $($_.Exception.Message)" -Level ERROR
                        Write-IcResult -Item $attr -Status Fail -Detail $_.Exception.Message | Out-Null
                    } finally {
                        Disconnect-IcParentVmVCenter -Server $vi
                    }
                }
                Wait-IcKey
            }

            '0' { return }

            default { Write-IcLog "Not a valid selection: '$choice'" -Level WARN }
        }
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcPrereqCheck.ps1 ---------------------------------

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

#endregion

#region ---- PUBLIC\Invoke-IcRawTool.ps1 -------------------------------------

function Invoke-IcRawTool {
    <#
      Escape hatch: run any discovered utility with arbitrary arguments, still
      fully logged and still gated if the arguments look destructive.
    #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'RawTool' -Body {
        if ($script:Ctx.Tools.Count -eq 0) {
            Write-IcLog 'No Horizon utilities were found in the tools folder.' -Level ERROR
            return
        }

        $tools = @($script:KnownTools | Where-Object { $script:Ctx.Tools.ContainsKey($_.Name) })

        Write-Host ''
        Write-Host '    Available utilities' -ForegroundColor White
        Write-Host ('    ' + ('-' * 96)) -ForegroundColor DarkGray
        for ($i = 0; $i -lt $tools.Count; $i++) {
            Write-Host ('    {0,-3} {1,-18} {2}' -f ($i + 1), $tools[$i].Name, $tools[$i].Purpose)
        }
        Write-Host ''

        $pick = Read-IcLine -Prompt "Utility number (1-$($tools.Count))" -Pattern '^\d+$'
        $idx = [int]$pick
        if ($idx -lt 1 -or $idx -gt $tools.Count) { Write-IcLog 'Number out of range.' -Level WARN; return }
        $tool = $tools[$idx - 1].Name

        if (Read-IcYesNo -Prompt "Show $tool help first?" -Default $true) {
            Get-IcToolHelp -ToolName $tool -Show | Out-Null
        }

        $argString = Read-IcLine -Prompt "Arguments for $tool (blank for none)" -AllowEmpty
        $argList = @()
        if ($argString) {
            # Respect quoted arguments.
            $argList = @([regex]::Matches($argString, '(?:[^\s"]+|"[^"]*")+') |
                         ForEach-Object { $_.Value.Trim('"') })
        }

        Write-IcLog ("Command: $tool " + ($argList -join ' ')) -Level INFO

        if ($argString -match (Get-IcPattern -Name 'DestructiveArgument')) {
            if (-not (Confirm-IcDestructive -Action "run $tool with those arguments" `
                                            -Target ($argList -join ' ') `
                                            -Impact 'The arguments look like they change or delete state. Be certain they are correct.')) { return }
        }

        $res = Invoke-IcTool -Label ('raw_' + ($tool -replace '\.\w+$','')) -FilePath $script:Ctx.Tools[$tool] -ArgumentList $argList
        Write-IcResult -Item "$tool $($argList -join ' ')" -Status $(if ($res.Succeeded) { 'Pass' } else { 'Fail' }) `
                       -Detail "exit $($res.ExitCode); log $($res.LogPath)" | Out-Null
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcServiceHealth.ps1 -------------------------------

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

#endregion

#region ---- PUBLIC\Invoke-IcSettings.ps1 ------------------------------------

function Invoke-IcSettings {
    [CmdletBinding()] param()

    while ($true) {
        Write-Host ''
        Write-Host '  Settings' -ForegroundColor White
        Write-Host '  --------' -ForegroundColor DarkGray
        Write-Host ('    1  Tools folder            : {0}' -f $script:Ctx.ToolsPath)
        Write-Host ('    2  Dry-run mode            : {0}' -f $script:Ctx.DryRun)
        Write-Host ('    3  Default vCenter         : {0}' -f $script:Ctx.Config.VCenterServer)
        Write-Host ('    4  Default vCenter user    : {0}' -f $script:Ctx.Config.VCenterUser)
        Write-Host ('    5  Default API server      : {0}' -f $script:Ctx.Config.ApiServer)
        Write-Host ('    6  Default API domain      : {0}' -f $script:Ctx.Config.ApiDomain)
        Write-Host ('    7  Log retention (days)    : {0}' -f $script:Ctx.Config.LogRetentionDays)
        Write-Host ('    8  New-VM grace (days)     : {0}' -f $script:Ctx.Config.OrphanAgeDays)
        Write-Host  '    9  Re-run tool discovery'
        Write-Host ('    A  Horizon Advisor path    : {0}' -f $script:Ctx.Config.HorizonAdvisorPath)
        Write-Host  '    0  Back'
        Write-Host ''
        Write-IcLog 'Settings are saved to instantclonelogs\config.json on exit. Passwords are never stored.' -Level DEBUG

        switch (Read-IcLine -Prompt 'Selection' -Default '0') {
            '1' {
                $p = Read-IcLine -Prompt 'Full path to the tools\bin folder' -Default ([string]$script:Ctx.ToolsPath)
                if (Test-Path -LiteralPath $p) {
                    $script:Ctx.ToolsPath   = (Resolve-Path -LiteralPath $p).Path
                    $script:Ctx.HorizonRoot = Get-IcRootFromToolsPath -ToolsPath $script:Ctx.ToolsPath
                    $script:Ctx.HelpCache   = @{}
                    Update-IcToolInventory
                } else { Write-IcLog "Path not found: $p" -Level ERROR }
            }
            '2' {
                $script:Ctx.DryRun = -not $script:Ctx.DryRun
                Write-IcLog "Dry-run mode is now $($script:Ctx.DryRun)" -Level WARN
            }
            '3' { $script:Ctx.Config.VCenterServer    = Read-IcLine -Prompt 'Default vCenter FQDN' -AllowEmpty -Default ([string]$script:Ctx.Config.VCenterServer) }
            '4' { $script:Ctx.Config.VCenterUser      = Read-IcLine -Prompt 'Default vCenter user' -AllowEmpty -Default ([string]$script:Ctx.Config.VCenterUser) }
            '5' { $script:Ctx.Config.ApiServer        = Read-IcLine -Prompt 'Default Connection Server for the API' -AllowEmpty -Default ([string]$script:Ctx.Config.ApiServer) }
            '6' { $script:Ctx.Config.ApiDomain        = Read-IcLine -Prompt 'Default Horizon admin domain' -AllowEmpty -Default ([string]$script:Ctx.Config.ApiDomain) }
            '7' { $script:Ctx.Config.LogRetentionDays = [int](Read-IcLine -Prompt 'Log retention in days' -Default ([string]$script:Ctx.Config.LogRetentionDays) -Pattern '^\d+$') }
            '8' { $script:Ctx.Config.OrphanAgeDays    = [int](Read-IcLine -Prompt 'Ignore VMs newer than N days in the orphan report' -Default ([string]$script:Ctx.Config.OrphanAgeDays) -Pattern '^\d+$') }
            '9' {
                $script:Ctx.HelpCache = @{}
                if (Resolve-IcToolsPath) { Update-IcToolInventory }
            }
            'A' {
                $p = Read-IcLine -Prompt 'Start-HorizonAdvisor.ps1 or the folder holding it (blank = search)' -AllowEmpty `
                                 -Default ([string]$script:Ctx.Config.HorizonAdvisorPath)
                if ($p -and -not (Test-Path -LiteralPath $p)) { Write-IcLog "Path not found: $p" -Level ERROR }
                else { $script:Ctx.Config.HorizonAdvisorPath = $p }
            }
            '0' { Export-IcConfig; return }
            default { Write-IcLog 'Not a valid selection.' -Level WARN }
        }
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcUnprotectLegacy.ps1 -----------------------------

function Invoke-IcUnprotectLegacy {
    <# IcUnprotect.cmd: the non-interactive predecessor, still shipped on many builds. #>
    [CmdletBinding()] param()

    Invoke-IcTask -Name 'IcUnprotect' -Body {
        if (-not $script:Ctx.Tools.ContainsKey('IcUnprotect.cmd')) {
            Write-IcLog 'IcUnprotect.cmd is not present on this build - use iccleanup.cmd instead.' -Level WARN
            return
        }

        Get-IcToolHelp -ToolName 'IcUnprotect.cmd' -Show | Out-Null

        $argList = Get-IcVcArgumentList -ToolName 'IcUnprotect.cmd'

        Write-Host ''
        Write-Host '    -action values (the utility defaults to unprotect if you omit it)' -ForegroundColor White
        Write-Host '      detect      report the internal VMs that are missing a priming tag or' -ForegroundColor Gray
        Write-Host '                  snapshot - report only, changes nothing. Start here.' -ForegroundColor Green
        Write-Host '      unprotect   clear delete protection, leave the VM in place' -ForegroundColor Gray
        Write-Host '      delete      unprotect and then delete the VM' -ForegroundColor Gray
        Write-Host ''
        Write-Host '    Every filter below is optional, and omitting them all means EVERY internal' -ForegroundColor Gray
        Write-Host '    instant-clone VM this vCenter can see. Multiple values go in one string,' -ForegroundColor Gray
        Write-Host '    comma-separated with no spaces:  -vmType template,replica' -ForegroundColor Gray
        Write-Host ''

        $action = Read-IcLine -Prompt 'Action (detect, unprotect or delete)' -Default 'detect' `
                              -Pattern '^(detect|unprotect|delete)$' -PatternHelp 'Enter detect, unprotect or delete.'
        $argList += @('-action', $action)

        $filters = [System.Collections.Generic.List[string]]::new()

        $vmName = Read-IcLine -Prompt 'Optional -vmName (VM name(s), comma-separated, blank to skip)' -AllowEmpty
        if ($vmName) { $argList += @('-vmName', $vmName); $filters.Add("vmName=$vmName") }

        $vmType = Read-IcLine -Prompt 'Optional -vmType (template|replica|parent, comma-separated, blank to skip)' `
                              -AllowEmpty -Pattern '^(template|replica|parent)(,(template|replica|parent))*$' `
                              -PatternHelp 'Use template, replica and/or parent, comma-separated with no spaces.'
        if ($vmType) { $argList += @('-vmType', $vmType); $filters.Add("vmType=$vmType") }

        $esxHost = Read-IcLine -Prompt 'Optional -host (ESXi host name(s), comma-separated, blank to skip)' -AllowEmpty
        if ($esxHost) { $argList += @('-host', $esxHost); $filters.Add("host=$esxHost") }

        $datastore = Read-IcLine -Prompt 'Optional -datastore (datastore name(s), comma-separated, blank to skip)' -AllowEmpty
        if ($datastore) { $argList += @('-datastore', $datastore); $filters.Add("datastore=$datastore") }

        $domain = Read-IcLine -Prompt 'Optional -domain (AD domain of the clones, blank to skip)' -AllowEmpty
        if ($domain) { $argList += @('-domain', $domain); $filters.Add("domain=$domain") }

        if (Read-IcYesNo -Prompt 'Add -includeFolders (also act on the internal ClonePrep VM folders)?' -Default $false) {
            $argList += '-includeFolders'
            $filters.Add('includeFolders')
        }

        if (-not (Test-IcToolFlag -ToolName 'IcUnprotect.cmd' -Flag @('-action'))) { return }

        $target = if ($filters.Count -gt 0) { $filters -join '; ' } else { 'ALL internal instant-clone VMs (no filters given)' }
        if ($action -eq 'detect') {
            Write-IcLog "Detect only - nothing is changed. Scope: $target" -Level INFO
        }
        if ($action -eq 'delete') {
            if (-not (Confirm-IcDestructive -Action 'delete internal instant-clone VMs' -Target $target `
                                            -Impact 'The VMs are unprotected and removed from vCenter. This cannot be undone.')) { return }
        } elseif ($action -eq 'unprotect') {
            Write-IcLog "Unprotect only - objects stay in vCenter but lose delete protection ($target)." -Level INFO
            Write-IcLog 'There is no supported way to re-protect a VM afterwards.' -Level WARN
            if (-not (Read-IcYesNo -Prompt 'Proceed?' -Default $false)) { return }
        }

        $res = Invoke-IcTool -Label "icunprotect_$action" -FilePath $script:Ctx.Tools['IcUnprotect.cmd'] -ArgumentList $argList
        $status = if ($res.Succeeded) { if ($action -eq 'detect') { 'Pass' } else { 'Changed' } } else { 'Fail' }
        Write-IcResult -Item "IcUnprotect -action $action" -Status $status -Detail "target=$target; exit $($res.ExitCode); log $($res.LogPath)" | Out-Null
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcVdmAdminMenu.ps1 --------------------------------

function Invoke-IcVdmAdminMenu {
    <#
      Sub-menu for vdmadmin.exe, covering every command option in the Horizon
      8 Administration guide (-A -F -H -I -L -M -N -O -P -Q -R -S -T -U -V -X).
      Read-only forms run straight away and save their output; state-changing
      forms need a typed confirmation. Forms that put a password on the
      command line are not offered.
    #>
    [CmdletBinding()] param()

    if (-not $script:Ctx.Tools.ContainsKey('vdmadmin.exe')) {
        Write-IcLog 'vdmadmin.exe is not present in the tools folder on this server.' -Level ERROR
        Wait-IcKey
        return
    }

    while ($true) {
        Write-Host ''
        Write-Host '  vdmadmin command-line administration' -ForegroundColor White
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '    A  Agent logging and IP address override'
        Write-Host '    F  Update foreign security principals            [changes AD]' -ForegroundColor Yellow
        Write-Host '    H  Health monitors'
        Write-Host '    I  Reports and Syslog-format event logging'
        Write-Host '    L  Assign or unassign dedicated machines         [changes state]' -ForegroundColor Yellow
        Write-Host '    M  Machine information and space reclamation'
        Write-Host '    N  Domain filters'
        Write-Host '    O  Machines of unentitled users'
        Write-Host '    P  Policies of unentitled users'
        Write-Host '    Q  Clients in kiosk mode'
        Write-Host '    R  First user of a machine (agents before 5.1)'
        Write-Host '    S  Remove a Connection Server entry              [destructive]' -ForegroundColor Yellow
        Write-Host '    T  Secondary credentials for administrators'
        Write-Host '    U  Information about a user'
        Write-Host '    V  Unlock or lock machines                       [changes state]' -ForegroundColor Yellow
        Write-Host '    X  LDAP collisions and schema master'
        Write-Host '    ?  Authentication, safety and what is not offered'
        Write-Host '    0  Back'
        Write-Host ''

        $choice = Read-IcLine -Prompt 'Selection' -Default '0'
        switch ($choice) {
            'A' { Invoke-IcVdmAdminAgent; Wait-IcKey }
            'F' { Invoke-IcVdmAdminFsp; Wait-IcKey }
            'H' { Invoke-IcVdmAdminHealth; Wait-IcKey }
            'I' { Invoke-IcVdmAdminReport; Wait-IcKey }
            'L' { Invoke-IcVdmAdminAssign; Wait-IcKey }
            'M' { Invoke-IcVdmAdminMachine; Wait-IcKey }
            'N' { Invoke-IcVdmAdminDomainFilter; Wait-IcKey }
            'O' { Invoke-IcVdmAdminUnentitled -Option O; Wait-IcKey }
            'P' { Invoke-IcVdmAdminUnentitled -Option P; Wait-IcKey }
            'Q' { Invoke-IcVdmAdminKiosk; Wait-IcKey }
            'R' { Invoke-IcVdmAdminFirstUser; Wait-IcKey }
            'S' { Invoke-IcVdmAdminServerRemove; Wait-IcKey }
            'T' { Invoke-IcVdmAdminDomainAuth; Wait-IcKey }
            'U' { Invoke-IcVdmAdminUserInfo; Wait-IcKey }
            'V' { Invoke-IcVdmAdminLock; Wait-IcKey }
            'X' { Invoke-IcVdmAdminCollision; Wait-IcKey }
            '?' { Show-IcVdmAdminNotes; Wait-IcKey }
            '0' { return }
            default { Write-IcLog "Not a valid selection: '$choice'" -Level WARN }
        }
    }
}

#endregion

#region ---- PUBLIC\Invoke-IcVdmUtilMenu.ps1 ---------------------------------

function Invoke-IcVdmUtilMenu {
    <#
      Sub-menu for vdmutil.cmd: True SSO enrollment servers, connectors and
      SAML authenticators, and URL content redirection settings. vdmutil
      prompts for the administrator password itself, so every run is
      console-attached.
    #>
    [CmdletBinding()] param()

    $tool = 'vdmutil.cmd'
    if (-not $script:Ctx.Tools.ContainsKey($tool)) {
        Write-IcLog "$tool is not present in the tools folder on this server." -Level ERROR
        Wait-IcKey
        return
    }

    $auth = @()
    while ($true) {
        $account = if ($auth.Count -eq 6) { "$($auth[3])\$($auth[1])" } else { 'not set' }
        Write-Host ''
        Write-Host '  True SSO and URL content redirection (vdmutil)' -ForegroundColor White
        Write-Host "  Account: $account" -ForegroundColor DarkGray
        Write-Host '  ------------------------------------------------------------------' -ForegroundColor DarkGray
        Write-Host '    E  True SSO enrollment servers                    [changes state]' -ForegroundColor Yellow
        Write-Host '    C  True SSO connectors                            [changes state]' -ForegroundColor Yellow
        Write-Host '    A  True SSO authenticators                        [changes state]' -ForegroundColor Yellow
        Write-Host '    U  URL content redirection settings               [changes state]' -ForegroundColor Yellow
        Write-Host '    K  Change the sign-in account'
        Write-Host '    ?  Authentication, safety and documentation notes'
        Write-Host '    0  Back'
        Write-Host ''

        $choice = Read-IcLine -Prompt 'Selection' -Default '0'
        if ($choice -eq '0') { return }
        if ($choice -eq '?') { Show-IcVdmUtilNotes; Wait-IcKey; continue }
        if ($choice -notin @('E', 'C', 'A', 'U', 'K')) {
            Write-IcLog "Not a valid selection: '$choice'" -Level WARN
            continue
        }

        if ($choice -eq 'K' -or $auth.Count -eq 0) {
            try {
                $auth = @(Read-IcAdminCliAuth -Tool $tool)
            } catch {
                Write-IcLog $_.Exception.Message -Level ERROR
                $auth = @()
                Wait-IcKey
                continue
            }
            if ($choice -eq 'K') { continue }
        }

        switch ($choice) {
            'E' { Invoke-IcVdmUtilEnrollment -AuthArgument $auth; Wait-IcKey }
            'C' { Invoke-IcVdmUtilConnector -AuthArgument $auth; Wait-IcKey }
            'A' { Invoke-IcVdmUtilAuthenticator -AuthArgument $auth; Wait-IcKey }
            'U' { Invoke-IcVdmUtilUrlSetting -AuthArgument $auth; Wait-IcKey }
        }
    }
}

#endregion

#region ---- PUBLIC\Start-IcMaintenanceConsole.ps1 ---------------------------

function Start-IcMaintenanceConsole {
    <#
    .SYNOPSIS
        Run a Horizon maintenance session: set up logging, discover the
        utilities, then either show the menu or run one task headless.

    .DESCRIPTION
        This is the single entry point. It replaces the old Start-IcSession,
        with three deliberate differences:

          * Everything it needs arrives as a parameter. Start-IcSession read
            $Task, $LogRoot, $ToolsPath and $NoBanner out of its caller's
            scope, which worked only because the whole toolkit was one file.
          * It RETURNS an exit code instead of calling exit, so it is safe to
            call from another script, from a scheduled-task wrapper, or from
            a test. Pass -ExitWithCode to get the old behaviour.
          * The task list comes from Data\menu.psd1, so -Task and the menu
            can never disagree about what exists.

        Exit code is 0 when the session logged no errors, 1 when it did, and
        2 when logging itself could not be set up.

    .PARAMETER ToolsPath
        Full path to <HorizonRoot>\Server\tools\bin. Omit to auto-discover.

    .PARAMETER LogRoot
        Where to write instantclonelogs. Defaults to a folder of that name
        beside the script, or beside the current directory when the module is
        imported rather than run from the generated single file.

    .PARAMETER Task
        A task name from menu.psd1. 'Menu' (the default) is interactive;
        every other value runs one task and returns.

    .PARAMETER DryRun
        Reporting runs for real; anything destructive is logged and skipped.

    .PARAMETER NoBanner
        Suppress the title block.

    .PARAMETER ScriptRoot
        The folder the session should consider "where I live" - used for the
        default log root. The generated launcher passes its own $PSScriptRoot.

    .PARAMETER ExitWithCode
        Call exit with the session's exit code instead of returning it. The
        generated single-file script uses this; nothing else should.

    .EXAMPLE
        Start-IcMaintenanceConsole

    .EXAMPLE
        Start-IcMaintenanceConsole -Task DbChkScan -DryRun

    .EXAMPLE
        $code = Start-IcMaintenanceConsole -Task PrereqCheck -NoBanner
        if ($code -ne 0) { 'prerequisites failed' }
    #>
    [OutputType([int])]
    [CmdletBinding()]
    param(
        [string]$ToolsPath,

        [string]$LogRoot,

        # Validated at run time against menu.psd1 rather than with a literal
        # ValidateSet, so adding a task is a data change. build.ps1 does
        # generate a literal ValidateSet for the single-file launcher, where
        # the operator wants the error before anything runs.
        [ArgumentCompleter({ Get-IcTaskNameCompletion @args })]
        [string]$Task = 'Menu',

        [switch]$DryRun,

        [switch]$NoBanner,

        [string]$ScriptRoot,

        [switch]$ExitWithCode
    )

    # Data first: the menu, the config template, the tool list and every
    # pattern come from Data\*.psd1, and a bad data file should fail here
    # rather than half way through a cleanup.
    Initialize-IcData
    $menu = Get-IcMenuDefinition

    if (-not $menu.Tasks.Contains($Task)) {
        throw ("Unknown task '{0}'. Valid tasks: {1}" -f $Task, ($menu.TaskNames -join ', '))
    }

    if (-not $ScriptRoot) {
        $ScriptRoot = if ($script:ScriptRoot) { $script:ScriptRoot } else { (Get-Location).Path }
    }

    $ctx = Initialize-IcContext -ScriptRoot $ScriptRoot -DryRun:$DryRun

    $root = if ($LogRoot) { $LogRoot } else { Join-Path $ScriptRoot 'instantclonelogs' }

    try {
        Initialize-IcLogging -Root $root
    } catch {
        Write-Host "FATAL: $($_.Exception.Message)" -ForegroundColor Red
        Write-Host 'Pick a writable folder with -LogRoot, or run from a writable location.' -ForegroundColor Yellow
        if ($ExitWithCode) { exit 2 }
        return 2
    }

    Show-IcBanner -Quiet:$NoBanner

    $ctx.Interactive = ($Task -eq 'Menu') -and [System.Environment]::UserInteractive
    Write-IcLog ("Interactive: {0}   Requested task: {1}   Dry run: {2}" -f $ctx.Interactive, $Task, $ctx.DryRun) -Level DEBUG

    Import-IcConfig

    if (-not (Test-IcElevated)) {
        Write-IcLog 'This session is NOT elevated. The Horizon utilities, service control and ADAM access will fail.' -Level WARN
        Write-IcLog 'Close this window and start PowerShell 7 with "Run as administrator".' -Level WARN
    }

    if (Resolve-IcToolsPath -Override $ToolsPath) {
        Update-IcToolInventory
    } else {
        Write-IcLog 'Continuing without the Horizon utilities: only the reporting and log tasks will work.' -Level WARN
    }

    if ($ctx.DryRun) {
        Write-IcLog 'DRY-RUN mode: reporting runs for real, destructive actions are logged and skipped.' -Level WARN
    }

    $command = $menu.Tasks[$Task].Command

    try {
        if (-not (Get-Command -Name $command -CommandType Function -ErrorAction Ignore)) {
            throw "Task '$Task' maps to '$command', which does not exist in this build."
        }
        & $command
    } finally {
        Export-IcConfig
        Export-IcResults
        Show-IcSessionSummary
        Write-IcLog 'Session ended.' -Level INFO -NoConsole
    }

    $code = if ($ctx.ErrorCount -gt 0) { 1 } else { 0 }
    if ($ExitWithCode) { exit $code }
    return $code
}

#endregion

#region ============================== MAIN ==================================

# In the generated single file this is the only statement that runs at load.
# -ExitWithCode makes the process exit code the session's exit code:
#   0  no errors logged
#   1  at least one error logged
#   2  the log tree could not be created
$icSession = @{
    ToolsPath    = $ToolsPath
    LogRoot      = $LogRoot
    Task         = $Task
    DryRun       = [bool]$DryRun
    NoBanner     = [bool]$NoBanner
    ScriptRoot   = $script:ScriptRoot
    ExitWithCode = $true
}

Start-IcMaintenanceConsole @icSession

#endregion
