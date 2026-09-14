<#
  Run-time discovery of the Horizon ADAM (AD LDS) layout: which partition
  holds the machine records, whether the schema has what the pae-VM scan
  reads, and ranged reads of pae-MemberDN.

  No LDAP connection is opened. The higher-level functions are tested with
  their helpers mocked; the ones that talk to System.DirectoryServices get a
  fake DirectoryEntry / DirectorySearcher through a mocked New-Object, so the
  filter, scope, range requests and disposal are asserted as sent.
#>

BeforeAll {
    . (Join-Path $PSScriptRoot '_Common.ps1')

    # SearchResult.Properties is a ResultPropertyCollection: PropertyNames
    # plus a string indexer. A hashtable has no PropertyNames member, so the
    # fake is a small compiled type with the same two members.
    if (-not ('IcFakeLdapProperties' -as [type])) {
        Add-Type -TypeDefinition @'
using System;
using System.Collections;
using System.Collections.Generic;
public class IcFakeLdapProperties {
    private readonly Hashtable map;
    public IcFakeLdapProperties(Hashtable map) { this.map = map; }
    public ICollection PropertyNames { get { return map.Keys; } }
    public object this[string name] { get { return map[name]; } }
}
public class IcFakeLdapResults : List<object>, IDisposable {
    public int Disposed;
    public void Dispose() { Disposed++; }
}
'@
    }

    $global:IcAdamSchemaDn = 'CN=Schema,CN=Configuration,CN={A1B2C3D4-0000-0000-0000-000000000000}'
    $global:IcAdamConfigDn = 'CN=Configuration,CN={A1B2C3D4-0000-0000-0000-000000000000}'

    function global:New-IcRootDseStub {
        param([string[]]$NamingContexts = @(), [string]$Schema = $global:IcAdamSchemaDn, [string]$Configuration = $global:IcAdamConfigDn)
        [pscustomobject]@{ NamingContexts = $NamingContexts; Schema = $Schema; Configuration = $Configuration }
    }

    function global:New-IcSchemaMap {
        <# What Get-IcAdamSchemaName returns for a schema that has everything the scan reads. #>
        $m = [hashtable]::new([System.StringComparer]::OrdinalIgnoreCase)
        foreach ($c in 'pae-VM', 'pae-ServerPool') { $m[$c] = 'class' }
        foreach ($a in 'cn', 'whenCreated', 'pae-DisplayName', 'ipHostNumber', 'pae-MOID', 'pae-VmPath', 'pae-MemberDN') { $m[$a] = 'attribute' }
        return $m
    }

    function global:New-IcFakeLdapResult {
        param([hashtable]$Properties)
        [pscustomobject]@{ Properties = [IcFakeLdapProperties]::new($Properties) }
    }

    function global:Reset-IcFakeLdap {
        $global:IcFakeLdap = @{
            Paths    = [System.Collections.Generic.List[string]]::new()
            Searches = [System.Collections.Generic.List[object]]::new()
            Disposed = 0
            FindOne  = { param($s) $null }
            Results  = [IcFakeLdapResults]::new()
            Throw    = $false
            Values   = @()
        }
    }

    function global:New-IcFakeDirectorySearcher {
        $s = [pscustomobject]@{
            Filter           = ''
            SearchScope      = $null
            PageSize         = 0
            SizeLimit        = 0
            PropertiesToLoad = [System.Collections.Generic.List[string]]::new()
        }
        $s | Add-Member -MemberType ScriptMethod -Name FindOne -Value {
            $global:IcFakeLdap.Searches.Add($this)
            if ($global:IcFakeLdap.Throw) { throw 'The server is not operational.' }
            & $global:IcFakeLdap.FindOne $this
        }
        $s | Add-Member -MemberType ScriptMethod -Name FindAll -Value {
            $global:IcFakeLdap.Searches.Add($this)
            if ($global:IcFakeLdap.Throw) { throw 'The server is not operational.' }
            , $global:IcFakeLdap.Results
        }
        $s | Add-Member -MemberType ScriptMethod -Name Dispose -Value { $global:IcFakeLdap.Disposed++ }
        return $s
    }

    function global:Set-IcFakeLdapMock {
        <# Route the module's New-Object calls for ADSI types to the fakes. Call inside InModuleScope. #>
        Mock -ModuleName HorizonMaintenance New-Object -ParameterFilter { $TypeName -eq 'System.DirectoryServices.DirectoryEntry' } {
            $global:IcFakeLdap.Paths.Add([string]@($ArgumentList)[0])
            $e = [pscustomobject]@{ Kind = 'entry' }
            $e | Add-Member -MemberType ScriptMethod -Name Dispose -Value { $global:IcFakeLdap.Disposed++ }
            $e
        }
        Mock -ModuleName HorizonMaintenance New-Object -ParameterFilter { $TypeName -eq 'System.DirectoryServices.DirectorySearcher' } {
            New-IcFakeDirectorySearcher
        }
    }

    function global:Remove-IcAdamTestSession {
        param([string]$Path)
        if ($Path -and (Test-Path -LiteralPath $Path)) { Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

Describe 'Resolve-IcHorizonNamingContext' {
    BeforeEach { $global:IcTest.Session = New-IcTestSession 'icadamnc' }
    AfterEach  { Remove-IcAdamTestSession $global:IcTest.Session; $global:IcAdamContexts = $null; $global:IcAdamExisting = $null }

    It 'finds <Out> when <Case>' -ForEach @(
        @{ Case     = 'the partition has the pre-2503 name'
           Contexts = @('DC=vdi,DC=vmware,DC=int')
           Existing = @('OU=Servers,DC=vdi,DC=vmware,DC=int', 'OU=Server Groups,DC=vdi,DC=vmware,DC=int')
           Out      = 'DC=vdi,DC=vmware,DC=int' }
        @{ Case     = 'the partition has the 2503+ name'
           Contexts = @('DC=vdi,DC=horizon,DC=internal')
           Existing = @('OU=Servers,DC=vdi,DC=horizon,DC=internal', 'OU=Server Groups,DC=vdi,DC=horizon,DC=internal')
           Out      = 'DC=vdi,DC=horizon,DC=internal' }
        @{ Case     = 'only one context holds both OUs, whatever it is called'
           Contexts = @('DC=vdiglobal,DC=vmware,DC=int', 'DC=pod,DC=example')
           Existing = @('OU=Servers,DC=pod,DC=example', 'OU=Server Groups,DC=pod,DC=example', 'OU=Servers,DC=vdiglobal,DC=vmware,DC=int')
           Out      = 'DC=pod,DC=example' }
        @{ Case     = 'two contexts hold both OUs and only one is named dc=vdi'
           Contexts = @('DC=vdiglobal,DC=vmware,DC=int', 'DC=vdi,DC=vmware,DC=int')
           Existing = @('OU=Servers,DC=vdi,DC=vmware,DC=int', 'OU=Server Groups,DC=vdi,DC=vmware,DC=int',
                        'OU=Servers,DC=vdiglobal,DC=vmware,DC=int', 'OU=Server Groups,DC=vdiglobal,DC=vmware,DC=int')
           Out      = 'DC=vdi,DC=vmware,DC=int' }
    ) {
        $global:IcAdamContexts = @(@($Contexts) + $global:IcAdamConfigDn + $global:IcAdamSchemaDn)
        $global:IcAdamExisting = @($Existing)
        InModuleScope 'HorizonMaintenance' -Parameters @{ Out = $Out } {
            param($Out)
            Mock -ModuleName HorizonMaintenance Get-IcRootDse { New-IcRootDseStub -NamingContexts $global:IcAdamContexts }
            Mock -ModuleName HorizonMaintenance Test-IcLdapObject { $global:IcAdamExisting -contains $DistinguishedName }

            Resolve-IcHorizonNamingContext -Server 'localhost:389' 6>$null | Should -Be $Out
            (Get-IcContext).ErrorCount | Should -Be 0
            # The schema and configuration partitions are never probed.
            Should -Invoke -ModuleName HorizonMaintenance Test-IcLdapObject -Times 0 -Exactly -ParameterFilter { $DistinguishedName -match 'CN=Configuration' }
        }
    }

    It 'refuses to pick when <Case>' -ForEach @(
        @{ Case     = 'no context holds both OUs'
           Contexts = @('DC=vdi,DC=vmware,DC=int')
           Existing = @('OU=Servers,DC=vdi,DC=vmware,DC=int') }
        @{ Case     = 'there are no candidate contexts at all'
           Contexts = @()
           Existing = @() }
        @{ Case     = 'two contexts named dc=vdi both hold them'
           Contexts = @('DC=vdi,DC=vmware,DC=int', 'DC=vdi,DC=horizon,DC=internal')
           Existing = @('OU=Servers,DC=vdi,DC=vmware,DC=int', 'OU=Server Groups,DC=vdi,DC=vmware,DC=int',
                        'OU=Servers,DC=vdi,DC=horizon,DC=internal', 'OU=Server Groups,DC=vdi,DC=horizon,DC=internal') }
        @{ Case     = 'two contexts hold them and neither is named dc=vdi'
           Contexts = @('DC=a,DC=example', 'DC=b,DC=example')
           Existing = @('OU=Servers,DC=a,DC=example', 'OU=Server Groups,DC=a,DC=example',
                        'OU=Servers,DC=b,DC=example', 'OU=Server Groups,DC=b,DC=example') }
    ) {
        $global:IcAdamContexts = @(@($Contexts) + $global:IcAdamConfigDn + $global:IcAdamSchemaDn)
        $global:IcAdamExisting = @($Existing)
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcRootDse { New-IcRootDseStub -NamingContexts $global:IcAdamContexts }
            Mock -ModuleName HorizonMaintenance Test-IcLdapObject { $global:IcAdamExisting -contains $DistinguishedName }

            Resolve-IcHorizonNamingContext 6>$null | Should -BeNullOrEmpty
            (Get-IcContext).ErrorCount | Should -BeGreaterThan 0
        }
    }

    It 'returns nothing when RootDSE cannot be read, without probing' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcRootDse { $null }
            Mock -ModuleName HorizonMaintenance Test-IcLdapObject { $true }
            Resolve-IcHorizonNamingContext 6>$null | Should -BeNullOrEmpty
            (Get-IcContext).ErrorCount | Should -BeGreaterThan 0
            Should -Invoke -ModuleName HorizonMaintenance Test-IcLdapObject -Times 0 -Exactly
        }
    }

    It 'returns nothing when a probe fails, rather than treating the OU as missing' {
        # DirectoryEntry.Exists throws for anything but "no such object"; a
        # server error must not quietly narrow the candidates to one.
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcRootDse { New-IcRootDseStub -NamingContexts @('DC=vdi,DC=vmware,DC=int', 'DC=vdi,DC=horizon,DC=internal') }
            Mock -ModuleName HorizonMaintenance Test-IcLdapObject {
                if ($DistinguishedName -match 'horizon') { throw 'The server is not operational.' }
                $true
            }
            Resolve-IcHorizonNamingContext 6>$null | Should -BeNullOrEmpty
            (Get-IcContext).ErrorCount | Should -BeGreaterThan 0
        }
    }
}

Describe 'Test-IcPaeVmSchema' {
    BeforeEach {
        $global:IcTest.Session = New-IcTestSession 'icadamschema'
        $global:IcAdamSchemaMap = New-IcSchemaMap
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcRootDse { New-IcRootDseStub -NamingContexts @('DC=vdi,DC=vmware,DC=int') }
            Mock -ModuleName HorizonMaintenance Get-IcAdamSchemaName { $global:IcAdamSchemaMap }
            Mock -ModuleName HorizonMaintenance Get-IcAdamSchemaMaster { 'CN=NTDS Settings,CN=CS01$VMwareVDMDS,CN=Servers,CN=Default-First-Site-Name,CN=Sites,CN=Configuration' }
        }
    }
    AfterEach { Remove-IcAdamTestSession $global:IcTest.Session; $global:IcAdamSchemaMap = $null }

    It 'lets the scan run, with no reasons, when everything is present' {
        InModuleScope 'HorizonMaintenance' {
            $r = Test-IcPaeVmSchema 6>$null
            $r.CanScan         | Should -BeTrue
            @($r.Reasons).Count | Should -Be 0
            @($r.Missing).Count | Should -Be 0
            Should -Invoke -ModuleName HorizonMaintenance Get-IcAdamSchemaName -Times 1 -Exactly -ParameterFilter {
                $SchemaNamingContext -eq $global:IcAdamSchemaDn -and
                @($Name).Count -eq 9 -and
                (@('pae-VM', 'pae-ServerPool', 'cn', 'whenCreated', 'pae-DisplayName', 'ipHostNumber', 'pae-MOID', 'pae-VmPath', 'pae-MemberDN') |
                    Where-Object { @($Name) -notcontains $_ }).Count -eq 0
            }
        }
    }

    It 'refuses to scan when pae-VM is <Case>' -ForEach @(
        @{ Case = 'missing';                     Value = $null }
        @{ Case = 'an attribute, not a class';   Value = 'attribute' }
        @{ Case = 'neither class nor attribute'; Value = 'other' }
    ) {
        if ($null -eq $Value) { $global:IcAdamSchemaMap.Remove('pae-VM') } else { $global:IcAdamSchemaMap['pae-VM'] = $Value }
        InModuleScope 'HorizonMaintenance' {
            $r = Test-IcPaeVmSchema 6>$null
            $r.CanScan  | Should -BeFalse
            $r.Missing  | Should -Contain 'pae-VM'
            @($r.Reasons) -join ';' | Should -Match 'pae-VM'
            (Get-IcContext).ErrorCount | Should -BeGreaterThan 0
        }
    }

    It 'runs report-only when <Name> is not a <Kind>' -ForEach @(
        @{ Name = 'pae-ServerPool'; Kind = 'class';     Value = 'attribute' }
        @{ Name = 'pae-VmPath';     Kind = 'attribute'; Value = $null }
        @{ Name = 'pae-MemberDN';   Kind = 'attribute'; Value = 'class' }
        @{ Name = 'ipHostNumber';   Kind = 'attribute'; Value = $null }
    ) {
        if ($null -eq $Value) { $global:IcAdamSchemaMap.Remove($Name) } else { $global:IcAdamSchemaMap[$Name] = $Value }
        InModuleScope 'HorizonMaintenance' -Parameters @{ Name = $Name } {
            param($Name)
            $r = Test-IcPaeVmSchema 6>$null
            $r.CanScan          | Should -BeTrue
            @($r.Missing)       | Should -Be @($Name)
            @($r.Reasons).Count | Should -Be 1
            @($r.Reasons)[0]    | Should -Match ([regex]::Escape($Name))
            (Get-IcContext).WarnCount | Should -BeGreaterThan 0
        }
    }

    It 'refuses to scan when <Case>' -ForEach @(
        @{ Case = 'RootDSE cannot be read';             Reason = 'RootDSE could not be read';          Kind = 'rootdse' }
        @{ Case = 'RootDSE has no schemaNamingContext'; Reason = 'RootDSE has no schemaNamingContext'; Kind = 'schemanc' }
        @{ Case = 'the schema search fails';            Reason = 'the schema could not be read';       Kind = 'search' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Kind = $Kind; Reason = $Reason } {
            param($Kind, $Reason)
            switch ($Kind) {
                'rootdse'  { Mock -ModuleName HorizonMaintenance Get-IcRootDse { $null } }
                'schemanc' { Mock -ModuleName HorizonMaintenance Get-IcRootDse { New-IcRootDseStub -NamingContexts @('DC=vdi,DC=vmware,DC=int') -Schema '' } }
                'search'   { Mock -ModuleName HorizonMaintenance Get-IcAdamSchemaName { throw 'The server is not operational.' } }
            }
            $r = Test-IcPaeVmSchema 6>$null
            $r.CanScan       | Should -BeFalse
            @($r.Reasons)    | Should -Be @($Reason)
            (Get-IcContext).ErrorCount | Should -BeGreaterThan 0
        }
    }

    It 'does not need the schema master to be readable' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Get-IcAdamSchemaMaster { $null }
            $r = Test-IcPaeVmSchema 6>$null
            $r.CanScan | Should -BeTrue
            @($r.Reasons).Count | Should -Be 0
            (Get-IcContext).ErrorCount | Should -Be 0
            (Get-IcContext).WarnCount  | Should -Be 0
        }
    }
}

Describe 'Get-IcAdamSchemaName' {
    BeforeEach { $global:IcTest.Session = New-IcTestSession 'icadamname'; Reset-IcFakeLdap }
    AfterEach  { Remove-IcAdamTestSession $global:IcTest.Session; $global:IcFakeLdap = $null }

    It 'refuses "<Bad>" before building an LDAP filter from it' -ForEach @(
        @{ Bad = 'pae-VM)(objectClass=*' }
        @{ Bad = 'cn*' }
        @{ Bad = 'pae VM' }
        @{ Bad = 'pae-memberdn;range=0-*' }
        @{ Bad = 'cn\2a' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Bad = $Bad } {
            param($Bad)
            Set-IcFakeLdapMock
            { Get-IcAdamSchemaName -SchemaNamingContext $global:IcAdamSchemaDn -Name @('pae-VM', $Bad) } | Should -Throw '*Invalid schema name*'
            Should -Invoke -ModuleName HorizonMaintenance New-Object -Times 0 -Exactly -ParameterFilter { $TypeName -like 'System.DirectoryServices.*' }
        }
    }

    It 'searches one level under the schema partition and types what it finds' {
        [void]$global:IcFakeLdap.Results.Add((New-IcFakeLdapResult @{ ldapdisplayname = @('pae-VM');          objectclass = @('top', 'classSchema') }))
        [void]$global:IcFakeLdap.Results.Add((New-IcFakeLdapResult @{ ldapdisplayname = @('pae-DisplayName'); objectclass = @('top', 'attributeSchema') }))
        [void]$global:IcFakeLdap.Results.Add((New-IcFakeLdapResult @{ ldapdisplayname = @('oddOne');          objectclass = @('top', 'subSchema') }))
        [void]$global:IcFakeLdap.Results.Add((New-IcFakeLdapResult @{ objectclass = @('top') }))
        InModuleScope 'HorizonMaintenance' {
            Set-IcFakeLdapMock
            $map = Get-IcAdamSchemaName -Server 'localhost:389' -SchemaNamingContext $global:IcAdamSchemaDn -Name @('pae-VM', 'pae-DisplayName', 'oddOne', 'not-there')

            $map.Count              | Should -Be 3
            $map['PAE-VM']          | Should -Be 'class'
            $map['pae-displayname'] | Should -Be 'attribute'
            $map['oddOne']          | Should -Be 'other'
            $map.ContainsKey('not-there') | Should -BeFalse

            $global:IcFakeLdap.Paths[0] | Should -Be "LDAP://localhost:389/$($global:IcAdamSchemaDn)"
            $s = $global:IcFakeLdap.Searches[0]
            $s.Filter      | Should -Be '(|(lDAPDisplayName=pae-VM)(lDAPDisplayName=pae-DisplayName)(lDAPDisplayName=oddOne)(lDAPDisplayName=not-there))'
            $s.SearchScope | Should -Be ([System.DirectoryServices.SearchScope]::OneLevel)
            @($s.PropertiesToLoad) | Should -Be @('ldapdisplayname', 'objectclass')
            # Results, searcher and entry are all released.
            $global:IcFakeLdap.Results.Disposed | Should -Be 1
            $global:IcFakeLdap.Disposed         | Should -Be 2
        }
    }

    It 'throws when the directory search fails, and still releases the entry and searcher' {
        $global:IcFakeLdap.Throw = $true
        InModuleScope 'HorizonMaintenance' {
            Set-IcFakeLdapMock
            { Get-IcAdamSchemaName -SchemaNamingContext $global:IcAdamSchemaDn -Name @('pae-VM') } | Should -Throw
            $global:IcFakeLdap.Disposed | Should -Be 2
        }
    }
}

Describe 'ConvertFrom-IcLdapRange' {
    It 'reads "<Name>"' -ForEach @(
        @{ Name = 'pae-memberdn;range=0-1499';    Attribute = 'pae-memberdn'; Low = 0;    High = '1499' }
        @{ Name = 'pae-memberdn;range=1500-*';    Attribute = 'pae-memberdn'; Low = 1500; High = '*' }
        @{ Name = 'member;range=3000-4499';       Attribute = 'member';       Low = 3000; High = '4499' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Name = $Name; Attribute = $Attribute; Low = $Low; High = $High } {
            param($Name, $Attribute, $Low, $High)
            $r = ConvertFrom-IcLdapRange -Name $Name
            $r.Attribute | Should -Be $Attribute
            $r.Low       | Should -Be $Low
            $r.High      | Should -Be $High
        }
    }

    It 'returns nothing for "<Name>"' -ForEach @(
        @{ Name = 'pae-memberdn' }
        @{ Name = 'pae-memberdn;range=0' }
        @{ Name = 'pae-memberdn;range=a-b' }
        @{ Name = 'pae-memberdn;range=0-*;extra' }
        @{ Name = ';range=0-*' }
    ) {
        InModuleScope 'HorizonMaintenance' -Parameters @{ Name = $Name } {
            param($Name)
            ConvertFrom-IcLdapRange -Name $Name | Should -BeNullOrEmpty
        }
    }
}

Describe 'Get-IcPaeVmPoolMemberValue' {
    BeforeEach { $global:IcTest.Session = New-IcTestSession 'icadammember' }
    AfterEach  { Remove-IcAdamTestSession $global:IcTest.Session }

    It 'returns the values of a plain pae-memberdn' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcLdapRangedValue { throw 'should not be called' }
            $v = Get-IcPaeVmPoolMemberValue -DistinguishedName 'CN=poola,OU=Server Groups,DC=vdi,DC=vmware,DC=int' -Properties @{
                cn             = @('poola')
                'pae-memberdn' = @('CN=m1,OU=Servers,DC=vdi,DC=vmware,DC=int', 'CN=m2,OU=Servers,DC=vdi,DC=vmware,DC=int')
            }
            @($v) | Should -Be @('CN=m1,OU=Servers,DC=vdi,DC=vmware,DC=int', 'CN=m2,OU=Servers,DC=vdi,DC=vmware,DC=int')
        }
    }

    It 'keeps a single member as one value' {
        InModuleScope 'HorizonMaintenance' {
            $v = Get-IcPaeVmPoolMemberValue -DistinguishedName 'CN=poola' -Properties @{ 'pae-memberdn' = 'CN=m1,OU=Servers,DC=vdi,DC=vmware,DC=int' }
            @($v).Count | Should -Be 1
            @($v)[0]    | Should -Be 'CN=m1,OU=Servers,DC=vdi,DC=vmware,DC=int'
        }
    }

    It 'reads every chunk when the server returned a ranged pae-memberdn' {
        InModuleScope 'HorizonMaintenance' {
            Mock -ModuleName HorizonMaintenance Read-IcLdapRangedValue { , @('CN=m1', 'CN=m2', 'CN=m3') }
            $v = Get-IcPaeVmPoolMemberValue -Server 'cs01:389' -DistinguishedName 'CN=poola,OU=Server Groups,DC=vdi,DC=vmware,DC=int' -Properties @{
                cn                          = @('poola')
                'pae-memberdn;range=0-1499' = @('CN=m1')
            }
            @($v) | Should -Be @('CN=m1', 'CN=m2', 'CN=m3')
            Should -Invoke -ModuleName HorizonMaintenance Read-IcLdapRangedValue -Times 1 -Exactly -ParameterFilter {
                $Server -eq 'cs01:389' -and $Attribute -eq 'pae-memberdn' -and $DistinguishedName -eq 'CN=poola,OU=Server Groups,DC=vdi,DC=vmware,DC=int'
            }
        }
    }

    It 'returns an empty list, not null, for a pool with no members' {
        InModuleScope 'HorizonMaintenance' {
            $v = Get-IcPaeVmPoolMemberValue -DistinguishedName 'CN=poola' -Properties @{ cn = @('poola') }
            @($v).Count | Should -Be 0
            ($v -is [array]) | Should -BeTrue
        }
    }
}

Describe 'Read-IcLdapRangedValue' {
    BeforeEach { $global:IcTest.Session = New-IcTestSession 'icadamrange'; Reset-IcFakeLdap }
    AfterEach  { Remove-IcAdamTestSession $global:IcTest.Session; $global:IcFakeLdap = $null }

    It 'asks for each range in turn until the server marks the last chunk' {
        # A server that hands out two values per read, for five values.
        $global:IcFakeLdap.Values = @('CN=m0', 'CN=m1', 'CN=m2', 'CN=m3', 'CN=m4')
        $global:IcFakeLdap.FindOne = {
            param($s)
            $low  = [int]($s.PropertiesToLoad[0] -replace '^.*;range=(\d+)-\*$', '$1')
            $all  = $global:IcFakeLdap.Values
            $high = [Math]::Min($low + 1, $all.Count - 1)
            $key  = if ($high -eq $all.Count - 1) { "pae-memberdn;range=$low-*" } else { "pae-memberdn;range=$low-$high" }
            New-IcFakeLdapResult @{ $key = @($all[$low..$high]); distinguishedname = @('CN=poola') }
        }
        InModuleScope 'HorizonMaintenance' {
            Set-IcFakeLdapMock
            $v = Read-IcLdapRangedValue -Server 'localhost:389' -DistinguishedName 'CN=poola,OU=Server Groups,DC=vdi,DC=vmware,DC=int' -Attribute 'pae-memberdn'

            @($v) | Should -Be @('CN=m0', 'CN=m1', 'CN=m2', 'CN=m3', 'CN=m4')
            @($global:IcFakeLdap.Searches | ForEach-Object { $_.PropertiesToLoad[0] }) |
                Should -Be @('pae-memberdn;range=0-*', 'pae-memberdn;range=2-*', 'pae-memberdn;range=4-*')
            @($global:IcFakeLdap.Searches | Where-Object { $_.SearchScope -ne [System.DirectoryServices.SearchScope]::Base }).Count | Should -Be 0
            @($global:IcFakeLdap.Paths | Sort-Object -Unique) | Should -Be @('LDAP://localhost:389/CN=poola,OU=Server Groups,DC=vdi,DC=vmware,DC=int')
            # One entry and one searcher per chunk, all released.
            $global:IcFakeLdap.Disposed | Should -Be 6
        }
    }

    It 'returns the values when the server does not split them' {
        $global:IcFakeLdap.FindOne = { param($s) New-IcFakeLdapResult @{ 'pae-memberdn' = @('CN=m0', 'CN=m1') } }
        InModuleScope 'HorizonMaintenance' {
            Set-IcFakeLdapMock
            # The function returns the list as one object (', $array') so an
            # empty list is not turned into $null; callers assign it first.
            $v = Read-IcLdapRangedValue -DistinguishedName 'CN=poola' -Attribute 'pae-memberdn'
            ($v -is [array]) | Should -BeTrue
            @($v) | Should -Be @('CN=m0', 'CN=m1')
            $global:IcFakeLdap.Searches.Count | Should -Be 1
        }
    }

    It 'returns an empty list when the object has no value at all' {
        $global:IcFakeLdap.FindOne = { param($s) New-IcFakeLdapResult @{ distinguishedname = @('CN=poola') } }
        InModuleScope 'HorizonMaintenance' {
            Set-IcFakeLdapMock
            $v = Read-IcLdapRangedValue -DistinguishedName 'CN=poola' -Attribute 'pae-memberdn'
            @($v).Count | Should -Be 0
        }
    }

    It 'throws, rather than returning a partial list, when the ranges stop early' {
        $global:IcFakeLdap.FindOne = {
            param($s)
            if ($s.PropertiesToLoad[0] -eq 'pae-memberdn;range=0-*') { New-IcFakeLdapResult @{ 'pae-memberdn;range=0-1' = @('CN=m0', 'CN=m1') } }
            else { New-IcFakeLdapResult @{ distinguishedname = @('CN=poola') } }
        }
        InModuleScope 'HorizonMaintenance' {
            Set-IcFakeLdapMock
            { Read-IcLdapRangedValue -DistinguishedName 'CN=poola' -Attribute 'pae-memberdn' } | Should -Throw '*without a final chunk*'
        }
    }

    It 'throws when the object is not found, and releases what it opened' {
        InModuleScope 'HorizonMaintenance' {
            Set-IcFakeLdapMock
            { Read-IcLdapRangedValue -DistinguishedName 'CN=gone' -Attribute 'pae-memberdn' } | Should -Throw '*was not found*'
            $global:IcFakeLdap.Disposed | Should -Be 2
        }
    }
}
