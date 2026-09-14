<#
  Everything that draws on the console: the cleanup crib sheet, the banner,
  the data-driven main menu and the end-of-session summary.
#>

function Show-IcCleanupGuidance {
    Write-Host ''
    Write-Host '    Instant-clone internal objects and what they are' -ForegroundColor White
    Write-Host '    ------------------------------------------------' -ForegroundColor DarkGray
    Write-Host '      cp-template-*   internal template VM used to fork clones' -ForegroundColor Gray
    Write-Host '      cp-replica-*    replica of the golden image snapshot' -ForegroundColor Gray
    Write-Host '      cp-parent-*     running parent VM the clones fork from' -ForegroundColor Gray
    Write-Host '      cp-im-*         internal image-management objects' -ForegroundColor Gray
    Write-Host ''
    Write-Host '    They live in the ClonePrep internal VM folders and are protected against' -ForegroundColor Gray
    Write-Host '    deletion, which is why vCenter refuses to remove them. They only become' -ForegroundColor Gray
    Write-Host '    orphans when Horizon loses its database reference to them (failed pool' -ForegroundColor Gray
    Write-Host '    delete, vCenter restore, interrupted image push).' -ForegroundColor Gray
    Write-Host ''
    Write-Host '    iccleanup command grammar (Omnissa Instant-Clone Maintenance Utilities guide)' -ForegroundColor White
    Write-Host '    -----------------------------------------------------------------------------' -ForegroundColor DarkGray
    Write-Host '      Top level:   list | unprotect | delete | exit' -ForegroundColor Gray
    Write-Host '        list                  internal VM groups, each with an index number' -ForegroundColor Gray
    Write-Host '        list -all             list ALL internal VM groups' -ForegroundColor Gray
    Write-Host '        list -D | --detect    ONLY groups with a missing priming tag or snapshot' -ForegroundColor Green
    Write-Host '                              - this is the orphan shortlist, start here' -ForegroundColor Green
    Write-Host ''
    Write-Host '      After list, the prompt accepts (unprotect/delete/output/back):' -ForegroundColor Gray
    Write-Host '        unprotect -I <n>      unprotect that group   (-I = --index in this context)' -ForegroundColor Gray
    Write-Host '        delete    -I <n>      unprotect and delete that group' -ForegroundColor Gray
    Write-Host '        delete    -all        every listed group' -ForegroundColor Gray
    Write-Host '        output -F <file>      write the group listing to a disk file' -ForegroundColor Gray
    Write-Host '        back                  return to the top-level menu' -ForegroundColor Gray
    Write-Host ''
    Write-Host '      CAUTION: -I means --index ONLY inside the post-list context. At the top' -ForegroundColor Yellow
    Write-Host '      level, unprotect/delete read -I as --includeFolders, and filter instead on' -ForegroundColor Yellow
    Write-Host '      -N/--name, -T/--vmType (template|replica|parent), -H/--host,' -ForegroundColor Yellow
    Write-Host '      -D/--datastore, -A/--adDomain, -all. Always run list first.' -ForegroundColor Yellow
    Write-Host ''
    Write-Host '      The index is the position of the internal template VM in the listing,' -ForegroundColor Gray
    Write-Host '      counted from the top. Cross-check it in vCenter before deleting.' -ForegroundColor Gray
    Write-Host ''
    Write-Host '    Order of operations that avoids self-inflicted damage:' -ForegroundColor White
    Write-Host '      1. Back up ADAM (menu item 2) and snapshot / back up vCenter first.' -ForegroundColor Gray
    Write-Host '      2. Make sure the pool that owned the objects really is gone from Horizon.' -ForegroundColor Gray
    Write-Host '      3. list --detect, and identify the index of the group you mean to remove.' -ForegroundColor Gray
    Write-Host '      4. Delete that index only. Never use -all on a production pod that still' -ForegroundColor Gray
    Write-Host '         has live pools - it will take working objects with it.' -ForegroundColor Gray
    Write-Host '      5. There is no supported way to re-protect a VM after unprotecting it.' -ForegroundColor Gray
    Write-Host ''
}

function Show-IcSessionSummary {
    [CmdletBinding()] param()

    $results = @($script:Ctx.Results)
    Write-Host ''
    Write-Host ('  ' + ('=' * 74)) -ForegroundColor Cyan
    Write-Host '  Session summary' -ForegroundColor Cyan
    Write-Host ('  ' + ('=' * 74)) -ForegroundColor Cyan

    if ($results.Count -gt 0) {
        foreach ($g in ($results | Group-Object Status | Sort-Object Name)) {
            $color = switch ($g.Name) {
                'Pass'    { 'Green'  }
                'Changed' { 'Cyan'   }
                'Warn'    { 'Yellow' }
                'Fail'    { 'Red'    }
                'DryRun'  { 'Magenta'}
                default   { 'Gray'   }
            }
            Write-Host ('    {0,-9} {1,5}' -f $g.Name, $g.Count) -ForegroundColor $color
        }

        $bad = @($results | Where-Object { $_.Status -in 'Fail','Warn' })
        if ($bad.Count -gt 0) {
            Write-Host ''
            Write-Host '    Needs attention' -ForegroundColor Yellow
            foreach ($b in ($bad | Select-Object -First 20)) {
                Write-Host ('      {0,-7} {1,-40} {2}' -f $b.Status, $b.Item, $b.Detail) -ForegroundColor Yellow
            }
            if ($bad.Count -gt 20) { Write-Host "      ... and $($bad.Count - 20) more in the results log" -ForegroundColor Yellow }
        }
    } else {
        Write-Host '    No results recorded this session.' -ForegroundColor DarkGray
    }

    Write-Host ''
    Write-Host ('    Errors logged   : {0}' -f $script:Ctx.ErrorCount) -ForegroundColor $(if ($script:Ctx.ErrorCount) { 'Red' } else { 'Green' })
    Write-Host ('    Warnings logged : {0}' -f $script:Ctx.WarnCount)  -ForegroundColor $(if ($script:Ctx.WarnCount)  { 'Yellow' } else { 'Green' })
    Write-Host ('    Elapsed         : {0:hh\:mm\:ss}' -f ((Get-Date) - $script:Ctx.StartTime))
    Write-Host ''
    Write-Host '    Logs' -ForegroundColor White
    Write-Host ('      session : {0}' -f $script:Ctx.SessionLog) -ForegroundColor Gray
    Write-Host ('      results : {0}' -f $script:Ctx.ResultLog)  -ForegroundColor Gray
    Write-Host ('      errors  : {0}' -f $script:Ctx.ErrorLog)   -ForegroundColor Gray
    Write-Host ('      process : {0}' -f $script:Ctx.Dirs.Process) -ForegroundColor Gray
    Write-Host ('  ' + ('=' * 74)) -ForegroundColor Cyan
}

function Export-IcResults {
    [CmdletBinding()] param()
    $results = @($script:Ctx.Results)
    if ($results.Count -eq 0) { return }
    try {
        $json = Join-Path $script:Ctx.Dirs.Results ('results_{0}_{1}.json' -f $script:Ctx.Stamp, $env:COMPUTERNAME)
        $csv  = Join-Path $script:Ctx.Dirs.Results ('results_{0}_{1}.csv'  -f $script:Ctx.Stamp, $env:COMPUTERNAME)
        $results | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $json -Encoding utf8
        $results | Export-Csv -LiteralPath $csv -NoTypeInformation -Encoding utf8
        Write-IcLog "Results exported: $json" -Level DEBUG
        Write-IcLog "Results exported: $csv"  -Level DEBUG
    } catch {
        Write-IcLog "Could not export results: $($_.Exception.Message)" -Level WARN
    }
}

function Show-IcBanner {
    <#
      Title block. -Quiet is how the launcher's -NoBanner reaches here; the
      original read $NoBanner out of the caller's scope, which only worked
      because everything lived in one file.
    #>
    [CmdletBinding()]
    param([switch]$Quiet)

    if ($Quiet) { return }
    $menu = Get-IcMenuDefinition
    $rule = '  ' + ('=' * 62)

    Write-Host ''
    Write-Host $rule -ForegroundColor Cyan
    Write-Host ('   {0}' -f $menu.Title)    -ForegroundColor Cyan
    Write-Host ('   {0}' -f $menu.Subtitle) -ForegroundColor DarkCyan
    Write-Host ('   v{0}' -f $script:ScriptVersion) -ForegroundColor DarkCyan
    Write-Host $rule -ForegroundColor Cyan
}

function Resolve-IcMenuNote {
    <#
      Fill a menu item's {0} token. Only the tokens named here are
      substituted; an unknown token is left alone rather than rendering an
      empty pair of brackets that looks like a bug in the utility itself.
    #>
    [OutputType([string])]
    [CmdletBinding()]
    param([Parameter(Mandatory)][hashtable]$Item)

    if (-not $Item.Note)      { return '' }
    if (-not $Item.NoteToken) { return $Item.Note }

    switch ($Item.NoteToken) {
        'DbChkTool' {
            $tool = Get-IcDbChkTool
            return ($Item.Note -f ($tool ?? 'NOT FOUND'))
        }
        default { return $Item.Note }
    }
}

function Show-IcMenu {
    <#
      Render menu.psd1. The Note column is aligned by measurement, so
      re-wording an item cannot leave the annotations ragged.
    #>
    [CmdletBinding()] param()

    $menu = Get-IcMenuDefinition
    $ctx  = Get-IcContext

    Write-Host ''
    Write-Host ('  Host {0}   Tools {1}' -f $env:COMPUTERNAME, ($ctx.ToolsPath ?? 'NOT FOUND')) -ForegroundColor DarkGray
    Write-Host ('  Logs {0}' -f $ctx.LogRoot) -ForegroundColor DarkGray
    if ($ctx.DryRun) {
        Write-Host '  DRY-RUN MODE: destructive actions are logged and skipped' -ForegroundColor Magenta
    }

    foreach ($section in $menu.Sections) {
        Write-Host ''
        Write-Host ('   {0}' -f $section.Title) -ForegroundColor White

        foreach ($item in $section.Items) {
            $note = Resolve-IcMenuNote -Item $item
            $line = if ($note) {
                '{0,6}  {1}{2}' -f $item.Key, $item.Text.PadRight($menu.NoteColumn), $note
            } else {
                '{0,6}  {1}' -f $item.Key, $item.Text
            }

            if ($item.Destructive) {
                Write-Host $line -ForegroundColor Yellow
            } else {
                Write-Host $line
            }
        }
    }

    Write-Host ''
    Write-Host ('{0,6}  {1}' -f $menu.QuitKey, $menu.QuitText) -ForegroundColor White
    Write-Host ''
}

function Start-IcMenuLoop {
    <#
      Read a key, run the matching command, repeat. Dispatch comes straight
      from menu.psd1: there is no second switch statement to fall out of
      step with the displayed list.
    #>
    [CmdletBinding()] param()

    $menu = Get-IcMenuDefinition

    while ($true) {
        Show-IcMenu
        $choice = (Read-IcLine -Prompt 'Selection' -Default $menu.QuitKey).Trim().ToUpperInvariant()

        if ($choice -eq $menu.QuitKey) { return }

        if (-not $menu.Keys.Contains($choice)) {
            Write-IcLog "Not a valid selection: '$choice'" -Level WARN
            continue
        }

        $item = $menu.Keys[$choice]

        if (-not (Get-Command -Name $item.Command -CommandType Function -ErrorAction Ignore)) {
            Write-IcLog "Menu item $($item.Key) points at '$($item.Command)', which does not exist in this build." -Level ERROR
            continue
        }

        $splat = if ($item.Arguments) { $item.Arguments } else { @{} }
        & $item.Command @splat

        if ($item.Pause) { Wait-IcKey }
    }
}
