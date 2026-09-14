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
