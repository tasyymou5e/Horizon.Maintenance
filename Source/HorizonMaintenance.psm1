#Requires -Version 7.0

<#
  HorizonMaintenance - module loader.

  Dot-sources Private\ then Public\ so every function lands in one module
  scope. That is what makes $script:Ctx, $script:IcPatterns and the rest
  shared state across files without threading a context object through
  sixty signatures: inside a dot-sourced file, $script: IS the module scope.

  The generated single-file script (build.ps1) concatenates the same files
  in the same order, so behaviour is identical either way.
#>

$ErrorActionPreference = 'Stop'

# The Horizon java-based utilities write banners and progress to stderr. In
# PowerShell 7.3+ that would otherwise be promoted to a terminating error.
$PSNativeCommandUseErrorActionPreference = $false

# Load order inside Private\ is not significant for function definitions,
# but IcContext.ps1 and IcData.ps1 also run top-level code, so they go
# first and the rest follow alphabetically for predictability.
$privateFirst = @('IcContext.ps1', 'IcData.ps1')

$privateDir = Join-Path $PSScriptRoot 'Private'
$publicDir  = Join-Path $PSScriptRoot 'Public'

$privateFiles = @(
    foreach ($name in $privateFirst) {
        $p = Join-Path $privateDir $name
        if (-not (Test-Path -LiteralPath $p)) { throw "Missing required source file: $p" }
        Get-Item -LiteralPath $p
    }
    Get-ChildItem -LiteralPath $privateDir -Filter '*.ps1' -File |
        Where-Object { $privateFirst -notcontains $_.Name } |
        Sort-Object Name
)

$publicFiles = @(Get-ChildItem -LiteralPath $publicDir -Filter '*.ps1' -File | Sort-Object Name)

foreach ($file in @($privateFiles) + @($publicFiles)) {
    try {
        . $file.FullName
    } catch {
        throw "Failed to load $($file.Name): $($_.Exception.Message)"
    }
}

# Fail at import time if a data file is broken, rather than mid-session.
Initialize-IcData
$null = Get-IcMenuDefinition

# A context always exists so a command called directly after Import-Module
# reports a missing log root instead of a null-property error.
$null = Initialize-IcContext -ScriptRoot (Get-Location).Path

# One command per file in Public\, plus the read-only accessors that make
# the module scriptable and testable from outside.
$exported = @($publicFiles | ForEach-Object { $_.BaseName }) + @(
    'Get-IcContext'
    'New-IcContext'
    'Initialize-IcContext'
    'Get-IcData'
    'Get-IcPattern'
    'Get-IcMenuDefinition'
    'Initialize-IcData'
    'Write-IcLog'
    'Write-IcResult'
)

Export-ModuleMember -Function $exported
