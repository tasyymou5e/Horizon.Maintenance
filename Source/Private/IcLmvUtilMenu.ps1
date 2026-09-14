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
