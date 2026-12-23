@{
  ExcludeRules = @(
    'PSAvoidUsingWriteHost'                        # The script is a screen, not a pipeline
    'PSAvoidUsingPositionalParameters'             # Short calls to its own functions
    'PSReviewUnusedParameter'                      # False positives: used inside functions and script blocks
    'PSUseShouldProcessForStateChangingFunctions'  # False positive: Stop-Audit only exits
    'PSUseSingularNouns'
  )
  Rules = @{
    # The script has to run on both
    PSUseCompatibleSyntax = @{ Enable = $true; TargetVersions = @('5.1', '7.0') }
  }
}
