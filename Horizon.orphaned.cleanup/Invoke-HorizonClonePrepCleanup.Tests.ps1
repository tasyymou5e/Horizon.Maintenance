#Requires -Version 7.0
# Local tests with mocks only - nothing here contacts ADAM, Horizon, vCenter or runs iccleanup.

Describe 'Invoke-HorizonClonePrepCleanup' {
    BeforeAll {
        # PowerCLI stand-ins so the tests do not need PowerCLI loaded.
        function Get-Folder { [CmdletBinding()] param($Server, $Type, $Name, $Location) }
        function Get-VM { [CmdletBinding()] param($Server, $Location, $Name) }

        $scriptPath = Join-Path $PSScriptRoot 'Invoke-HorizonClonePrepCleanup.ps1'
        $text = Get-Content -LiteralPath $scriptPath -Raw
        $main = [regex]::Match($text, '(?m)^\$exitCode = 0\s*$')
        if (-not $main.Success) { throw 'Main block marker not found.' }
        $body = $text.Substring(0, $main.Index) -replace '(?m)^#Requires.*$', ''
        . ([scriptblock]::Create($body))

        $script:Run.LogDir = $TestDrive
        $script:Run.LogFile = Join-Path $TestDrive 'session.log'
        $script:Run.ErrorCsv = Join-Path $TestDrive 'errors.csv'
        Mock Write-Host {}

        function New-TestVm {
            param([string]$Name, [string]$MoRef, [string]$ClientUuid)
            $extra = @([pscustomobject]@{ Key = 'other.key'; Value = 'x' })
            if ($ClientUuid) { $extra += [pscustomobject]@{ Key = 'cloneprep.client.uuid'; Value = $ClientUuid } }
            $extra += [pscustomobject]@{ Key = 'cloneprep.replica.uuid'; Value = 'rep-1' }
            [pscustomobject]@{
                Name          = $Name
                PowerState    = 'PoweredOff'
                Folder        = [pscustomobject]@{ Name = 'sub' }
                VMHost        = [pscustomobject]@{ Name = 'esx01' }
                ExtensionData = [pscustomobject]@{
                    MoRef  = [pscustomobject]@{ Value = $MoRef }
                    Config = [pscustomobject]@{
                        ExtraConfig  = $extra
                        DatastoreUrl = @([pscustomobject]@{ Name = 'ds01' })
                        CreateDate   = [datetime]'2026-01-02T03:04:05Z'
                    }
                }
            }
        }
    }

    BeforeEach {
        $script:Run.Errors.Clear()
        $script:Run.Summary.Clear()
        $script:Run.Outputs.Clear()
        $script:Run.Aborted = $false
        $script:Run.Mode = 'Report'
        $script:Run.Interactive = $false
        $script:Run['IcLaunched'] = 0
        $script:VcSessions.Clear()
    }

    Context 'Constants match the Omnissa cloneprep-support strings' {
        It 'has the four ClonePrep folder names with exact casing' {
            $script:ClonePrepFolderNames | Should -Be @('ClonePrepInternalTemplateFolder', 'ClonePrepParentVmFolder', 'ClonePrepReplicaVmFolder', 'ClonePrepResyncVmFolder')
        }
        It 'has the three cloneprep extraConfig keys' {
            @($script:ClonePrepKeys.Values) | Should -Be @('cloneprep.client.uuid', 'cloneprep.replica.uuid', 'cloneprep.internal.template.uuid')
        }
    }

    Context 'ConvertFrom-CpSelection' {
        It 'treats blank and A as all' {
            (ConvertFrom-CpSelection -Text '' -Max 3).All | Should -BeTrue
            (ConvertFrom-CpSelection -Text 'a' -Max 3).All | Should -BeTrue
        }
        It 'expands lists and ranges' {
            $r = ConvertFrom-CpSelection -Text '1,3,5-7' -Max 8
            $r.All | Should -BeFalse
            $r.Numbers | Should -Be @(1, 3, 5, 6, 7)
        }
        It 'accepts N alone and with numbers' {
            $r = ConvertFrom-CpSelection -Text 'N' -Max 2
            $r.Unassigned | Should -BeTrue
            @($r.Numbers).Count | Should -Be 0
            (ConvertFrom-CpSelection -Text '2,n' -Max 2).Numbers | Should -Be @(2)
        }
        It 'rejects <Text>' -ForEach @(@{ Text = '0' }, @{ Text = '9' }, @{ Text = '5-3' }, @{ Text = 'x' }, @{ Text = '1,,2' }, @{ Text = '-1' }) {
            ConvertFrom-CpSelection -Text $Text -Max 8 | Should -BeNullOrEmpty
        }
    }

    Context 'Name and argument helpers' {
        It 'reads the CN of a DN under OU=Servers only' {
            Get-CpServerRdn 'CN=ABC-123,OU=Servers,DC=vdi,DC=vmware,DC=int' | Should -Be 'abc-123'
            Get-CpServerRdn 'CN=pool1,OU=Server Groups,DC=vdi,DC=vmware,DC=int' | Should -Be ''
        }
        It 'shortens names to the first DNS label' {
            Get-CpShortName 'VM01.corp.local' | Should -Be 'vm01'
            Get-CpShortName '' | Should -Be ''
        }
        It 'builds the iccleanup argument line without quoting plain values' {
            ConvertTo-CpArgumentLine -ArgumentList @('-vc', 'vc01.corp.local', '-uid', 'administrator@vsphere.local', '-skipCertVeri', '-clientId', 'abc') |
                Should -Be '-vc vc01.corp.local -uid administrator@vsphere.local -skipCertVeri -clientId abc'
        }
        It 'quotes values with spaces and doubles a trailing backslash' {
            ConvertTo-CpArgumentLine -ArgumentList @('C:\a b\') | Should -Be '"C:\a b\\"'
        }
    }

    Context 'Invoke-CpPaeVmClassification' {
        BeforeAll {
            $old = (Get-Date).ToUniversalTime().AddDays(-30)
            $recent = (Get-Date).ToUniversalTime().AddHours(-1)
            function New-TestEntry($Cn, $Name, $Moid, $Created, $Path = '') {
                [pscustomobject]@{ DN = "CN=$Cn,OU=Servers,DC=vdi,DC=vmware,DC=int"; CN = $Cn; DisplayName = $Name; IpHostNumber = ''; MOID = $Moid; VmPath = $Path; WhenCreated = $Created }
            }
            $entries = @(
                New-TestEntry 'g1' 'vm1.corp.local' 'vm-1' $old
                New-TestEntry 'g2' 'vm2' 'vm-2' $old
                New-TestEntry 'g3' 'vm3' 'vm-3' $old
                New-TestEntry 'g4' '' 'vm-4' $old
                New-TestEntry 'g5' 'vm5' 'vm-5' $recent
                New-TestEntry 'g6' 'vm6' 'vm-6' $null
                New-TestEntry 'g8' 'vm8' 'vm-8' $old
                New-TestEntry 'g9' '10.0.0.9' 'vm-9' $old
                New-TestEntry 'g10' 'vm10' '' $old '/DC1/vm/vm10x'
                New-TestEntry 'g11' 'vm11' 'vm-11' $old
            )
            $horizon = [pscustomobject]@{
                Machines   = @([pscustomobject]@{ id = 'm1'; name = 'VM1' }, [pscustomobject]@{ id = 'g8'; name = 'renamed' })
                RdsServers = @([pscustomobject]@{ id = 'r1'; name = 'rds'; dns_name = 'vm11.corp.local' })
            }
            $moids = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            $null = $moids.Add('vm-2')
            $names = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
            $null = $names.Add('vm10x')
            $vcenter = [pscustomobject]@{ Moids = $moids; Names = $names }
            $p1 = [pscustomobject]@{ DN = 'CN=p1,OU=Server Groups,DC=vdi,DC=vmware,DC=int'; Cn = 'p1' }
            $p2 = [pscustomobject]@{ DN = 'CN=p2,OU=Server Groups,DC=vdi,DC=vmware,DC=int'; Cn = 'p2' }
            $poolByCn = @{ g3 = $p1; g1 = $p2 }
            $cutoff = (Get-Date).ToUniversalTime().AddDays(-2)
        }

        It 'gives each record the expected verdict' {
            $scope = [pscustomobject]@{ All = $true; Pools = @($p1, $p2); Unassigned = $true; PoolByCn = $poolByCn }
            $rows = Invoke-CpPaeVmClassification -Entries $entries -Scope $scope -Horizon $horizon -VCenter $vcenter -CutoffUtc $cutoff
            $byCn = @{}
            foreach ($r in $rows) { $byCn[$r.CN] = $r }
            $byCn['g1'].Verdict | Should -Be 'known to Horizon'
            $byCn['g2'].Verdict | Should -Match '^VM exists in vCenter'
            $byCn['g3'].Verdict | Should -Match '^STALE'
            $byCn['g4'].Verdict | Should -Match '^no usable name'
            $byCn['g5'].Verdict | Should -Match '^created inside the grace period'
            $byCn['g6'].Verdict | Should -Match '^created inside the grace period'
            $byCn['g8'].Verdict | Should -Be 'known to Horizon'
            $byCn['g9'].Verdict | Should -Match '^no usable name'
            $byCn['g10'].Verdict | Should -Match '^VM exists in vCenter'
            $byCn['g11'].Verdict | Should -Be 'known to Horizon'
            @($rows | Where-Object Stale).CN | Should -Be @('g3')
            $rows[0].CN | Should -Be 'g3'
            $rows[0].No | Should -Be 1
            $rows[0].Pool | Should -Be 'p1'
            @($rows | Where-Object { -not $_.Stale -and $_.No -ne 0 }).Count | Should -Be 0
        }

        It 'limits rows to the selected pools by DN' {
            $copyOfP1 = [pscustomobject]@{ DN = $p1.DN; Cn = 'p1' }
            $scope = [pscustomobject]@{ All = $false; Pools = @($copyOfP1); Unassigned = $false; PoolByCn = $poolByCn }
            $rows = Invoke-CpPaeVmClassification -Entries $entries -Scope $scope -Horizon $horizon -VCenter $vcenter -CutoffUtc $cutoff
            @($rows).CN | Should -Be @('g3')
        }

        It 'includes records in no pool only when N was chosen' {
            $scope = [pscustomobject]@{ All = $false; Pools = @($p2); Unassigned = $true; PoolByCn = $poolByCn }
            $rows = Invoke-CpPaeVmClassification -Entries $entries -Scope $scope -Horizon $horizon -VCenter $vcenter -CutoffUtc $cutoff
            @($rows).Count | Should -Be 9
            @($rows).CN | Should -Not -Contain 'g3'
        }
    }

    Context 'Select-CpPoolScope' {
        BeforeAll {
            $pools = @(
                [pscustomobject]@{ DN = 'CN=a,OU=Server Groups,DC=vdi'; Cn = 'a'; DisplayName = 'A'; MemberCns = @('g1') }
                [pscustomobject]@{ DN = 'CN=b,OU=Server Groups,DC=vdi'; Cn = 'b'; DisplayName = 'B'; MemberCns = @('g2') }
            )
            $entries = @([pscustomobject]@{ CN = 'G1' }, [pscustomobject]@{ CN = 'g2' }, [pscustomobject]@{ CN = 'g3' })
        }
        It 'selects everything without a console' {
            $s = Select-CpPoolScope -Pools $pools -Entries $entries
            $s.All | Should -BeTrue
            @($s.Pools).Count | Should -Be 2
        }
        It 'selects the numbered pool at the prompt' {
            $script:Run.Interactive = $true
            Mock Read-Host { '2' }
            $s = Select-CpPoolScope -Pools $pools -Entries $entries
            $s.All | Should -BeFalse
            @($s.Pools).Cn | Should -Be @('b')
            $s.Unassigned | Should -BeFalse
        }
    }

    Context 'Invoke-CpApiGet' {
        BeforeEach {
            $script:Api = @{ Server = 'cs01.corp.local'; SkipCert = $false; Headers = @{ Authorization = 'Bearer test' } }
        }
        AfterEach { $script:Api = $null }

        It 'falls back past a 404 version and follows HAS_MORE_RECORDS' {
            Mock Invoke-RestMethod {
                if ($Uri -like '*/inventory/v1/*') {
                    $response = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::NotFound)
                    throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Not Found', $response)
                }
                $first = $Uri -like '*page=1&*'
                for ($i = 1; $i -lt 30; $i++) {
                    try {
                        $null = Get-Variable -Name MaxPages -Scope $i -ErrorAction Stop
                        Set-Variable -Name headers -Scope $i -Value @{ 'HAS_MORE_RECORDS' = @($(if ($first) { 'true' } else { 'false' })) }
                        break
                    }
                    catch [System.Management.Automation.ItemNotFoundException] { continue }
                    catch { break }
                }
                if ($first) { @([pscustomobject]@{ id = 'a' }, [pscustomobject]@{ id = 'b' }) } else { @([pscustomobject]@{ id = 'c' }) }
            }
            $items = Invoke-CpApiGet -Resource 'machines'
            @($items).id | Should -Be @('a', 'b', 'c')
            Should -Invoke Invoke-RestMethod -Times 3 -Exactly
            Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter { $Uri -eq 'https://cs01.corp.local/rest/inventory/v2/machines?page=2&size=500' }
        }

        It 'returns null and records an error on HTTP 500' {
            Mock Invoke-RestMethod {
                $response = [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]::InternalServerError)
                throw [Microsoft.PowerShell.Commands.HttpResponseException]::new('Server Error', $response)
            }
            $items = Invoke-CpApiGet -Resource 'machines'
            $null -eq $items | Should -BeTrue
            $script:Run.Errors.Count | Should -Be 1
        }

        It 'returns an empty list (not null) when the resource is empty' {
            Mock Invoke-RestMethod { }
            $items = Invoke-CpApiGet -Resource 'rds-servers'
            $null -eq $items | Should -BeFalse
            @($items).Count | Should -Be 0
        }
    }

    Context 'Get-CpClonePrepInventory' {
        BeforeEach {
            $script:VcSessions.Add([pscustomobject]@{ Name = 'vc01.corp.local'; User = 'administrator@vsphere.local'; SkipCert = $false; Server = 'vc01' })
            Mock Get-Folder {
                @(
                    [pscustomobject]@{ Name = 'ClonePrepReplicaVmFolder'; ExtensionData = [pscustomobject]@{ MoRef = [pscustomobject]@{ Value = 'group-v1' } } }
                    [pscustomobject]@{ Name = 'clonepreptemplateINTERNALfolder'; ExtensionData = [pscustomobject]@{ MoRef = [pscustomobject]@{ Value = 'group-v9' } } }
                    [pscustomobject]@{ Name = 'clonePrepParentVMFolder'; ExtensionData = [pscustomobject]@{ MoRef = [pscustomobject]@{ Value = 'group-v2' } } }
                    [pscustomobject]@{ Name = 'Discovered virtual machine'; ExtensionData = [pscustomobject]@{ MoRef = [pscustomobject]@{ Value = 'group-v3' } } }
                )
            }
            Mock Get-VM {
                switch ($Location.Name) {
                    'ClonePrepReplicaVmFolder' { New-TestVm -Name 'cp-replica-1' -MoRef 'vm-10' -ClientUuid '{AAAA1111-2222-3333-4444-555566667777}' }
                    'clonePrepParentVMFolder' { New-TestVm -Name 'cp-parent-1' -MoRef 'vm-11' -ClientUuid 'bbbb' ; New-TestVm -Name 'x' -MoRef 'vm-12' -ClientUuid '' }
                    default { throw "unexpected folder $($Location.Name)" }
                }
            }
        }

        It 'reads only the four ClonePrep folders and classifies the owner' {
            $inv = Get-CpClonePrepInventory -PodClientId 'aaaa1111-2222-3333-4444-555566667777' -Label 'before'
            $inv.Ok | Should -BeTrue
            @($inv.Rows).Count | Should -Be 3
            $replica = $inv.Rows | Where-Object MoRef -eq 'vm-10'
            $replica.Owner | Should -Be 'this pod'
            $replica.ClonePrepFolder | Should -Be 'ClonePrepReplicaVmFolder'
            $replica.NamePrefix | Should -Be 'cp-replica'
            $replica.ReplicaUuid | Should -Be 'rep-1'
            $replica.CloneprepKeyNames | Should -Be 'cloneprep.client.uuid;cloneprep.replica.uuid'
            $replica.Datastores | Should -Be 'ds01'
            ($inv.Rows | Where-Object MoRef -eq 'vm-11').Owner | Should -Be 'other client id'
            ($inv.Rows | Where-Object MoRef -eq 'vm-12').Owner | Should -Match '^unknown'
            Should -Invoke Get-VM -Times 2 -Exactly
        }
    }

    Context 'Compare-CpClonePrepInventory' {
        It 'reports removed, still present and new VMs by vCenter and MoRef' {
            $before = [pscustomobject]@{ Ok = $true; Rows = @(
                    [pscustomobject]@{ VCenter = 'vc1'; MoRef = 'vm-1'; VmName = 'cp-replica-1'; ClonePrepFolder = 'ClonePrepReplicaVmFolder'; Owner = 'this pod'; CreateDate = '' }
                    [pscustomobject]@{ VCenter = 'vc1'; MoRef = 'vm-2'; VmName = 'cp-parent-1'; ClonePrepFolder = 'ClonePrepParentVmFolder'; Owner = 'this pod'; CreateDate = '' }
                ) }
            $after = [pscustomobject]@{ Ok = $true; Rows = @(
                    [pscustomobject]@{ VCenter = 'vc1'; MoRef = 'vm-2'; VmName = 'cp-parent-1'; ClonePrepFolder = 'ClonePrepParentVmFolder'; Owner = 'this pod'; CreateDate = '' }
                    [pscustomobject]@{ VCenter = 'vc1'; MoRef = 'vm-3'; VmName = 'cp-template-2'; ClonePrepFolder = 'ClonePrepInternalTemplateFolder'; Owner = 'this pod'; CreateDate = '' }
                ) }
            Compare-CpClonePrepInventory -Before $before -After $after
            $diff = Import-Csv -LiteralPath (Join-Path $TestDrive 'clone-prep-diff.csv')
            ($diff | Where-Object MoRef -eq 'vm-1').Status | Should -Be 'Removed'
            ($diff | Where-Object MoRef -eq 'vm-2').Status | Should -Be 'StillPresent'
            ($diff | Where-Object MoRef -eq 'vm-3').Status | Should -Be 'New'
            $script:Run.Summary[-1] | Should -Match '1 VM\(s\) removed, 1 still present'
        }
    }

    Context 'Invoke-CpPaeVmRemoval gates' {
        BeforeAll {
            $pre = [pscustomobject]@{ VdmExport = 'C:\fake\vdmexport.exe' }
            function New-TestReport([bool]$Trusted = $true, [int]$AgeMinutes = 1) {
                [pscustomobject]@{
                    Created = (Get-Date).AddMinutes(-$AgeMinutes)
                    Trusted = $Trusted
                    Reasons = @(if (-not $Trusted) { 'test reason' })
                    Rows    = @(
                        [pscustomobject]@{ No = 1; Stale = $true; NoName = $false; DisplayName = 'vm3'; Pool = 'p1'; DN = 'CN=g3,OU=Servers,DC=vdi,DC=vmware,DC=int' }
                        [pscustomobject]@{ No = 0; Stale = $false; NoName = $false; DisplayName = 'vm1'; Pool = 'p1'; DN = 'CN=g1,OU=Servers,DC=vdi,DC=vmware,DC=int' }
                    )
                }
            }
        }
        BeforeEach {
            Mock Invoke-CpAdamBackup { 'C:\fake\backup.ldf' }
            Mock Remove-CpPaeVmRecord { [pscustomobject]@{ Time = ''; No = $Row.No; DisplayName = $Row.DisplayName; Pool = $Row.Pool; DN = $Row.DN; Outcome = 'Removed'; Detail = 'mock' } }
            Mock Confirm-CpPhrase { $true }
            Mock Read-CpYesNo { $true }
            Mock Read-Host { '1' }
        }

        It 'deletes nothing in Report mode' {
            Invoke-CpPaeVmRemoval -Report (New-TestReport) -Pre $pre
            Should -Invoke Invoke-CpAdamBackup -Times 0 -Exactly
            Should -Invoke Remove-CpPaeVmRecord -Times 0 -Exactly
        }
        It 'deletes nothing from an untrusted scan' {
            $script:Run.Mode = 'Cleanup'; $script:Run.Interactive = $true
            Invoke-CpPaeVmRemoval -Report (New-TestReport -Trusted $false) -Pre $pre
            Should -Invoke Remove-CpPaeVmRecord -Times 0 -Exactly
        }
        It 'deletes nothing from a scan older than the limit' {
            $script:Run.Mode = 'Cleanup'; $script:Run.Interactive = $true
            Invoke-CpPaeVmRemoval -Report (New-TestReport -AgeMinutes 500) -Pre $pre
            Should -Invoke Remove-CpPaeVmRecord -Times 0 -Exactly
        }
        It 'deletes nothing without a console' {
            $script:Run.Mode = 'Cleanup'
            Invoke-CpPaeVmRemoval -Report (New-TestReport) -Pre $pre
            Should -Invoke Read-Host -Times 0 -Exactly
            Should -Invoke Remove-CpPaeVmRecord -Times 0 -Exactly
        }
        It 'deletes nothing when the typed phrase is not given' {
            $script:Run.Mode = 'Cleanup'; $script:Run.Interactive = $true
            Mock Confirm-CpPhrase { $false }
            Invoke-CpPaeVmRemoval -Report (New-TestReport) -Pre $pre
            Should -Invoke Invoke-CpAdamBackup -Times 0 -Exactly
            Should -Invoke Remove-CpPaeVmRecord -Times 0 -Exactly
            $script:Run.Aborted | Should -BeTrue
        }
        It 'deletes nothing when provisioning is not confirmed as disabled' {
            $script:Run.Mode = 'Cleanup'; $script:Run.Interactive = $true
            Mock Read-CpYesNo { $false }
            Invoke-CpPaeVmRemoval -Report (New-TestReport) -Pre $pre
            Should -Invoke Confirm-CpPhrase -Times 0 -Exactly
            Should -Invoke Remove-CpPaeVmRecord -Times 0 -Exactly
        }
        It 'deletes nothing when the backup fails' {
            $script:Run.Mode = 'Cleanup'; $script:Run.Interactive = $true
            Mock Invoke-CpAdamBackup { $null }
            Invoke-CpPaeVmRemoval -Report (New-TestReport) -Pre $pre
            Should -Invoke Remove-CpPaeVmRecord -Times 0 -Exactly
        }
        It 'backs up once and deletes only the selected stale record' {
            $script:Run.Mode = 'Cleanup'; $script:Run.Interactive = $true
            Invoke-CpPaeVmRemoval -Report (New-TestReport) -Pre $pre
            Should -Invoke Invoke-CpAdamBackup -Times 1 -Exactly
            Should -Invoke Remove-CpPaeVmRecord -Times 1 -Exactly -ParameterFilter { $Row.DN -eq 'CN=g3,OU=Servers,DC=vdi,DC=vmware,DC=int' }
            Test-Path (Join-Path $TestDrive 'pae-vm-removal.csv') | Should -BeTrue
        }
    }

    Context 'Invoke-CpIcCleanupSession' {
        BeforeAll {
            $pre = [pscustomobject]@{ IcCleanup = 'C:\fake\iccleanup.cmd'; ToolsPath = 'C:\fake'; PodClientId = 'aaaa1111-2222-3333-4444-555566667777' }
            function New-TestBefore([string]$Owner = 'this pod') {
                [pscustomobject]@{ Ok = $true; Rows = @([pscustomobject]@{ VCenter = 'vc01.corp.local'; MoRef = 'vm-10'; VmName = 'cp-replica-1'; ClonePrepFolder = 'ClonePrepReplicaVmFolder'; Owner = $Owner }) }
            }
        }
        BeforeEach {
            $script:VcSessions.Add([pscustomobject]@{ Name = 'vc01.corp.local'; User = 'administrator@vsphere.local'; SkipCert = $true; Server = 'vc01' })
            Mock New-Item {}
            Mock Get-ChildItem {}
            Mock Confirm-CpPhrase { $true }
            Mock Read-CpYesNo { $true }
            Mock Start-Process {
                $proc = [pscustomobject]@{ Handle = [IntPtr]1; ExitCode = 0 }
                $proc | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value { }
                $proc
            }
        }

        It 'does not start iccleanup in Report mode' {
            Invoke-CpIcCleanupSession -Pre $pre -Before (New-TestBefore)
            Should -Invoke Start-Process -Times 0 -Exactly
        }
        It 'does not start iccleanup when the folders are empty' {
            $script:Run.Mode = 'Cleanup'
            Invoke-CpIcCleanupSession -Pre $pre -Before ([pscustomobject]@{ Ok = $true; Rows = @() })
            Should -Invoke Start-Process -Times 0 -Exactly
        }
        It 'starts iccleanup console-attached with -clientId after the typed phrase' {
            $script:Run.Mode = 'Cleanup'
            Invoke-CpIcCleanupSession -Pre $pre -Before (New-TestBefore)
            Should -Invoke Start-Process -Times 1 -Exactly -ParameterFilter {
                $FilePath -eq 'C:\fake\iccleanup.cmd' -and
                ($ArgumentList -join ' ') -eq '-vc vc01.corp.local -uid administrator@vsphere.local -skipCertVeri -clientId aaaa1111-2222-3333-4444-555566667777' -and
                $NoNewWindow -and $PassThru -and $WorkingDirectory -eq 'C:\fake'
            }
            [int]$script:Run['IcLaunched'] | Should -Be 1
            $script:Run.Errors.Count | Should -Be 0
        }
        It 'records an error when iccleanup exits non-zero' {
            $script:Run.Mode = 'Cleanup'
            Mock Start-Process {
                $proc = [pscustomobject]@{ Handle = [IntPtr]1; ExitCode = 1 }
                $proc | Add-Member -MemberType ScriptMethod -Name WaitForExit -Value { }
                $proc
            }
            Invoke-CpIcCleanupSession -Pre $pre -Before (New-TestBefore)
            $script:Run.Errors.Count | Should -Be 1
        }
        It 'does not start iccleanup when the typed phrase is not given' {
            $script:Run.Mode = 'Cleanup'
            Mock Confirm-CpPhrase { $false }
            Invoke-CpIcCleanupSession -Pre $pre -Before (New-TestBefore)
            Should -Invoke Start-Process -Times 0 -Exactly
            $script:Run.Aborted | Should -BeTrue
        }
        It 'asks before using a client id no internal VM carries' {
            $script:Run.Mode = 'Cleanup'
            Mock Read-CpYesNo { $false }
            Invoke-CpIcCleanupSession -Pre $pre -Before (New-TestBefore -Owner 'other client id')
            Should -Invoke Read-CpYesNo -Times 1 -Exactly
            Should -Invoke Start-Process -Times 0 -Exactly
        }
    }

    Context 'Prompts without a console' {
        It 'Confirm-CpPhrase refuses' {
            Confirm-CpPhrase -Phrase 'DELETE' -What 'test' | Should -BeFalse
        }
        It 'Read-CpYesNo returns the default' {
            Read-CpYesNo -Question 'q' -Default $true | Should -BeTrue
        }
        It 'Read-CpText throws when there is no valid default' {
            { Read-CpText -Question 'vCenter' -Pattern '^x$' } | Should -Throw
        }
    }
}
