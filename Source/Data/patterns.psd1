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
