<#
  Orphaned pae-VM cleanup (menu item 23): name matching, the orphan
  decision, selection parsing, the scan's trust rules, and every gate in
  front of a delete. Nothing here touches LDAP, Horizon or vCenter.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '_Common.ps1')

    # PowerCLI is not installed on the build box; Pester can only mock a
    # command that exists.
    if (-not (Get-Command Get-VM -ErrorAction SilentlyContinue)) {
        function global:Get-VM { [CmdletBinding()] param($Server) }
    }

    function global:New-IcPaeVmTestRow {
        param([string]$Name, [string]$Dns = '', [string]$Moid = '', [string]$Path = '', [string]$Cn = '', $Created = $null,
              [string]$Rdn = ([guid]::NewGuid().ToString()))
        [pscustomobject]@{
            DN           = "CN=$Rdn,OU=Servers,DC=vdi,DC=vmware,DC=int"
            CN           = $Cn
            DisplayName  = $Name
            IpHostNumber = $Dns
            MOID         = $Moid
            VmPath       = $Path
            WhenCreated  = $Created
        }
    }

    function global:New-IcPaeVmTestReport {
        param([bool]$Trusted = $true, [datetime]$Created = (Get-Date))
        $rows = @(
            [pscustomobject]@{ No = 1;  DisplayName = 'orphan-1'; IpHostNumber = ''; Orphan = $true;  NoName = $false; Verdict = 'ORPHAN'; DN = 'CN=a1,OU=Servers,DC=vdi,DC=vmware,DC=int'; Pool = 'Pool A'; PoolDN = 'CN=poola,OU=Server Groups,DC=vdi,DC=vmware,DC=int' }
            [pscustomobject]@{ No = 2;  DisplayName = 'orphan-2'; IpHostNumber = ''; Orphan = $true;  NoName = $false; Verdict = 'ORPHAN'; DN = 'CN=a2,OU=Servers,DC=vdi,DC=vmware,DC=int'; Pool = '';       PoolDN = '' }
            [pscustomobject]@{ No = ''; DisplayName = 'kept';     IpHostNumber = ''; Orphan = $false; NoName = $false; Verdict = 'known';  DN = 'CN=k1,OU=Servers,DC=vdi,DC=vmware,DC=int'; Pool = '';       PoolDN = '' }
            [pscustomobject]@{ No = ''; DisplayName = '';         IpHostNumber = ''; Orphan = $false; NoName = $true;  Verdict = 'noname'; DN = 'CN=n1,OU=Servers,DC=vdi,DC=vmware,DC=int'; Pool = '';       PoolDN = '' }
        )
        @{
            Created = $Created; Scope = 'all pools'; Rows = $rows; Csv = 'x.csv'; Trusted = $Trusted; Reason = 'test'
            HorizonServer = 'cs01'; HorizonCount = 1; VCenters = @('vc01'); VCenterCount = 1; LdapServer = 'localhost:389'
            NamingContext = 'DC=vdi,DC=vmware,DC=int'
        }
    }

    function global:Remove-IcTestSession {
        param([string]$Path)
        if ($Path -and (Test-Path -LiteralPath $Path)) { Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Get-IcShortName' {
    It 'turns <In> into <Out>' -ForEach @(
        @{ In = 'VDI-001.corp.local'; Out = 'vdi-001' }
        @{ In = 'VDI-001';            Out = 'vdi-001' }
        @{ In = '  Pool-A.x  ';       Out = 'pool-a' }
        @{ In = '';                   Out = '' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ In = $In; Out = $Out } {
            param($In, $Out)
            Get-IcShortName $In | Should -Be $Out
        }
    }
}

Describe 'ConvertTo-IcPaeVmRow and Get-IcPaeVmCandidateName' {
    It 'reads lower-case LDAP attribute names and leaves missing ones empty' {
        InModuleScope 'HorizonMaintenance' {
            $when = Get-Date '2026-01-02'
            $row = ConvertTo-IcPaeVmRow -Properties @{
                distinguishedname = @('CN=x,OU=Servers,DC=vdi,DC=vmware,DC=int')
                cn                = @('x')
                'pae-displayname' = @('VDI-9')
                whencreated       = @($when)
            }
            $row.DisplayName      | Should -Be 'VDI-9'
            $row.IpHostNumber     | Should -Be ''
            $row.WhenCreated      | Should -Be $when
            # whenCreated is UTC in the directory; the row says so.
            $row.WhenCreated.Kind | Should -Be ([System.DateTimeKind]::Utc)
        }
    }

    It 'matches on display name, ipHostNumber and the VM path leaf' {
        InModuleScope 'HorizonMaintenance' {
            $row = New-IcPaeVmTestRow -Name 'VDI-1' -Dns 'vdi-1b.corp.local' -Path '/DC/vm/Pool/VDI-1C'
            Get-IcPaeVmCandidateName -Row $row | Should -Be @('vdi-1', 'vdi-1b', 'vdi-1c')
        }
    }

    It 'does not treat an ipHostNumber that is an IP address (<Ip>) as a name' -ForEach @(
        @{ Ip = '10.1.2.3' }
        @{ Ip = ' 192.168.0.40 ' }
        @{ Ip = 'fe80::1' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Ip = $Ip } {
            param($Ip)
            @(Get-IcPaeVmCandidateName -Row (New-IcPaeVmTestRow -Name '' -Dns $Ip)).Count | Should -Be 0
            $r = Test-IcPaeVmOrphan -Row (New-IcPaeVmTestRow -Name '' -Dns $Ip) -Index (New-IcPaeVmIndex)
            $r.NoName | Should -BeTrue
            $r.Orphan | Should -BeFalse
        }
    }

    It 'has no names for a record with none' {
        InModuleScope 'HorizonMaintenance' {
            @(Get-IcPaeVmCandidateName -Row (New-IcPaeVmTestRow -Name '')).Count | Should -Be 0
        }
    }
}

Describe 'Test-IcPaeVmOrphan' {
    BeforeAll {
        $global:IcPaeIndex = & (Get-Module HorizonMaintenance) {
            New-IcPaeVmIndex -HorizonItem @(
                [pscustomobject]@{ id = 'hv-id-1'; name = 'VDI-001'; dns_name = 'vdi-001.corp.local' }
            ) -VCenterVm @(
                [pscustomobject]@{
                    Name          = 'VDI-002'
                    Guest         = [pscustomobject]@{ HostName = 'guest-002.corp.local' }
                    ExtensionData = [pscustomobject]@{ MoRef = [pscustomobject]@{ Value = 'vm-77' } }
                }
            )
        }
    }

    It '<Case>' -ForEach @(
        @{ Case = 'known to Horizon by name is kept';          Name = 'vdi-001'; Dns = '';                    Moid = '';      Cn = '';        Orphan = $false; InHv = $true;  InVc = $false }
        @{ Case = 'known to Horizon by id is kept';            Name = 'other';   Dns = '';                    Moid = '';      Cn = 'hv-id-1'; Orphan = $false; InHv = $true;  InVc = $false }
        @{ Case = 'in vCenter by VM name is kept';             Name = 'VDI-002'; Dns = '';                    Moid = '';      Cn = '';        Orphan = $false; InHv = $false; InVc = $true }
        @{ Case = 'in vCenter by guest host name is kept';     Name = 'x';       Dns = 'guest-002.other.net'; Moid = '';      Cn = '';        Orphan = $false; InHv = $false; InVc = $true }
        @{ Case = 'in vCenter by MoRef is kept';               Name = 'x';       Dns = '';                    Moid = 'vm-77'; Cn = '';        Orphan = $false; InHv = $false; InVc = $true }
        @{ Case = 'in neither is an orphan';                   Name = 'VDI-404'; Dns = 'vdi-404.corp.local';  Moid = 'vm-1';  Cn = '';        Orphan = $true;  InHv = $false; InVc = $false }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters $_ {
            param($Name, $Dns, $Moid, $Cn, $Orphan, $InHv, $InVc)
            $r = Test-IcPaeVmOrphan -Row (New-IcPaeVmTestRow -Name $Name -Dns $Dns -Moid $Moid -Cn $Cn) -Index $global:IcPaeIndex
            $r.Orphan    | Should -Be $Orphan
            $r.InHorizon | Should -Be $InHv
            $r.InVCenter | Should -Be $InVc
        }
    }

    It 'never calls a record with no name an orphan' {
        InModuleScope 'HorizonMaintenance' {
            $r = Test-IcPaeVmOrphan -Row (New-IcPaeVmTestRow -Name '') -Index $global:IcPaeIndex
            $r.NoName | Should -BeTrue
            $r.Orphan | Should -BeFalse
        }
    }

    It 'never calls a record inside the grace period an orphan' {
        InModuleScope 'HorizonMaintenance' {
            $row = New-IcPaeVmTestRow -Name 'VDI-NEW' -Created (Get-Date)
            (Test-IcPaeVmOrphan -Row $row -Index $global:IcPaeIndex -Cutoff (Get-Date).AddDays(-1)).Orphan | Should -BeFalse
            $old = New-IcPaeVmTestRow -Name 'VDI-OLD' -Created (Get-Date).AddDays(-10)
            (Test-IcPaeVmOrphan -Row $old -Index $global:IcPaeIndex -Cutoff (Get-Date).AddDays(-1)).Orphan | Should -BeTrue
        }
    }
}

Describe 'ConvertFrom-IcIndexSelection' {
    It 'parses "<Text>" with max <Max>' -ForEach @(
        @{ Text = 'A';         Max = 3; Out = @(1, 2, 3) }
        @{ Text = 'all';       Max = 2; Out = @(1, 2) }
        @{ Text = '2';         Max = 3; Out = @(2) }
        @{ Text = '3,1,1';     Max = 3; Out = @(1, 3) }
        @{ Text = '1, 4-6';    Max = 6; Out = @(1, 4, 5, 6) }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Text = $Text; Max = $Max; Out = $Out } {
            param($Text, $Max, $Out)
            ConvertFrom-IcIndexSelection -Text $Text -Max $Max | Should -Be $Out
        }
    }

    It 'rejects "<Text>"' -ForEach @(
        @{ Text = '' }; @{ Text = '0' }; @{ Text = '4' }; @{ Text = '3-1' }; @{ Text = 'x' }; @{ Text = '1;2' }
        @{ Text = '99999999999' }; @{ Text = '1-99999999999' }; @{ Text = '1-' }; @{ Text = ',' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Text = $Text } {
            param($Text)
            ConvertFrom-IcIndexSelection -Text $Text -Max 3 | Should -BeNullOrEmpty
        }
    }
}

Describe 'Get-IcPaeVmHorizonInventory' {
    BeforeEach { $global:IcTest.Session = New-IcTestSession 'icpaehv' }
    AfterEach  { Remove-IcTestSession $global:IcTest.Session }

    It 'stops without querying when login fails' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Connect-IcHorizonApi { $false }
            Mock -ModuleName HorizonMaintenance Invoke-IcApiGet { throw 'should not be called' }
            (Get-IcPaeVmHorizonInventory 6>$null).Ok | Should -BeFalse
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcApiGet -Times 0 -Exactly
        }
    }

    It 'is not trusted when a query logged a failure, and still logs out' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Connect-IcHorizonApi { (Get-IcContext).Api = @{ Server = 'cs01' }; $true }
            Mock -ModuleName HorizonMaintenance Disconnect-IcHorizonApi { }
            Mock -ModuleName HorizonMaintenance Invoke-IcApiGet {
                if ($PathTemplate -match 'rds') { Write-IcLog 'GET failed' -Level WARN; return @() }
                @([pscustomobject]@{ id = '1'; name = 'vdi-1' })
            }
            (Get-IcPaeVmHorizonInventory 6>$null).Ok | Should -BeFalse
            Should -Invoke -ModuleName HorizonMaintenance Disconnect-IcHorizonApi -Times 1 -Exactly
        }
    }

    It 'is not trusted when Horizon returns nothing at all' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Connect-IcHorizonApi { (Get-IcContext).Api = @{ Server = 'cs01' }; $true }
            Mock -ModuleName HorizonMaintenance Disconnect-IcHorizonApi { }
            Mock -ModuleName HorizonMaintenance Invoke-IcApiGet { @() }
            (Get-IcPaeVmHorizonInventory 6>$null).Ok | Should -BeFalse
        }
    }

    It 'combines machines and RDS hosts' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Connect-IcHorizonApi { (Get-IcContext).Api = @{ Server = 'cs01' }; $true }
            Mock -ModuleName HorizonMaintenance Disconnect-IcHorizonApi { }
            Mock -ModuleName HorizonMaintenance Invoke-IcApiGet { @([pscustomobject]@{ id = $PathTemplate; name = 'n' }) }
            $r = Get-IcPaeVmHorizonInventory 6>$null
            $r.Ok          | Should -BeTrue
            $r.Items.Count | Should -Be 2
        }
    }
}

Describe 'Get-IcPaeVmVCenterInventory' {
    BeforeEach { $global:IcTest.Session = New-IcTestSession 'icpaevc' }
    AfterEach  { Remove-IcTestSession $global:IcTest.Session; $global:IcPaeAnswers = $null }

    It 'is not trusted when the connection fails' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Connect-IcParentVmVCenter { $null }
            Mock -ModuleName HorizonMaintenance Read-IcYesNo { $false }
            (Get-IcPaeVmVCenterInventory 6>$null).Ok | Should -BeFalse
        }
    }

    It 'collects from every vCenter the operator adds, and disconnects each' {
        $global:IcPaeAnswers = [System.Collections.Queue]::new(@($true, $false))
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Connect-IcParentVmVCenter { [pscustomobject]@{ Name = "vc$([guid]::NewGuid().ToString('n').Substring(0,4))" } }
            Mock -ModuleName HorizonMaintenance Disconnect-IcParentVmVCenter { }
            Mock -ModuleName HorizonMaintenance Read-IcYesNo { $global:IcPaeAnswers.Dequeue() }
            Mock -ModuleName HorizonMaintenance Get-VM -RemoveParameterType Server { @([pscustomobject]@{ Name = 'a' }, [pscustomobject]@{ Name = 'b' }) }
            $r = Get-IcPaeVmVCenterInventory 6>$null
            $r.Ok             | Should -BeTrue
            $r.VCenters.Count | Should -Be 2
            $r.Vms.Count      | Should -Be 4
            Should -Invoke -ModuleName HorizonMaintenance Disconnect-IcParentVmVCenter -Times 2 -Exactly
        }
    }

    It 'is not trusted when a vCenter returns no VMs' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Connect-IcParentVmVCenter { [pscustomobject]@{ Name = 'vc01' } }
            Mock -ModuleName HorizonMaintenance Disconnect-IcParentVmVCenter { }
            Mock -ModuleName HorizonMaintenance Read-IcYesNo { $false }
            Mock -ModuleName HorizonMaintenance Get-VM -RemoveParameterType Server { }
            (Get-IcPaeVmVCenterInventory 6>$null).Ok | Should -BeFalse
        }
    }
}

Describe 'Invoke-IcPaeVmScan' {
    BeforeEach {
        $global:IcTest.Session = New-IcTestSession 'icpaescan'
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Config = @{ OrphanAgeDays = 1 }
            Mock -ModuleName HorizonMaintenance Resolve-IcHorizonNamingContext { 'DC=vdi,DC=vmware,DC=int' }
            Mock -ModuleName HorizonMaintenance Test-IcPaeVmSchema { @{ CanScan = $true; Reasons = @(); Missing = @() } }
            Mock -ModuleName HorizonMaintenance Read-IcYesNo { $true }
            Mock -ModuleName HorizonMaintenance Read-IcPaeVmEntry {
                , @(
                    (New-IcPaeVmTestRow -Name 'VDI-001' -Rdn 'm1' -Created (Get-Date).AddDays(-30))
                    (New-IcPaeVmTestRow -Name 'VDI-002' -Rdn 'm2' -Created (Get-Date).AddDays(-30))
                    (New-IcPaeVmTestRow -Name 'VDI-404' -Rdn 'm3' -Created (Get-Date).AddDays(-30))
                    (New-IcPaeVmTestRow -Name 'VDI-405' -Rdn 'm4' -Created (Get-Date).AddDays(-30))
                )
            }
            Mock -ModuleName HorizonMaintenance Read-IcPaeVmPool {
                ConvertTo-IcPaeVmPoolMap -Pool @(
                    [pscustomobject]@{ Id = 'poola'; Name = 'Pool A'; DN = 'CN=poola,OU=Server Groups,DC=vdi,DC=vmware,DC=int'; Members = @('CN=m1,OU=Servers,DC=vdi,DC=vmware,DC=int', 'CN=m3,OU=Servers,DC=vdi,DC=vmware,DC=int') }
                    [pscustomobject]@{ Id = 'poolb'; Name = 'Pool B'; DN = 'CN=poolb,OU=Server Groups,DC=vdi,DC=vmware,DC=int'; Members = @('CN=m2,OU=Servers,DC=vdi,DC=vmware,DC=int') }
                )
            }
            Mock -ModuleName HorizonMaintenance Get-IcPaeVmHorizonInventory {
                @{ Ok = $true; Server = 'cs01'; Items = @([pscustomobject]@{ id = '1'; name = 'VDI-001' }) }
            }
            Mock -ModuleName HorizonMaintenance Get-IcPaeVmVCenterInventory {
                @{ Ok = $true; VCenters = @('vc01'); Vms = @([pscustomobject]@{ Name = 'VDI-002' }) }
            }
        }
    }
    AfterEach { Remove-IcTestSession $global:IcTest.Session }

    It 'classifies every record, writes the CSV and keeps a trusted report' {
        InModuleScope 'HorizonMaintenance' {
            Invoke-IcPaeVmScan 6>$null
            $report = (Get-IcContext)['PaeVmReport']
            $report.Trusted | Should -BeTrue
            $report.Scope   | Should -Be 'all pools'
            @($report.Rows).Count | Should -Be 4
            @($report.Rows | Where-Object Orphan).DisplayName | Should -Be @('VDI-404', 'VDI-405')
            ($report.Rows | Where-Object DisplayName -eq 'VDI-404').Pool   | Should -Be 'Pool A'
            ($report.Rows | Where-Object DisplayName -eq 'VDI-404').PoolDN | Should -Match '^CN=poola,OU=Server Groups,'
            ($report.Rows | Where-Object DisplayName -eq 'VDI-405').Pool   | Should -Be ''
            Test-Path -LiteralPath $report.Csv | Should -BeTrue
            (Import-Csv -LiteralPath $report.Csv)[0].PSObject.Properties.Name | Should -Contain 'Pool'
            $report.NamingContext | Should -Be 'DC=vdi,DC=vmware,DC=int'
            Should -Invoke -ModuleName HorizonMaintenance Read-IcPaeVmEntry -Times 1 -Exactly -ParameterFilter { $NamingContext -eq 'DC=vdi,DC=vmware,DC=int' }
            Should -Invoke -ModuleName HorizonMaintenance Read-IcPaeVmPool  -Times 1 -Exactly -ParameterFilter { $NamingContext -eq 'DC=vdi,DC=vmware,DC=int' }
        }
    }

    It 'numbers the orphans 1..n in the order shown, the CSV and removal use' {
        InModuleScope 'HorizonMaintenance' {
            Invoke-IcPaeVmScan 6>$null
            $report = (Get-IcContext)['PaeVmReport']
            @($report.Rows).DisplayName | Should -Be @('VDI-404', 'VDI-405', 'VDI-001', 'VDI-002')
            @($report.Rows).No          | Should -Be @(1, 2, '', '')
            $csv = @(Import-Csv -LiteralPath $report.Csv)
            @($csv[0].PSObject.Properties.Name)[0] | Should -Be 'No'
            @($csv.No) | Should -Be @('1', '2', '', '')
            @($csv[0].PSObject.Properties.Name) | Should -Contain 'IpHostNumber'
            @($csv[0].PSObject.Properties.Name) | Should -Not -Contain 'DnsName'
        }
    }

    It 'drops the previous report before it starts, so a failed rescan leaves nothing to remove from' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext)['PaeVmReport'] = New-IcPaeVmTestReport
            Mock -ModuleName HorizonMaintenance Read-IcPaeVmEntry { $null }
            Invoke-IcPaeVmScan 6>$null
            (Get-IcContext)['PaeVmReport'] | Should -BeNullOrEmpty
        }
    }

    It 'marks the report untrusted when full visibility is not confirmed' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcYesNo { $false } -ParameterFilter { $Prompt -match 'MACHINE_VIEW' }
            Invoke-IcPaeVmScan 6>$null
            $report = (Get-IcContext)['PaeVmReport']
            $report.Trusted | Should -BeFalse
            $report.Reason  | Should -Match 'visibility'
            Should -Invoke -ModuleName HorizonMaintenance Read-IcYesNo -Times 1 -Exactly -ParameterFilter { $Prompt -match 'GLOBAL_CONFIG_VIEW' -and $Default -eq $false }
        }
    }

    It 'stops before reading ADAM when no Horizon partition is found' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Resolve-IcHorizonNamingContext { $null }
            Invoke-IcPaeVmScan 6>$null
            (Get-IcContext)['PaeVmReport'] | Should -BeNullOrEmpty
            @((Get-IcContext).Results | Where-Object { $_.Status -eq 'Fail' }).Count | Should -Be 1
            Should -Invoke -ModuleName HorizonMaintenance Test-IcPaeVmSchema -Times 0 -Exactly
            Should -Invoke -ModuleName HorizonMaintenance Read-IcPaeVmEntry -Times 0 -Exactly
        }
    }

    It 'stops before reading ADAM when the schema check refuses' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Test-IcPaeVmSchema { @{ CanScan = $false; Reasons = @('the schema has no pae-VM class'); Missing = @('pae-VM') } }
            Invoke-IcPaeVmScan 6>$null
            (Get-IcContext)['PaeVmReport'] | Should -BeNullOrEmpty
            @((Get-IcContext).Results | Where-Object { $_.Status -eq 'Fail' -and $_.Detail -match 'pae-VM' }).Count | Should -Be 1
            Should -Invoke -ModuleName HorizonMaintenance Read-IcPaeVmEntry -Times 0 -Exactly
        }
    }

    It 'marks the report untrusted when the schema is missing something other than pae-VM' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Test-IcPaeVmSchema { @{ CanScan = $true; Reasons = @('the schema is missing pae-VmPath'); Missing = @('pae-VmPath') } }
            Invoke-IcPaeVmScan 6>$null
            $report = (Get-IcContext)['PaeVmReport']
            $report.Trusted | Should -BeFalse
            $report.Reason  | Should -Match 'pae-VmPath'
        }
    }

    It 'scans only the pool chosen from the menu' {
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Interactive = $true
            Mock -ModuleName HorizonMaintenance Read-IcYesNo { $false }
            Mock -ModuleName HorizonMaintenance Read-IcLine { '1' }
            Invoke-IcPaeVmScan 6>$null
            $report = $ctx['PaeVmReport']
            $report.Scope | Should -Be 'Pool A'
            @($report.Rows).DisplayName | Should -Be @('VDI-404', 'VDI-001')
            # Horizon and vCenter are still read in full.
            Should -Invoke -ModuleName HorizonMaintenance Get-IcPaeVmHorizonInventory -Times 1 -Exactly
        }
    }

    It 'scans only records in no pool when N is chosen' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Interactive = $true
            Mock -ModuleName HorizonMaintenance Read-IcLine { 'N' }
            Invoke-IcPaeVmScan 6>$null
            @((Get-IcContext)['PaeVmReport'].Rows).DisplayName | Should -Be 'VDI-405'
        }
    }

    It 'stops before logging in when the chosen pool has no records' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcPaeVmEntry { , @((New-IcPaeVmTestRow -Name 'VDI-001' -Rdn 'm1')) }
            Mock -ModuleName HorizonMaintenance Select-IcPaeVmPoolScope {
                @{ All = $false; PoolIds = [System.Collections.Generic.HashSet[string]]::new([string[]]@('poolb')); Unassigned = $false; Label = 'Pool B' }
            }
            Invoke-IcPaeVmScan 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Get-IcPaeVmHorizonInventory -Times 0 -Exactly
            (Get-IcContext)['PaeVmReport'] | Should -BeNullOrEmpty
        }
    }

    It 'marks the report untrusted when pool membership cannot be read' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcPaeVmPool { $null }
            Invoke-IcPaeVmScan 6>$null
            $report = (Get-IcContext)['PaeVmReport']
            $report.Trusted | Should -BeFalse
            $report.Reason  | Should -Match 'pool membership'
            @($report.Rows).Count | Should -Be 4
        }
    }

    It 'marks the report untrusted when vCenter was incomplete' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcPaeVmVCenterInventory { @{ Ok = $false; VCenters = @(); Vms = @() } }
            Invoke-IcPaeVmScan 6>$null
            (Get-IcContext)['PaeVmReport'].Trusted | Should -BeFalse
        }
    }

    It 'records a failure and keeps no report when ADAM cannot be read' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcPaeVmEntry { $null }
            Invoke-IcPaeVmScan 6>$null
            (Get-IcContext)['PaeVmReport'] | Should -BeNullOrEmpty
            @((Get-IcContext).Results | Where-Object { $_.Status -eq 'Fail' }).Count | Should -Be 1
            Should -Invoke -ModuleName HorizonMaintenance Get-IcPaeVmHorizonInventory -Times 0 -Exactly
        }
    }
}

Describe 'Invoke-IcPaeVmRemoval' {
    BeforeEach {
        $global:IcTest.Session = New-IcTestSession 'icpaerm'
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Interactive = $true
            $ctx['PaeVmReport'] = New-IcPaeVmTestReport
            Mock -ModuleName HorizonMaintenance Read-IcLine { 'A' }
            # Yes to "is provisioning disabled", no to "continue after a failure".
            Mock -ModuleName HorizonMaintenance Read-IcYesNo { $Prompt -match 'provisioning' }
            Mock -ModuleName HorizonMaintenance Confirm-IcDestructive { $true }
            Mock -ModuleName HorizonMaintenance Backup-IcAdamBeforeChange { $true }
            Mock -ModuleName HorizonMaintenance Remove-IcPaeVmEntry { }
        }
    }
    AfterEach { Remove-IcTestSession $global:IcTest.Session; $global:IcPaeAnswers = $null }

    It 'asks about provisioning for the chosen pools before the typed confirmation' {
        InModuleScope 'HorizonMaintenance' {
            $order = [System.Collections.Generic.List[string]]::new()
            Mock -ModuleName HorizonMaintenance Read-IcYesNo { $order.Add('provisioning'); $true } -ParameterFilter { $Prompt -match 'provisioning' }
            Mock -ModuleName HorizonMaintenance Confirm-IcDestructive { $order.Add('confirm'); $true }
            Mock -ModuleName HorizonMaintenance Backup-IcAdamBeforeChange { $order.Add('backup'); $true }
            Invoke-IcPaeVmRemoval 6>$null
            ($order -join ',') | Should -Be 'provisioning,confirm,backup'
            Should -Invoke -ModuleName HorizonMaintenance Read-IcYesNo -Times 1 -Exactly -ParameterFilter { $Prompt -match 'Pool A' -and $Default -eq $false }
        }
    }

    It 'does not ask about provisioning when no chosen record is in a pool' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcLine { '2' }
            Invoke-IcPaeVmRemoval 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Read-IcYesNo -Times 0 -Exactly -ParameterFilter { $Prompt -match 'provisioning' }
            Should -Invoke -ModuleName HorizonMaintenance Remove-IcPaeVmEntry -Times 1 -Exactly
        }
    }

    It 'deletes records only, and never edits a pool' {
        InModuleScope 'HorizonMaintenance' {
            Invoke-IcPaeVmRemoval 6>$null
            Get-Command -Name 'Remove-IcPaeVmPoolMember' -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
            Should -Invoke -ModuleName HorizonMaintenance Remove-IcPaeVmEntry -Times 2 -Exactly -ParameterFilter { $DistinguishedName -match ',OU=Servers,' }
        }
    }

    It 'deletes every chosen orphan after the backup, and nothing else' {
        InModuleScope 'HorizonMaintenance' {
            Invoke-IcPaeVmRemoval 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Backup-IcAdamBeforeChange -Times 1 -Exactly
            Should -Invoke -ModuleName HorizonMaintenance Remove-IcPaeVmEntry -Times 2 -Exactly
            Should -Invoke -ModuleName HorizonMaintenance Remove-IcPaeVmEntry -Times 0 -Exactly -ParameterFilter { $DistinguishedName -match 'CN=(k1|n1),' }
            Should -Invoke -ModuleName HorizonMaintenance Confirm-IcDestructive -Times 1 -Exactly -ParameterFilter { $Phrase -ceq 'DELETE' }
            @((Get-IcContext).Results | Where-Object { $_.Status -eq 'Changed' }).Count | Should -Be 2
        }
    }

    It 'deletes only the numbers typed' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcLine { '2' }
            Invoke-IcPaeVmRemoval 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Remove-IcPaeVmEntry -Times 1 -Exactly -ParameterFilter { $DistinguishedName -match '^CN=a2,' }
            Should -Invoke -ModuleName HorizonMaintenance Remove-IcPaeVmEntry -Times 1 -Exactly
        }
    }

    It 'does not delete when <Case>' -ForEach @(
        @{ Case = 'there is no scan';            Setup = { (Get-IcContext)['PaeVmReport'] = $null } }
        @{ Case = 'the scan is untrusted';       Setup = { (Get-IcContext)['PaeVmReport'] = New-IcPaeVmTestReport -Trusted $false } }
        @{ Case = 'the scan is too old';         Setup = { (Get-IcContext)['PaeVmReport'] = New-IcPaeVmTestReport -Created (Get-Date).AddHours(-2) } }
        @{ Case = 'the run is unattended';       Setup = { (Get-IcContext).Interactive = $false } }
        @{ Case = 'nothing is selected';         Setup = { Mock -ModuleName HorizonMaintenance Read-IcLine { '' } } }
        @{ Case = 'a number not offered is typed'; Setup = { Mock -ModuleName HorizonMaintenance Read-IcLine { '3' } } }
        @{ Case = 'provisioning is not confirmed disabled'; Setup = { Mock -ModuleName HorizonMaintenance Read-IcYesNo { $false } } }
        @{ Case = 'the confirmation is refused'; Setup = { Mock -ModuleName HorizonMaintenance Confirm-IcDestructive { $false } } }
        @{ Case = 'the backup fails';            Setup = { Mock -ModuleName HorizonMaintenance Backup-IcAdamBeforeChange { $false } } }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Setup = $Setup } {
            param($Setup)
            . $Setup
            Invoke-IcPaeVmRemoval 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Remove-IcPaeVmEntry -Times 0 -Exactly
        }
    }

    It 'under dry-run records what it would delete and takes no backup' {
        $global:IcTest.Session2 = $global:IcTest.Session
        $global:IcTest.Session = New-IcTestSession 'icpaedry' -DryRun
        Remove-IcTestSession $global:IcTest.Session2
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Interactive = $true
            (Get-IcContext)['PaeVmReport'] = New-IcPaeVmTestReport
            Invoke-IcPaeVmRemoval 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Remove-IcPaeVmEntry -Times 0 -Exactly
            Should -Invoke -ModuleName HorizonMaintenance Backup-IcAdamBeforeChange -Times 0 -Exactly
            @((Get-IcContext).Results | Where-Object { $_.Status -eq 'DryRun' }).Count | Should -Be 2
        }
    }

    It 'records a failed delete and stops when the operator says so' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Remove-IcPaeVmEntry { throw 'access denied' }
            Invoke-IcPaeVmRemoval 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Remove-IcPaeVmEntry -Times 1 -Exactly
            @((Get-IcContext).Results | Where-Object { $_.Status -eq 'Fail' }).Count | Should -Be 1
        }
    }

    It 'does not offer a removed record again' {
        InModuleScope 'HorizonMaintenance' {
            Invoke-IcPaeVmRemoval 6>$null
            Invoke-IcPaeVmRemoval 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Remove-IcPaeVmEntry -Times 2 -Exactly
        }
    }
}

Describe 'Invoke-IcPaeVmRemoval through the real prompt' {
    # Read-IcLine is not mocked here: this proves its Validate block can see
    # $max and the module's private parser when it runs on a console.
    BeforeEach { $global:IcTest.Session = New-IcTestSession 'icpaeprompt' }
    AfterEach  { Remove-IcTestSession $global:IcTest.Session; $global:IcPaeAnswers = $null }

    It 're-prompts on an out-of-range number, then deletes only the record typed' {
        $global:IcPaeAnswers = [System.Collections.Queue]::new(@('9', '2'))
        InModuleScope 'HorizonMaintenance' {
            $ctx = Get-IcContext
            $ctx.Interactive = $true
            $ctx['PaeVmReport'] = New-IcPaeVmTestReport
            Mock -ModuleName HorizonMaintenance Read-Host { $global:IcPaeAnswers.Dequeue() }
            Mock -ModuleName HorizonMaintenance Confirm-IcDestructive { $true }
            Mock -ModuleName HorizonMaintenance Backup-IcAdamBeforeChange { $true }
            Mock -ModuleName HorizonMaintenance Remove-IcPaeVmEntry { }
            Invoke-IcPaeVmRemoval 6>$null
            Should -Invoke -ModuleName HorizonMaintenance Read-Host -Times 2 -Exactly
            Should -Invoke -ModuleName HorizonMaintenance Remove-IcPaeVmEntry -Times 1 -Exactly
            Should -Invoke -ModuleName HorizonMaintenance Remove-IcPaeVmEntry -Times 1 -Exactly -ParameterFilter { $DistinguishedName -match '^CN=a2,' }
        }
    }
}

Describe 'ConvertFrom-IcPaeVmPoolSelection' {
    It 'parses "<Text>" with max <Max>' -ForEach @(
        @{ Text = '';       Max = 3; All = $true;  Indexes = '';    Unassigned = $false }
        @{ Text = 'a';      Max = 3; All = $true;  Indexes = '';    Unassigned = $false }
        @{ Text = 'ALL';    Max = 0; All = $true;  Indexes = '';    Unassigned = $false }
        @{ Text = '2';      Max = 3; All = $false; Indexes = '2';   Unassigned = $false }
        @{ Text = '01';     Max = 3; All = $false; Indexes = '1';   Unassigned = $false }
        @{ Text = '3,1-2';  Max = 3; All = $false; Indexes = '1,2,3'; Unassigned = $false }
        @{ Text = '1, N';   Max = 3; All = $false; Indexes = '1';   Unassigned = $true }
        @{ Text = 'n';      Max = 0; All = $false; Indexes = '';    Unassigned = $true }
        @{ Text = 'N,N';    Max = 3; All = $false; Indexes = '';    Unassigned = $true }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters $_ {
            param($Text, $Max, $All, $Indexes, $Unassigned)
            $r = ConvertFrom-IcPaeVmPoolSelection -Text $Text -Max $Max
            $r.All                   | Should -Be $All
            (@($r.Indexes) -join ',') | Should -Be $Indexes
            $r.Unassigned            | Should -Be $Unassigned
        }
    }

    It 'rejects "<Text>" with max <Max>' -ForEach @(
        @{ Text = '4';           Max = 3 }
        @{ Text = '0';           Max = 3 }
        @{ Text = '1';           Max = 0 }
        @{ Text = 'A,N';         Max = 3 }
        @{ Text = '1,all';       Max = 3 }
        @{ Text = 'x';           Max = 3 }
        @{ Text = ' , ';         Max = 3 }
        @{ Text = '1-';          Max = 3 }
        @{ Text = '99999999999'; Max = 3 }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters $_ {
            param($Text, $Max)
            ConvertFrom-IcPaeVmPoolSelection -Text $Text -Max $Max | Should -BeNullOrEmpty
        }
    }
}

Describe 'Test-IcPaeVmInScope' {
    It '<Case>' -ForEach @(
        @{ Case = 'all takes a pooled record';            All = $true;  Ids = @();        Unassigned = $false; PoolId = 'poola'; Out = $true }
        @{ Case = 'all takes a record in no pool';        All = $true;  Ids = @();        Unassigned = $false; PoolId = '';      Out = $true }
        @{ Case = 'N takes a record in no pool';          All = $false; Ids = @();        Unassigned = $true;  PoolId = '';      Out = $true }
        @{ Case = 'N alone skips a pooled record';        All = $false; Ids = @();        Unassigned = $true;  PoolId = 'poola'; Out = $false }
        @{ Case = 'a chosen pool matches without case';   All = $false; Ids = @('poola'); Unassigned = $false; PoolId = 'POOLA'; Out = $true }
        @{ Case = 'another pool is skipped';              All = $false; Ids = @('poola'); Unassigned = $false; PoolId = 'poolb'; Out = $false }
        @{ Case = 'a pool pick skips records in no pool'; All = $false; Ids = @('poola'); Unassigned = $false; PoolId = '';      Out = $false }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters $_ {
            param($All, $Ids, $Unassigned, $PoolId, $Out)
            $set = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
            foreach ($id in $Ids) { [void]$set.Add($id) }
            Test-IcPaeVmInScope -PoolId $PoolId -Scope @{ All = $All; PoolIds = $set; Unassigned = $Unassigned; Label = 'x' } | Should -Be $Out
        }
    }
}

Describe 'Select-IcPaeVmPoolScope' {
    BeforeEach {
        $global:IcTest.Session = New-IcTestSession 'icpaepool'
        $global:IcPaeMap = & (Get-Module HorizonMaintenance) {
            ConvertTo-IcPaeVmPoolMap -Pool @(
                [pscustomobject]@{ Id = 'poolb'; Name = 'Pool B'; DN = 'CN=poolb,OU=Server Groups,DC=vdi,DC=vmware,DC=int'; Members = @('CN=m2,OU=Servers,DC=vdi,DC=vmware,DC=int') }
                [pscustomobject]@{ Id = 'poola'; Name = 'Pool A'; DN = 'CN=poola,OU=Server Groups,DC=vdi,DC=vmware,DC=int'; Members = @('CN=m1,OU=Servers,DC=vdi,DC=vmware,DC=int') }
            )
        }
        $global:IcPaeRows = @(
            (New-IcPaeVmTestRow -Name 'VDI-001' -Rdn 'm1')
            (New-IcPaeVmTestRow -Name 'VDI-002' -Rdn 'm2')
            (New-IcPaeVmTestRow -Name 'VDI-003' -Rdn 'm3')
        )
    }
    AfterEach { Remove-IcTestSession $global:IcTest.Session; $global:IcPaeAnswers = $null; $global:IcPaeMap = $null; $global:IcPaeRows = $null }

    It 'scans all pools without asking when unattended' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Interactive = $false
            Mock -ModuleName HorizonMaintenance Read-Host { throw 'should not prompt' }
            $s = Select-IcPaeVmPoolScope -PoolMap $global:IcPaeMap -Row $global:IcPaeRows 6>$null
            $s.All   | Should -BeTrue
            $s.Label | Should -Be 'all pools'
            Should -Invoke -ModuleName HorizonMaintenance Read-Host -Times 0 -Exactly
        }
    }

    It '<Case>' -ForEach @(
        @{ Case = 'Enter means all pools';                       Answers = @('');         All = $true;  Label = 'all pools';              Ids = '';      Unassigned = $false; Prompts = 1 }
        @{ Case = 'pools are numbered by name, so 2 is Pool B';  Answers = @('2');        All = $false; Label = 'Pool B';                 Ids = 'poolb'; Unassigned = $false; Prompts = 1 }
        @{ Case = 'an invalid answer is asked again';            Answers = @('7', '1');   All = $false; Label = 'Pool A';                 Ids = 'poola'; Unassigned = $false; Prompts = 2 }
        @{ Case = 'a pool and N together';                       Answers = @('1,N');      All = $false; Label = 'Pool A, not in any pool'; Ids = 'poola'; Unassigned = $true;  Prompts = 1 }
        @{ Case = 'N alone';                                     Answers = @('n');        All = $false; Label = 'not in any pool';        Ids = '';      Unassigned = $true;  Prompts = 1 }
    ) {
        $global:IcPaeAnswers = [System.Collections.Queue]::new([object[]]$Answers)
        InModuleScope 'HorizonMaintenance' -Parameters $_ {
            param($All, $Label, $Ids, $Unassigned, $Prompts)
            (Get-IcContext).Interactive = $true
            Mock -ModuleName HorizonMaintenance Read-Host { $global:IcPaeAnswers.Dequeue() }
            $s = Select-IcPaeVmPoolScope -PoolMap $global:IcPaeMap -Row $global:IcPaeRows 6>$null
            $s.All                          | Should -Be $All
            $s.Label                        | Should -Be $Label
            (@($s.PoolIds) -join ',')       | Should -Be $Ids
            $s.Unassigned                   | Should -Be $Unassigned
            Should -Invoke -ModuleName HorizonMaintenance Read-Host -Times $Prompts -Exactly
        }
    }
}

Describe 'Backup-IcAdamBeforeChange' {
    BeforeEach { $global:IcTest.Session = New-IcTestSession 'icpaebak' }
    AfterEach  { Remove-IcTestSession $global:IcTest.Session }

    It 'returns false when vdmexport is missing' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{}
            Backup-IcAdamBeforeChange 6>$null | Should -BeFalse
        }
    }

    It 'returns false when vdmexport fails' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{ 'vdmexport.exe' = 'C:\mock\vdmexport.exe' }
            Mock -ModuleName HorizonMaintenance Invoke-IcTool { [pscustomobject]@{ Succeeded = $false; ExitCode = 1; LogPath = 'x' } }
            Backup-IcAdamBeforeChange 6>$null | Should -BeFalse
        }
    }

    It 'returns false for a file under 1 KB' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{ 'vdmexport.exe' = 'C:\mock\vdmexport.exe' }
            Mock -ModuleName HorizonMaintenance Invoke-IcTool {
                Set-Content -LiteralPath $ArgumentList[1] -Value 'tiny'
                [pscustomobject]@{ Succeeded = $true; ExitCode = 0; LogPath = 'x' }
            }
            Backup-IcAdamBeforeChange 6>$null | Should -BeFalse
        }
    }

    It 'returns true for a real-sized export' {
        InModuleScope 'HorizonMaintenance' {
            (Get-IcContext).Tools = @{ 'vdmexport.exe' = 'C:\mock\vdmexport.exe' }
            Mock -ModuleName HorizonMaintenance Invoke-IcTool {
                Set-Content -LiteralPath $ArgumentList[1] -Value ('x' * 4096)
                [pscustomobject]@{ Succeeded = $true; ExitCode = 0; LogPath = 'x' }
            }
            Backup-IcAdamBeforeChange 6>$null | Should -BeTrue
        }
    }
}

Describe 'Select-IcPaeVmNumbered' {
    BeforeAll {
        # As after a removal: No 2 is gone, 1 and 3 remain.
        $global:IcPaeNumbered = @(
            [pscustomobject]@{ No = 1; DN = 'CN=r1' }
            [pscustomobject]@{ No = 3; DN = 'CN=r3' }
        )
    }
    AfterAll { $global:IcPaeNumbered = $null }

    It 'takes "<Text>" to <Out>' -ForEach @(
        @{ Text = 'A';     Out = 'CN=r1,CN=r3' }
        @{ Text = 'all';   Out = 'CN=r1,CN=r3' }
        @{ Text = '3';     Out = 'CN=r3' }
        @{ Text = '3,1';   Out = 'CN=r1,CN=r3' }
        @{ Text = ' 1 ';   Out = 'CN=r1' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Text = $Text; Out = $Out } {
            param($Text, $Out)
            $picked = Select-IcPaeVmNumbered -Text $Text -Row $global:IcPaeNumbered
            (@($picked).DN -join ',') | Should -Be $Out
        }
    }

    It 'refuses "<Text>"' -ForEach @(
        @{ Text = '' }; @{ Text = '2' }; @{ Text = '1-3' }; @{ Text = '4' }; @{ Text = '0' }; @{ Text = 'x' }; @{ Text = 'A,1' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Text = $Text } {
            param($Text)
            Select-IcPaeVmNumbered -Text $Text -Row $global:IcPaeNumbered | Should -BeNullOrEmpty
        }
    }

    It 'refuses everything when there are no numbered rows' {
        InModuleScope 'HorizonMaintenance' {
            Select-IcPaeVmNumbered -Text 'A' -Row @() | Should -BeNullOrEmpty
            Select-IcPaeVmNumbered -Text '1' -Row @([pscustomobject]@{ No = ''; DN = 'CN=x' }) | Should -BeNullOrEmpty
        }
    }
}

Describe 'Remove-IcPaeVmEntry' {
    It 'refuses a DN that is not directly under OU=Servers: <Dn>' -ForEach @(
        @{ Dn = 'CN=Common,OU=Global,OU=Properties,DC=vdi,DC=vmware,DC=int' }
        @{ Dn = 'OU=Servers,DC=vdi,DC=vmware,DC=int' }
        @{ Dn = 'CN=x,OU=Sub,OU=Servers,DC=vdi,DC=vmware,DC=int' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Dn = $Dn } {
            param($Dn)
            { Remove-IcPaeVmEntry -DistinguishedName $Dn } | Should -Throw '*Refusing*'
        }
    }
}

Describe 'Invoke-IcPaeVmCleanupMenu' {
    BeforeEach { $global:IcTest.Session = New-IcTestSession 'icpaemenu' }
    AfterEach  { Remove-IcTestSession $global:IcTest.Session; $global:IcPaeAnswers = $null }

    It 'dispatches S, V, R and ? and returns on 0' {
        $global:IcPaeAnswers = [System.Collections.Queue]::new(@('s', 'V', 'R', '?', 'bogus', '0'))
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcLine { $global:IcPaeAnswers.Dequeue() }
            Mock -ModuleName HorizonMaintenance Wait-IcKey { }
            Mock -ModuleName HorizonMaintenance Invoke-IcPaeVmScan { }
            Mock -ModuleName HorizonMaintenance Invoke-IcPaeVmRemoval { }
            Mock -ModuleName HorizonMaintenance Show-IcPaeVmNotes { }
            { Invoke-IcPaeVmCleanupMenu 6>$null } | Should -Not -Throw
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcPaeVmScan -Times 1 -Exactly
            Should -Invoke -ModuleName HorizonMaintenance Invoke-IcPaeVmRemoval -Times 1 -Exactly
            Should -Invoke -ModuleName HorizonMaintenance Show-IcPaeVmNotes -Times 1 -Exactly
            (Get-IcContext).WarnCount | Should -BeGreaterThan 0
        }
    }

    It 'is menu item 23' {
        (Get-IcMenuDefinition).Keys['23'].Command | Should -Be 'Invoke-IcPaeVmCleanupMenu'
    }
}
