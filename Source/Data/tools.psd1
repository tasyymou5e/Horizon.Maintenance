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
