#Requires -Version 7.0
<#
.SYNOPSIS
    Build the single-file Invoke-HorizonMaintenance.ps1 from Source\.

.DESCRIPTION
    A Connection Server is not a place where you want to install a module,
    trust a repository, or explain a folder layout to whoever is on call. So
    Source\ is the thing you edit and this script produces the thing you
    copy: one self-contained .ps1, no install step, no Import-Module.

    What it does, in order:

      1  Checks that ModuleVersion in Source\HorizonMaintenance.psd1 matches
         $script:ScriptVersion in Source\Private\IcContext.ps1. A version
         that only got bumped in one place is a build failure, not a warning.
      2  Imports the module. This alone catches a syntax error, a broken
         .psd1, a duplicate menu key and a task that points at nothing,
         because the loader calls Initialize-IcData and Get-IcMenuDefinition.
      3  Checks the manifest exports every command in Source\Public\, and
         that nothing is exported which does not exist.
      4  Embeds Source\Data\*.psd1 as single-quoted here-strings and
         verifies none of them contains a line that would close one early.
      5  Generates the launcher's [ValidateSet(...)] and its .PARAMETER Task
         help from Data\menu.psd1, so the command line, the menu and the
         dispatcher cannot drift apart.
      6  Concatenates Launcher\header, the data block, Private\, Public\ and
         Launcher\footer; writes UTF-8 with BOM and CRLF, which is what
         Windows PowerShell hosts and Notepad on a jump box expect.
      7  Parses the result, counts the functions, and refuses to leave a
         broken file on disk.
      8  Runs PSScriptAnalyzer and Pester when they are installed.
      9  Smoke-tests the generated file in a child pwsh: -Task PrereqCheck
         -DryRun and -Task LogMaintenance, into a throwaway log root.

.PARAMETER OutputPath
    Where to write the generated script. Defaults to
    Invoke-HorizonMaintenance.ps1 beside this build script.

.PARAMETER SkipAnalyzer
    Do not run PSScriptAnalyzer.

.PARAMETER SkipTests
    Do not run Pester.

.PARAMETER SkipSmokeTest
    Do not run the generated file. Use on a machine where even a dry run is
    unwelcome; the parse and function-count checks still run.

.PARAMETER TreatAnalyzerWarningAsError
    Fail the build on any PSScriptAnalyzer diagnostic, not just Errors.

.EXAMPLE
    .\build.ps1

.EXAMPLE
    .\build.ps1 -SkipTests -SkipSmokeTest

.NOTES
    Nothing in Source\ is modified. The build only reads.
#>
[CmdletBinding()]
param(
    [string]$OutputPath,
    [switch]$SkipAnalyzer,
    [switch]$SkipTests,
    [switch]$SkipSmokeTest,
    [switch]$TreatAnalyzerWarningAsError
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'

$root       = $PSScriptRoot
$sourceDir  = Join-Path $root 'Source'
$dataDir    = Join-Path $sourceDir 'Data'
$privateDir = Join-Path $sourceDir 'Private'
$publicDir  = Join-Path $sourceDir 'Public'
$launcher   = Join-Path $sourceDir 'Launcher'
$manifest   = Join-Path $sourceDir 'HorizonMaintenance.psd1'

if (-not $OutputPath) { $OutputPath = Join-Path $root 'Invoke-HorizonMaintenance.ps1' }

$steps    = 0
$warnings = [System.Collections.Generic.List[string]]::new()

function Write-Step {
    param([string]$Text)
    $script:steps++
    Write-Host ('[{0}] {1}' -f $script:steps, $Text) -ForegroundColor Cyan
}

function Write-Detail {
    param([string]$Text)
    Write-Host ('     {0}' -f $Text) -ForegroundColor DarkGray
}

function Add-BuildWarning {
    param([string]$Text)
    $script:warnings.Add($Text)
    Write-Host ('     WARN {0}' -f $Text) -ForegroundColor Yellow
}

function Stop-Build {
    param([string]$Text)
    Write-Host ''
    Write-Host ('BUILD FAILED: {0}' -f $Text) -ForegroundColor Red
    exit 1
}

Write-Host ''
Write-Host '  HorizonMaintenance - build' -ForegroundColor White
Write-Host ('  source {0}' -f $sourceDir) -ForegroundColor DarkGray
Write-Host ('  output {0}' -f $OutputPath) -ForegroundColor DarkGray
Write-Host ''

foreach ($required in $sourceDir, $dataDir, $privateDir, $publicDir, $launcher, $manifest) {
    if (-not (Test-Path -LiteralPath $required)) { Stop-Build "missing: $required" }
}

#region -------------------------------------------------- 1  version parity

Write-Step 'Version parity'

$manifestData = Import-PowerShellDataFile -LiteralPath $manifest
$manifestVersion = [string]$manifestData.ModuleVersion

$contextFile = Join-Path $privateDir 'IcContext.ps1'
$contextText = Get-Content -LiteralPath $contextFile -Raw
$versionMatch = [regex]::Match($contextText, "(?m)^\s*\`$script:ScriptVersion\s*=\s*'([^']+)'")
if (-not $versionMatch.Success) {
    Stop-Build "could not find `$script:ScriptVersion in $contextFile"
}
$sourceVersion = $versionMatch.Groups[1].Value

if ($sourceVersion -ne $manifestVersion) {
    Stop-Build ("version drift: IcContext.ps1 says {0}, the manifest says {1}. Set both." -f $sourceVersion, $manifestVersion)
}
Write-Detail "v$sourceVersion in both places"

#endregion

#region ------------------------------------------------- 2  import + verify

Write-Step 'Import the module (validates syntax, data files, menu and tasks)'

Remove-Module -Name HorizonMaintenance -Force -ErrorAction Ignore
try {
    Import-Module -Name $manifest -Force -ErrorAction Stop
} catch {
    Stop-Build "Import-Module failed: $($_.Exception.Message)"
}

$menu = Get-IcMenuDefinition
$taskNames = @($menu.TaskNames)
Write-Detail ("{0} menu item(s), {1} task(s): {2}" -f $menu.Items.Count, $taskNames.Count, ($taskNames -join ', '))

# Every function the sources define, private included. Taken from the AST
# rather than from the module's scope, so private helpers are visible here
# and the answer does not depend on provider scoping rules.
$sourceFiles = @(Get-ChildItem -LiteralPath $privateDir -Filter '*.ps1' -File) +
               @(Get-ChildItem -LiteralPath $publicDir  -Filter '*.ps1' -File)
$moduleFunctions = @(
    foreach ($file in $sourceFiles) {
        $t = $null; $e = $null
        $fileAst = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$t, [ref]$e)
        if ($e -and $e.Count -gt 0) {
            Stop-Build "$($file.Name) line $($e[0].Extent.StartLineNumber): $($e[0].Message)"
        }
        $fileAst.FindAll(
            { param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true) |
            ForEach-Object { $_.Name }
    }
)
Write-Detail "$($moduleFunctions.Count) function(s) defined across $($sourceFiles.Count) source file(s)"

foreach ($item in $menu.Items) {
    if ($moduleFunctions -notcontains $item.Command) {
        Stop-Build "menu item $($item.Key) points at '$($item.Command)', which is not defined."
    }
}
foreach ($name in $taskNames) {
    $cmd = $menu.Tasks[$name].Command
    if ($moduleFunctions -notcontains $cmd) {
        Stop-Build "task '$name' points at '$cmd', which is not defined."
    }
}
Write-Detail 'every menu item and task resolves to a real function'

#endregion

#region ----------------------------------------------------- 3  export list

Write-Step 'Manifest export list'

$publicFiles = @(Get-ChildItem -LiteralPath $publicDir -Filter '*.ps1' -File | Sort-Object Name)
if ($publicFiles.Count -eq 0) { Stop-Build "no .ps1 files in $publicDir" }

$exported = @($manifestData.FunctionsToExport)
$missing  = @($publicFiles.BaseName | Where-Object { $exported -notcontains $_ })
if ($missing.Count -gt 0) {
    Stop-Build ("Public\ commands not in FunctionsToExport: {0}" -f ($missing -join ', '))
}

$phantom = @($exported | Where-Object { $moduleFunctions -notcontains $_ })
if ($phantom.Count -gt 0) {
    Stop-Build ("FunctionsToExport names functions that do not exist: {0}" -f ($phantom -join ', '))
}

# A file in Public\ whose name is not the function it defines is a trap for
# the next person, so check that too.
foreach ($file in $publicFiles) {
    $text = Get-Content -LiteralPath $file.FullName -Raw
    if ($text -notmatch ("(?m)^function\s+" + [regex]::Escape($file.BaseName) + "\s*\{")) {
        Add-BuildWarning "$($file.Name) does not define a function called $($file.BaseName)"
    }
}
Write-Detail "$($exported.Count) exported, $($publicFiles.Count) command file(s) in Public\"

#endregion

#region ------------------------------------------------------ 4  data block

Write-Step 'Embed Data\*.psd1'

$dataFiles = @(Get-ChildItem -LiteralPath $dataDir -Filter '*.psd1' -File | Sort-Object Name)
if ($dataFiles.Count -eq 0) { Stop-Build "no .psd1 files in $dataDir" }

$dataBlock = [System.Text.StringBuilder]::new()
[void]$dataBlock.AppendLine('#region ========================= EMBEDDED DATA ===============================')
[void]$dataBlock.AppendLine()
[void]$dataBlock.AppendLine('# Verbatim copies of Source\Data\*.psd1. Initialize-IcData parses these with')
[void]$dataBlock.AppendLine('# the PowerShell parser and reads them back through HashtableAst.SafeGetValue(),')
[void]$dataBlock.AppendLine('# so they are data and nothing else - no Invoke-Expression, and safe under')
[void]$dataBlock.AppendLine('# ConstrainedLanguage. Edit the files in Source\Data and re-run build.ps1.')
[void]$dataBlock.AppendLine()
[void]$dataBlock.AppendLine('$script:IcEmbeddedData = @{')

foreach ($file in $dataFiles) {
    $text = Get-Content -LiteralPath $file.FullName -Raw
    if ([string]::IsNullOrWhiteSpace($text)) { Stop-Build "$($file.Name) is empty" }

    # A single-quoted here-string ends at a line whose first non-space
    # characters are '@ - so a data file containing one would truncate the
    # build silently. Refuse rather than produce a corrupt script.
    $bad = @(($text -split "\r?\n") | Where-Object { $_ -match "^\s*'@" })
    if ($bad.Count -gt 0) {
        Stop-Build "$($file.Name) contains a line starting with '@ - it cannot be embedded in a here-string."
    }

    $text = ($text -replace "\r?\n", "`r`n").TrimEnd("`r", "`n")

    [void]$dataBlock.AppendLine()
    [void]$dataBlock.AppendLine(('    {0} = @''' -f $file.BaseName))
    [void]$dataBlock.AppendLine($text)
    [void]$dataBlock.AppendLine("'@")
}

[void]$dataBlock.AppendLine('}')
[void]$dataBlock.AppendLine()
[void]$dataBlock.AppendLine('#endregion')

Write-Detail ("{0}: {1}" -f $dataFiles.Count, (($dataFiles.Name) -join ', '))

#endregion

#region --------------------------------------------------- 5  launcher head

Write-Step 'Generate the launcher parameter block'

$headerPath = Join-Path $launcher 'header.ps1'
$footerPath = Join-Path $launcher 'footer.ps1'
foreach ($p in $headerPath, $footerPath) {
    if (-not (Test-Path -LiteralPath $p)) { Stop-Build "missing: $p" }
}

$header = Get-Content -LiteralPath $headerPath -Raw

# [ValidateSet(...)], wrapped so the generated file stays readable.
$quoted = @($taskNames | ForEach-Object { "'$_'" })
$setLines = [System.Collections.Generic.List[string]]::new()
$current  = ''
foreach ($q in $quoted) {
    $candidate = if ($current) { "$current,$q" } else { $q }
    if ($candidate.Length -gt 64) {
        $setLines.Add($current)
        $current = $q
    } else {
        $current = $candidate
    }
}
if ($current) { $setLines.Add($current) }

# One value per line would be honest but long; one line per ~64 characters
# reads like the rest of the param block. The multi-line form opens the
# paren and indents by one step rather than aligning under it, because
# alignment-style continuation is what PSUseConsistentIndentation objects
# to - and generated code has no excuse for a finding.
if ($setLines.Count -eq 1) {
    $validate = '    [ValidateSet(' + $setLines[0] + ')]'
} else {
    $body = @($setLines | ForEach-Object { '        ' + $_ }) -join ",`r`n"
    $validate = "    [ValidateSet(`r`n$body`r`n    )]"
}

# Swap the marked line for the generated attribute. Done line-wise rather
# than with Regex.Replace so nothing in the replacement text is ever
# interpreted as a substitution pattern.
$headerLines = @($header -split "\r?\n")
$markerIndex = -1
for ($i = 0; $i -lt $headerLines.Count; $i++) {
    if ($headerLines[$i] -match 'BUILD:TASKSET') { $markerIndex = $i; break }
}
if ($markerIndex -lt 0) {
    Stop-Build 'header.ps1 has no "[ValidateSet(...)] # BUILD:TASKSET" line to replace.'
}
if ($headerLines[$markerIndex] -notmatch '^\s*\[ValidateSet\(') {
    Stop-Build 'the BUILD:TASKSET line in header.ps1 is not a [ValidateSet(...)] attribute.'
}
$headerLines[$markerIndex] = $validate
$header = $headerLines -join "`r`n"

# .PARAMETER Task help, one line per task.
$width = (($taskNames | ForEach-Object { $_.Length }) | Measure-Object -Maximum).Maximum
$taskHelp = @(
    foreach ($name in $taskNames) {
        '      {0}  {1}' -f $name.PadRight($width), $menu.Tasks[$name].Description
    }
) -join "`r`n"

foreach ($token in @('{{TASKHELP}}', '{{VERSION}}', '{{BUILDSTAMP}}')) {
    if ($header -notmatch [regex]::Escape($token)) {
        Add-BuildWarning "header.ps1 does not contain $token"
    }
}
$header = $header.Replace('{{TASKHELP}}', $taskHelp)
$header = $header.Replace('{{VERSION}}', $sourceVersion)
$header = $header.Replace('{{BUILDSTAMP}}', (Get-Date).ToString('yyyy-MM-dd HH:mm:ss'))

if ($header -match '\{\{[A-Z]+\}\}') {
    Stop-Build ("header.ps1 still has an unresolved token: {0}" -f $Matches[0])
}
Write-Detail ("ValidateSet has {0} value(s) on {1} line(s)" -f $taskNames.Count, $setLines.Count)

#endregion

#region ------------------------------------------------------ 6  concatenate

Write-Step 'Concatenate'

# IcContext and IcData run top-level code and must come first; the rest is
# alphabetical so a diff of two builds is readable.
$privateFirst = @('IcContext.ps1', 'IcData.ps1')
$privateFiles = @(
    foreach ($name in $privateFirst) {
        $p = Join-Path $privateDir $name
        if (-not (Test-Path -LiteralPath $p)) { Stop-Build "missing: $p" }
        Get-Item -LiteralPath $p
    }
    Get-ChildItem -LiteralPath $privateDir -Filter '*.ps1' -File |
        Where-Object { $privateFirst -notcontains $_.Name } |
        Sort-Object Name
)

$out = [System.Text.StringBuilder]::new()
[void]$out.AppendLine(($header -replace "\r?\n", "`r`n").TrimEnd("`r", "`n"))
[void]$out.AppendLine()
[void]$out.AppendLine($dataBlock.ToString().TrimEnd("`r", "`n"))
[void]$out.AppendLine()

$sectionOrder = @(
    @{ Title = 'PRIVATE'; Files = $privateFiles }
    @{ Title = 'PUBLIC';  Files = $publicFiles  }
)

foreach ($section in $sectionOrder) {
    foreach ($file in $section.Files) {
        $body = Get-Content -LiteralPath $file.FullName -Raw
        $body = ($body -replace "\r?\n", "`r`n").TrimEnd("`r", "`n")
        # A per-file marker so a stack trace in the field can be traced back
        # to a source file instead of a line number in a 3,000-line script.
        [void]$out.AppendLine(('#region ---- {0}\{1} ' -f $section.Title, $file.Name).PadRight(78, '-'))
        [void]$out.AppendLine()
        [void]$out.AppendLine($body)
        [void]$out.AppendLine()
        [void]$out.AppendLine('#endregion')
        [void]$out.AppendLine()
    }
}

$footer = Get-Content -LiteralPath $footerPath -Raw
[void]$out.AppendLine(($footer -replace "\r?\n", "`r`n").TrimEnd("`r", "`n"))

$generated = $out.ToString()

Write-Detail ("{0} private + {1} public file(s)" -f $privateFiles.Count, $publicFiles.Count)

#endregion

#region ------------------------------------------------- 7  parse and verify

Write-Step 'Parse the generated script'

$tokens = $null
$errors = $null
$null = [System.Management.Automation.Language.Parser]::ParseInput($generated, [ref]$tokens, [ref]$errors)
if ($errors -and $errors.Count -gt 0) {
    foreach ($e in $errors | Select-Object -First 10) {
        Write-Host ('     line {0}: {1}' -f $e.Extent.StartLineNumber, $e.Message) -ForegroundColor Red
    }
    # Keep the broken output for inspection, but not at the real path.
    $debugPath = "$OutputPath.failed"
    [System.IO.File]::WriteAllText($debugPath, $generated, [System.Text.UTF8Encoding]::new($true))
    Stop-Build "$($errors.Count) parse error(s). Broken output kept at $debugPath"
}

$ast = [System.Management.Automation.Language.Parser]::ParseInput($generated, [ref]$tokens, [ref]$errors)
$functions = @($ast.FindAll(
    { param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true))

$duplicates = @($functions.Name | Group-Object | Where-Object Count -gt 1)
if ($duplicates.Count -gt 0) {
    Stop-Build ("function defined more than once: {0}" -f (($duplicates.Name) -join ', '))
}

$lineCount = ($generated -split "\r?\n").Count
Write-Detail ("{0} function(s), {1} lines, {2:N0} bytes" -f $functions.Count, $lineCount, $generated.Length)

# UTF-8 WITH BOM and CRLF. The BOM is what makes the box-drawing-free but
# still non-ASCII-safe content render the same in every Windows host, and
# CRLF is what an operator opening this in Notepad expects.
$directory = Split-Path -Parent $OutputPath
if ($directory -and -not (Test-Path -LiteralPath $directory)) {
    $null = New-Item -ItemType Directory -Path $directory -Force
}
[System.IO.File]::WriteAllText($OutputPath, $generated, [System.Text.UTF8Encoding]::new($true))
Remove-Item -LiteralPath "$OutputPath.failed" -ErrorAction Ignore
Write-Detail "written: $OutputPath"

#endregion

#region ------------------------------------------------------- 8  analyzer

if ($SkipAnalyzer) {
    Write-Step 'PSScriptAnalyzer (skipped)'
} else {
    Write-Step 'PSScriptAnalyzer'
    if (-not (Get-Module -ListAvailable -Name PSScriptAnalyzer)) {
        Add-BuildWarning 'PSScriptAnalyzer is not installed: Install-Module PSScriptAnalyzer -Scope CurrentUser'
    } else {
        Import-Module PSScriptAnalyzer -ErrorAction Stop
        $settings = Join-Path $root 'PSScriptAnalyzerSettings.psd1'
        $analyzerArgs = @{ Path = $OutputPath; ErrorAction = 'Stop' }
        if (Test-Path -LiteralPath $settings) { $analyzerArgs['Settings'] = $settings }

        $findings = @(Invoke-ScriptAnalyzer @analyzerArgs)
        $bySeverity = $findings | Group-Object Severity | Sort-Object Name
        if ($findings.Count -eq 0) {
            Write-Detail 'clean'
        } else {
            Write-Detail (($bySeverity | ForEach-Object { '{0} {1}' -f $_.Count, $_.Name }) -join ', ')
            foreach ($f in $findings | Sort-Object Severity, Line | Select-Object -First 25) {
                Write-Host ('     {0,-8} line {1,-5} {2}' -f $f.Severity, $f.Line, $f.RuleName) -ForegroundColor DarkGray
                Write-Host ('              {0}' -f $f.Message) -ForegroundColor DarkGray
            }
            if ($findings.Count -gt 25) { Write-Detail "... and $($findings.Count - 25) more" }

            $fatal = @($findings | Where-Object {
                $_.Severity -eq 'Error' -or ($TreatAnalyzerWarningAsError -and $_.Severity -ne 'Information')
            })
            if ($fatal.Count -gt 0) { Stop-Build "$($fatal.Count) PSScriptAnalyzer finding(s) treated as fatal" }
        }
    }
}

#endregion

#region --------------------------------------------------------- 9  pester

if ($SkipTests) {
    Write-Step 'Pester (skipped)'
} else {
    Write-Step 'Pester'
    $testDir = Join-Path $root 'Tests'
    if (-not (Test-Path -LiteralPath $testDir)) {
        Add-BuildWarning "no Tests folder at $testDir"
    } elseif (-not (Get-Module -ListAvailable -Name Pester | Where-Object { $_.Version.Major -ge 5 })) {
        Add-BuildWarning 'Pester 5+ is not installed: Install-Module Pester -Scope CurrentUser -Force'
    } else {
        Import-Module Pester -MinimumVersion 5.0 -ErrorAction Stop
        $config = New-PesterConfiguration
        $config.Run.Path       = $testDir
        $config.Run.PassThru   = $true
        $config.Output.Verbosity = 'Normal'
        $config.Should.ErrorAction = 'Continue'

        $result = Invoke-Pester -Configuration $config
        Write-Detail ("{0} passed, {1} failed, {2} skipped" -f $result.PassedCount, $result.FailedCount, $result.SkippedCount)
        if ($result.FailedCount -gt 0) { Stop-Build "$($result.FailedCount) test(s) failed" }
    }
}

#endregion

#region ----------------------------------------------------- 10  smoke test

if ($SkipSmokeTest) {
    Write-Step 'Smoke test (skipped)'
} else {
    Write-Step 'Smoke test the generated file'

    $smokeRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('icbuild-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
    $null = New-Item -ItemType Directory -Path $smokeRoot -Force

    try {
        foreach ($task in 'PrereqCheck', 'LogMaintenance') {
            $logRoot = Join-Path $smokeRoot $task
            $stdout  = Join-Path $smokeRoot "$task.out"
            $stderr  = Join-Path $smokeRoot "$task.err"

            $proc = Start-Process -FilePath (Get-Process -Id $PID).Path `
                                  -ArgumentList @(
                                        '-NoLogo', '-NoProfile', '-NonInteractive',
                                        '-File', $OutputPath,
                                        '-Task', $task,
                                        '-DryRun',
                                        '-NoBanner',
                                        '-LogRoot', $logRoot
                                    ) `
                                  -Wait -PassThru -NoNewWindow `
                                  -RedirectStandardOutput $stdout `
                                  -RedirectStandardError $stderr

            $errText = if (Test-Path -LiteralPath $stderr) { (Get-Content -LiteralPath $stderr -Raw) } else { '' }

            # Exit 1 is expected here: a build machine is not a Connection
            # Server, so the prerequisite check legitimately logs errors.
            # Exit 2 (no log tree) or a crash is not.
            if ($proc.ExitCode -gt 1) {
                if ($errText) { Write-Host $errText -ForegroundColor Red }
                Stop-Build "-Task $task exited $($proc.ExitCode)"
            }
            if ($errText -match '(?m)^\s*(Unable to find type|The term .* is not recognized|You cannot call a method on a null)') {
                Write-Host $errText -ForegroundColor Red
                Stop-Build "-Task $task wrote a runtime error to stderr"
            }

            $sessionLogs = @(Get-ChildItem -LiteralPath (Join-Path $logRoot 'Sessions') -Filter '*.log' -File -ErrorAction Ignore)
            if ($sessionLogs.Count -eq 0) {
                Stop-Build "-Task $task produced no session log under $logRoot"
            }
            Write-Detail ("-Task {0}: exit {1}, session log {2:N0} bytes" -f $task, $proc.ExitCode, $sessionLogs[0].Length)
        }
    } finally {
        Remove-Item -LiteralPath $smokeRoot -Recurse -Force -ErrorAction Ignore
    }
}

#endregion

Write-Host ''
if ($warnings.Count -gt 0) {
    Write-Host ('  BUILD OK with {0} warning(s):' -f $warnings.Count) -ForegroundColor Yellow
    foreach ($w in $warnings) { Write-Host "    - $w" -ForegroundColor Yellow }
} else {
    Write-Host '  BUILD OK' -ForegroundColor Green
}
Write-Host ('  v{0}  {1} function(s)  ->  {2}' -f $sourceVersion, $functions.Count, $OutputPath) -ForegroundColor Green
Write-Host ''
exit 0
