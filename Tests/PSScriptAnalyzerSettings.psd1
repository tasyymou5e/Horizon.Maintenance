#
# PSScriptAnalyzer settings for the Pester suite.
#
# Same rules as the toolkit itself, minus four that do not apply to test code.
# Test files are not shipped to a Connection Server, but they are read by the
# next person, so they are held to the same formatting standard - the
# exclusions below are about Pester's execution model, not about tidiness.
#
# Run it with:
#   Invoke-ScriptAnalyzer -Path .\Tests -Recurse -Settings .\Tests\PSScriptAnalyzerSettings.psd1
#
@{
    Severity = @('Error', 'Warning', 'Information')

    ExcludeRules = @(
        # Inherited from the toolkit settings, for the same reasons.
        'PSAvoidUsingWriteHost'
        'PSReviewUnusedParameter'
        'PSUseShouldProcessForStateChangingFunctions'
        'PSUseSingularNouns'

        # $global:IcTest and the global: helper functions are deliberate, and
        # _Common.ps1 says why: Pester 5 runs InModuleScope blocks in the
        # MODULE's session state, where a test file's own variables and
        # functions do not exist. Global is the one scope both sides can see,
        # and most of this suite has to reach module-private commands.
        'PSAvoidGlobalVars'

        # Variables assigned in BeforeAll/BeforeEach and read in It blocks
        # look unused to the analyzer, because Pester moves those blocks into
        # different scopes at run time.
        'PSUseDeclaredVarsMoreThanAssignments'

        # Two tests build a [pscredential] from a plain string. The value is
        # a throwaway literal that is only ever handed to a mocked
        # Invoke-RestMethod, and the point of those tests is to prove the
        # password and the bearer token never reach a log file. There is no
        # way to construct the input without this call.
        'PSAvoidUsingConvertToSecureStringWithPlainText'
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
            Whitelist = @()
        }
    }
}
