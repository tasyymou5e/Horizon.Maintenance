#
# PSScriptAnalyzer settings for the HorizonMaintenance toolkit.
#
# Every exclusion below is a deliberate decision with a reason, not a way to
# get a green build. If you add one, say why.
#
@{
    Severity = @('Error', 'Warning', 'Information')

    ExcludeRules = @(
        # This is an interactive console tool. The menu, the banner, the
        # settings screen and the coloured status lines are the product, and
        # they must go to the console regardless of stream redirection.
        # Write-IcLog owns everything that belongs in a log file.
        'PSAvoidUsingWriteHost'

        # Parameters are read inside nested scriptblocks (Where-Object,
        # ForEach-Object) and inside splatted hashtables, which the rule
        # cannot see. It reports false positives across most of this tree.
        'PSReviewUnusedParameter'

        # The toolkit does its own destructive-action gating: a typed
        # confirmation phrase (Confirm-IcDestructive) plus a dry-run mode
        # that is honoured by every caller. Layering -WhatIf/-Confirm on top
        # would give operators two different prompts for the same action and
        # a -Force that bypasses the typed phrase.
        'PSUseShouldProcessForStateChangingFunctions'

        # Some commands legitimately act on collections and read better in
        # the plural (Update-IcToolInventory, Get-IcHorizonServices).
        'PSUseSingularNouns'
    )

    Rules = @{
        PSPlaceOpenBrace = @{
            Enable             = $true
            OnSameLine         = $true
            NewLineAfter       = $true
            IgnoreOneLineBlock = $true
        }

        PSUseConsistentIndentation = @{
            Enable          = $true
            Kind            = 'space'
            IndentationSize = 4
        }

        PSAvoidUsingCmdletAliases = @{
            Enable    = $true
            # None. Aliases are not used in this tree; this is here so the
            # rule is explicit rather than relying on the default.
            Whitelist = @()
        }
    }
}
