<#
  The build contract.

  build.ps1 already refuses to produce a single file that breaks any of these
  rules, but a build is a slow way to find out. These run in a second, so the
  drift gets caught while it is still one edit old - and the generated-file
  half also re-checks the artefact that actually ships, which is the one thing
  a source-only test suite cannot see.

  The generated-file tests skip themselves when nothing has been built yet.
#>

BeforeDiscovery {
    . (Join-Path $PSScriptRoot '_Common.ps1')
    $global:IcTest.Public = Join-Path $global:IcTest.Source 'Public'
    $global:IcTest.HasGenerated = Test-Path -LiteralPath $global:IcTest.Generated
}

BeforeAll {
    . (Join-Path $PSScriptRoot '_Common.ps1')
    $global:IcTest.Public = Join-Path $global:IcTest.Source 'Public'

    function global:Get-IcManifestData {
        return Import-PowerShellDataFile -LiteralPath $global:IcTest.Manifest
    }

    function global:Get-IcFunctionNames {
        <# Every function name an AST defines, at any depth. #>
        param([Parameter(Mandatory)]$Ast)
        $predicate = { param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }
        return @($Ast.FindAll($predicate, $true) | ForEach-Object { $_.Name })
    }

    function global:Get-IcGeneratedAst {
        <# Parsed AST of the built single file, plus any parse errors. #>
        $errors = $null
        $tokens = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile(
            $global:IcTest.Generated, [ref]$tokens, [ref]$errors)
        return [pscustomobject]@{ Ast = $ast; Errors = @($errors) }
    }
}

Describe 'Version parity' {

    It 'declares the same version in IcContext.ps1 and the manifest' {
        # build.ps1 reads the source version with this same regex, so if the
        # assignment is ever reformatted past it, this test says so first.
        $contextFile = Join-Path $global:IcTest.Source 'Private\IcContext.ps1'
        $text  = Get-Content -LiteralPath $contextFile -Raw
        $match = [regex]::Match($text, "(?m)^\s*\`$script:ScriptVersion\s*=\s*'([^']+)'")

        $match.Success | Should -BeTrue -Because 'build.ps1 needs to find $script:ScriptVersion'
        $match.Groups[1].Value | Should -Be ([string](Get-IcManifestData).ModuleVersion)
    }

    It 'reports that same version from the imported module' {
        $expected = [string](Get-IcManifestData).ModuleVersion
        (Get-Module HorizonMaintenance).Version.ToString() | Should -Be $expected
    }

    It 'names a version PowerShell can parse as one' {
        { [version](Get-IcManifestData).ModuleVersion } | Should -Not -Throw
    }
}

Describe 'Manifest exports' {

    It 'exports every command file in Public\' {
        $public   = @(Get-ChildItem -LiteralPath $global:IcTest.Public -Filter '*.ps1' -File)
        $exported = @((Get-IcManifestData).FunctionsToExport)

        $public.Count | Should -BeGreaterThan 0
        $missing = @($public.BaseName | Where-Object { $exported -notcontains $_ })
        $missing | Should -BeNullOrEmpty -Because 'a Public\ command that is not exported is unreachable'
    }

    It 'exports nothing that does not exist' {
        # A stale name here is worse than a missing one: Import-Module warns
        # and carries on, so the menu fails at the moment an operator picks it.
        $available = @((Get-Module HorizonMaintenance).ExportedFunctions.Keys)
        $phantom   = @((Get-IcManifestData).FunctionsToExport | Where-Object { $available -notcontains $_ })
        $phantom | Should -BeNullOrEmpty
    }

    It 'lists exports explicitly rather than with a wildcard' {
        # FunctionsToExport = '*' would publish every private helper and make
        # the public surface whatever the last edit happened to leave behind.
        $exported = @((Get-IcManifestData).FunctionsToExport)
        $exported | Should -Not -Contain '*'
        @($exported | Where-Object { $_ -match '[\*\?]' }) | Should -BeNullOrEmpty
    }

    It 'keeps the private helpers private' {
        $exported = @((Get-IcManifestData).FunctionsToExport)
        $internal = @(
            'Show-IcMenu'
            'Start-IcMenuLoop'
            'Invoke-IcTool'
            'Get-IcToolHelp'
            'Connect-IcHorizonApi'
            'Confirm-IcDestructive'
        )
        foreach ($name in $internal) {
            $exported | Should -Not -Contain $name -Because "$name is an internal detail"
        }
    }

    It 'names every file in Public\ after the command it defines' {
        $offenders = foreach ($file in Get-ChildItem -LiteralPath $global:IcTest.Public -Filter '*.ps1' -File) {
            $text = Get-Content -LiteralPath $file.FullName -Raw
            if ($text -notmatch ("(?m)^function\s+" + [regex]::Escape($file.BaseName) + "\s*\{")) {
                $file.Name
            }
        }
        @($offenders) | Should -BeNullOrEmpty
    }
}

Describe 'Source files' {

    It 'parses <_> without errors' -ForEach @(
        @(Get-ChildItem -LiteralPath (Join-Path $global:IcTest.Source 'Private') -Filter '*.ps1' -File).FullName +
        @(Get-ChildItem -LiteralPath (Join-Path $global:IcTest.Source 'Public')  -Filter '*.ps1' -File).FullName
    ) {
        $errors = $null
        $tokens = $null
        $null = [System.Management.Automation.Language.Parser]::ParseFile($_, [ref]$tokens, [ref]$errors)
        @($errors) | Should -BeNullOrEmpty
    }

    It 'defines each function exactly once across the whole source tree' {
        # Two files defining the same name is silent in module form - the last
        # one loaded wins - but build.ps1 turns it into a hard failure. Catch
        # it here instead.
        $names = foreach ($file in Get-ChildItem -LiteralPath $global:IcTest.Source -Filter '*.ps1' -File -Recurse) {
            $errors = $null
            $tokens = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
            Get-IcFunctionNames -Ast $ast
        }
        @($names | Group-Object | Where-Object Count -gt 1 | ForEach-Object Name) | Should -BeNullOrEmpty
    }
}

Describe 'Embeddable data files' {

    It 'loads <_> as data' -ForEach @(
        @(Get-ChildItem -LiteralPath $global:IcTest.Data -Filter '*.psd1' -File).FullName
    ) {
        { Import-PowerShellDataFile -LiteralPath $_ } | Should -Not -Throw
    }

    It 'keeps <_> free of a here-string terminator' -ForEach @(
        @(Get-ChildItem -LiteralPath $global:IcTest.Data -Filter '*.psd1' -File).FullName
    ) {
        # build.ps1 embeds each of these verbatim in a single-quoted
        # here-string. A line whose first non-space characters are '@ would
        # close it early and truncate the generated script without an error,
        # so the rule is worth stating twice.
        $offending = @((Get-Content -LiteralPath $_) | Where-Object { $_ -match "^\s*'@" })
        $offending | Should -BeNullOrEmpty
    }
}

Describe 'The generated single file' -Skip:(-not $global:IcTest.HasGenerated) {

    BeforeAll {
        $global:IcGenerated = Get-IcGeneratedAst
    }

    AfterAll { $global:IcGenerated = $null }

    It 'parses without errors' {
        $global:IcGenerated.Errors | Should -BeNullOrEmpty
    }

    It 'defines each function exactly once' {
        $names = Get-IcFunctionNames -Ast $global:IcGenerated.Ast
        $names.Count | Should -BeGreaterThan 50
        @($names | Group-Object | Where-Object Count -gt 1 | ForEach-Object Name) | Should -BeNullOrEmpty
    }

    It 'contains every command the module exports' {
        $names = Get-IcFunctionNames -Ast $global:IcGenerated.Ast
        foreach ($exportedName in (Get-IcManifestData).FunctionsToExport) {
            $names | Should -Contain $exportedName
        }
    }

    It 'offers exactly the tasks the data file defines on -Task' {
        # The launcher gets a literal [ValidateSet(...)] baked in at build
        # time, because a single file has no module to complete against. If
        # menu.psd1 gains a task and the file is not rebuilt, -Task rejects it.
        $param = $global:IcGenerated.Ast.ParamBlock.Parameters |
            Where-Object { $_.Name.VariablePath.UserPath -eq 'Task' }
        $param | Should -Not -BeNullOrEmpty

        $attribute = $param.Attributes | Where-Object { $_.TypeName.Name -eq 'ValidateSet' }
        $attribute | Should -Not -BeNullOrEmpty

        $allowed  = @($attribute.PositionalArguments | ForEach-Object { $_.Value })
        $expected = @((Get-IcMenuDefinition).TaskNames)

        $allowed.Count | Should -Be $expected.Count
        foreach ($name in $expected) { $allowed | Should -Contain $name }
    }

    It 'still requires PowerShell 7' {
        # The script uses ?? and $PSNativeCommandUseErrorActionPreference;
        # under 5.1 it would fail somewhere less obvious than the first line.
        (Get-Content -LiteralPath $global:IcTest.Generated -TotalCount 20) -join "`n" |
            Should -Match '(?m)^#Requires -Version 7'
    }

    It 'carries the version the source says it should' {
        $expected = [string](Get-IcManifestData).ModuleVersion
        $head = (Get-Content -LiteralPath $global:IcTest.Generated -TotalCount 80) -join "`n"
        $head | Should -Match ([regex]::Escape($expected))
    }

    It 'embeds every data file' {
        $text = Get-Content -LiteralPath $global:IcTest.Generated -Raw
        $text | Should -Match '\$script:IcEmbeddedData\s*=\s*@\{'
        foreach ($file in Get-ChildItem -LiteralPath $global:IcTest.Data -Filter '*.psd1' -File) {
            $text | Should -Match ("(?m)^\s+" + [regex]::Escape($file.BaseName) + "\s*=\s*@'")
        }
    }

    It 'has no Export-ModuleMember left in it' {
        # Harmless in a module, a terminating error in a plain script.
        $text = Get-Content -LiteralPath $global:IcTest.Generated -Raw
        $text | Should -Not -Match '(?m)^\s*Export-ModuleMember'
    }

    It 'is UTF-8 with a BOM and CRLF throughout' {
        # Both matter on a Connection Server: the BOM keeps non-ASCII text
        # rendering the same in every host, and an operator opening the file
        # in Notepad expects CRLF.
        $bytes = [System.IO.File]::ReadAllBytes($global:IcTest.Generated)
        $bytes[0] | Should -Be 0xEF
        $bytes[1] | Should -Be 0xBB
        $bytes[2] | Should -Be 0xBF

        $loneLf = 0
        for ($i = 0; $i -lt $bytes.Length; $i++) {
            if ($bytes[$i] -eq 0x0A -and ($i -eq 0 -or $bytes[$i - 1] -ne 0x0D)) { $loneLf++ }
        }
        $loneLf | Should -Be 0
    }
}
