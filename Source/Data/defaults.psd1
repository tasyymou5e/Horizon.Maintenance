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
