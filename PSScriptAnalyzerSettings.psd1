@{
    # Errors and warnings must be zero. Rules are suppressed only in code, next to the
    # construct, with a written justification.
    Severity     = @('Error', 'Warning')
    IncludeDefaultRules = $true
    Rules        = @{
        PSUseCompatibleSyntax = @{
            Enable         = $true
            TargetVersions = @('7.2')
        }
    }
}
