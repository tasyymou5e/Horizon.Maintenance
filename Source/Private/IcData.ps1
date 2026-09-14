<#
  Loading for Source\Data\*.psd1.

  Two hosting modes, one code path:

    module    the .psd1 files sit on disk next to the module and are read
              with Import-PowerShellDataFile.
    single    build.ps1 has embedded each file's text in $script:IcEmbeddedData
              and it is parsed from memory.

  Neither mode uses Invoke-Expression or dot-sourcing. The embedded text is
  parsed with the PowerShell parser and read back through
  HashtableAst.SafeGetValue(), which only yields literals - so a data file
  cannot execute anything, and this still works under ConstrainedLanguage.

  Initialize-IcData also rebuilds the three module-scope variables the rest
  of the toolkit reads directly ($script:DefaultConfig, $script:KnownTools,
  $script:ToolHelpArgs). Those names predate the data files; keeping them
  means no function body had to change when the data moved out. It also
  builds $script:ToolNoHelp, the tools marked NoHelp in tools.psd1.
#>

# Set by build.ps1 in the single-file build; $null when running as a module.
if (-not (Get-Variable -Name IcEmbeddedData -Scope Script -ErrorAction Ignore)) {
    $script:IcEmbeddedData = $null
}
$script:IcData = $null

function ConvertFrom-IcDataText {
    <#
      Parse PowerShell data-file text into a Hashtable without executing it.
      Used for the embedded copies in the single-file build; the on-disk
      path uses Import-PowerShellDataFile, which does the same thing.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowEmptyString()][string]$Text,
        [string]$Source = '<inline>'
    )

    if ([string]::IsNullOrWhiteSpace($Text)) {
        throw "Data block '$Source' is empty."
    }

    $tokens = $null
    $errors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseInput($Text, [ref]$tokens, [ref]$errors)

    if ($errors -and $errors.Count -gt 0) {
        $first = $errors[0]
        throw "Data block '$Source' does not parse: $($first.Message) (line $($first.Extent.StartLineNumber))"
    }

    # The outermost hashtable literal is the data file's root. Find() walks
    # depth-first, so the first HashtableAst returned is that one.
    $table = $ast.Find(
        { param($node) $node -is [System.Management.Automation.Language.HashtableAst] },
        $false)

    if (-not $table) {
        throw "Data block '$Source' contains no hashtable."
    }

    try {
        return [hashtable]$table.SafeGetValue()
    } catch {
        throw "Data block '$Source' is not pure data: $($_.Exception.Message)"
    }
}

function Initialize-IcData {
    <#
      Load every data file once, then publish the derived views. Idempotent;
      -Force re-reads from disk, which is what the Settings menu wants after
      someone hand-edits a .psd1.
    #>
    [CmdletBinding()]
    param([switch]$Force)

    if ($script:IcData -and -not $Force) { return }

    $loaded = @{}

    if ($script:IcEmbeddedData) {
        foreach ($name in $script:IcEmbeddedData.Keys) {
            $loaded[$name] = ConvertFrom-IcDataText -Text $script:IcEmbeddedData[$name] -Source "embedded:$name"
        }
    } else {
        $dataDir = Join-Path (Split-Path -Parent $PSScriptRoot) 'Data'
        if (-not (Test-Path -LiteralPath $dataDir)) {
            throw "Data folder not found: $dataDir"
        }
        foreach ($file in (Get-ChildItem -LiteralPath $dataDir -Filter '*.psd1' -File | Sort-Object Name)) {
            try {
                $loaded[$file.BaseName] = Import-PowerShellDataFile -LiteralPath $file.FullName -ErrorAction Stop
            } catch {
                throw "Cannot read data file $($file.Name): $($_.Exception.Message)"
            }
        }
    }

    foreach ($required in 'defaults', 'menu', 'patterns', 'tools') {
        if (-not $loaded.ContainsKey($required)) {
            throw "Data set '$required' is missing. Expected $required.psd1."
        }
    }

    $script:IcData = $loaded

    # ---- defaults.psd1 -> the ordered config template ---------------------
    $defaults = [ordered]@{}
    foreach ($entry in @($loaded['defaults'].Settings)) {
        $defaults[[string]$entry.Name] = $entry.Value
    }
    if ($defaults.Count -eq 0) { throw 'defaults.psd1 declared no settings.' }
    $script:DefaultConfig = $defaults

    # ---- tools.psd1 -> the inventory list and the help-argument map -------
    $script:KnownTools = @(
        foreach ($entry in @($loaded['tools'].Tools)) {
            @{ Name = [string]$entry.Name; Purpose = [string]$entry.Purpose }
        }
    )
    if ($script:KnownTools.Count -eq 0) { throw 'tools.psd1 declared no tools.' }

    $helpArgs = @{}
    $noHelp = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($entry in @($loaded['tools'].Tools)) {
        $helpArgs[[string]$entry.Name] = @($entry.HelpArgs)
        if ($entry.NoHelp -eq $true) { [void]$noHelp.Add([string]$entry.Name) }
    }
    $script:ToolHelpArgs = $helpArgs
    $script:ToolNoHelp = $noHelp

    # ---- patterns.psd1 ----------------------------------------------------
    $script:IcPatterns = $loaded['patterns']

    # ---- menu.psd1 --------------------------------------------------------
    $script:IcMenuData = $loaded['menu']
    $script:IcMenuDefinition = $null   # rebuilt lazily by Get-IcMenuDefinition
}

function Get-IcData {
    <#
      Raw access to one data set, for tests and for the Settings screen.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('defaults', 'menu', 'patterns', 'tools')]
        [string]$Name
    )
    Initialize-IcData
    return $script:IcData[$Name]
}

function Get-IcPattern {
    <#
      One named regex (or the API version list) from patterns.psd1.
      Throws on a typo rather than silently returning $null and matching
      everything - a silent empty pattern is how you delete the wrong VM.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)

    Initialize-IcData
    if (-not $script:IcPatterns.ContainsKey($Name)) {
        throw "No pattern named '$Name' in patterns.psd1."
    }
    return $script:IcPatterns[$Name]
}

function Get-IcTaskNameCompletion {
    <#
      Tab completion for -Task. Separate function rather than an inline
      scriptblock so the attribute stays one readable line, and so this can
      be tested directly.
    #>
    [OutputType([string[]])]
    [CmdletBinding()]
    param(
        [string]$CommandName,
        [string]$ParameterName,
        [string]$WordToComplete,
        $CommandAst,
        $FakeBoundParameters
    )

    try {
        $names = (Get-IcMenuDefinition).TaskNames
        return [string[]]@($names | Where-Object { $_ -like "$WordToComplete*" })
    } catch {
        # Completion must never throw into the operator's prompt.
        Write-Debug "Task completion unavailable: $($_.Exception.Message)"
        return [string[]]@()
    }
}

function Get-IcMenuDefinition {
    <#
      menu.psd1, flattened and validated:

        Sections Title + normalized Items, in display order
        Items    every item across every section, in display order
        Keys     Key (upper-cased) -> item
        Tasks    Name -> @{ Name; Command; Description }
        TaskNames  in ValidateSet order, 'Menu' first

      Duplicate keys and duplicate task names are hard errors: a shadowed
      menu key is the kind of defect that only shows up when an operator
      picks the item that never runs.
    #>
    [OutputType([hashtable])]
    [CmdletBinding()]
    param([switch]$Force)

    Initialize-IcData
    if ($script:IcMenuDefinition -and -not $Force) { return $script:IcMenuDefinition }

    $data   = $script:IcMenuData
    $groups = @($data.Groups)
    if ($groups.Count -eq 0) { throw 'menu.psd1 declared no groups.' }

    $items    = [System.Collections.Generic.List[hashtable]]::new()
    $sections = [System.Collections.Generic.List[hashtable]]::new()
    $keys     = [ordered]@{}

    foreach ($group in $groups) {
        $sectionItems = [System.Collections.Generic.List[hashtable]]::new()
        foreach ($raw in @($group.Items)) {
            $item = @{
                Key         = [string]$raw.Key
                Text        = [string]$raw.Text
                Note        = if ($raw.ContainsKey('Note'))        { [string]$raw.Note }      else { '' }
                NoteToken   = if ($raw.ContainsKey('NoteToken'))   { [string]$raw.NoteToken } else { '' }
                Command     = [string]$raw.Command
                Arguments   = if ($raw.ContainsKey('Arguments'))   { [hashtable]$raw.Arguments } else { @{} }
                Destructive = [bool]$raw.Destructive
                Pause       = [bool]$raw.Pause
                Task        = if ($raw.ContainsKey('Task'))        { [string]$raw.Task }      else { '' }
                Group       = [string]$group.Title
            }

            if (-not $item.Key)     { throw "menu.psd1: an item in '$($group.Title)' has no Key." }
            if (-not $item.Command) { throw "menu.psd1: item '$($item.Key)' has no Command." }

            $upper = $item.Key.ToUpperInvariant()
            if ($keys.Contains($upper)) {
                throw "menu.psd1: key '$($item.Key)' is used twice ('$($keys[$upper].Text)' and '$($item.Text)')."
            }
            $keys[$upper] = $item
            $items.Add($item)
            $sectionItems.Add($item)
        }
        $sections.Add(@{ Title = [string]$group.Title; Items = $sectionItems.ToArray() })
    }

    $quitKey = if ($data.QuitKey) { ([string]$data.QuitKey).ToUpperInvariant() } else { 'Q' }
    if ($keys.Contains($quitKey)) {
        throw "menu.psd1: QuitKey '$quitKey' collides with a menu item."
    }

    # Align the Note column against the widest label that actually has a
    # note, not against the widest label overall - otherwise one long
    # unannotated line pushes every annotation off to the right.
    $annotated = @($items | Where-Object { $_.Note })
    $noteColumn = if ($annotated.Count -gt 0) {
        (($annotated | ForEach-Object { $_.Text.Length }) | Measure-Object -Maximum).Maximum + 1
    } else { 0 }

    # ---- tasks: 'Menu' first, then menu items in display order, then any
    #      task that has no menu item.
    $tasks     = [ordered]@{}
    $explicit  = @($data.Tasks)

    $addTask = {
        param($name, $command, $description)
        $name = [string]$name
        if (-not $name) { return }
        if ($tasks.Contains($name)) {
            throw "menu.psd1: task '$name' is declared twice."
        }
        $tasks[$name] = @{
            Name        = $name
            Command     = [string]$command
            Description = [string]$description
        }
    }

    $menuTask = $explicit | Where-Object { [string]$_.Name -eq 'Menu' } | Select-Object -First 1
    if (-not $menuTask) { throw "menu.psd1: no task named 'Menu'." }
    & $addTask 'Menu' $menuTask.Command $menuTask.Description

    foreach ($item in $items) {
        if ($item.Task) { & $addTask $item.Task $item.Command "Menu item $($item.Key): $($item.Text)" }
    }
    foreach ($entry in $explicit) {
        if ([string]$entry.Name -eq 'Menu') { continue }
        & $addTask $entry.Name $entry.Command $entry.Description
    }

    $script:IcMenuDefinition = @{
        Title      = [string]$data.Title
        Subtitle   = [string]$data.Subtitle
        QuitKey    = $quitKey
        QuitText   = if ($data.QuitText) { [string]$data.QuitText } else { 'Quit' }
        Sections   = $sections.ToArray()
        Items      = $items.ToArray()
        Keys       = $keys
        NoteColumn = [int]$noteColumn
        Tasks      = $tasks
        TaskNames  = @($tasks.Keys)
    }
    return $script:IcMenuDefinition
}
