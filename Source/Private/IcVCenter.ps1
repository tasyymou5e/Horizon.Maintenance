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
