# Contributing

Contributions are welcome. Please keep changes focused and tested.

## Ground rules

- PowerShell 7.2+, `Set-StrictMode -Version Latest`, comment-based help on every function and script.
- Anything that changes state supports `-WhatIf` (`SupportsShouldProcess`); bulk or destructive
  operations default to preview and need an explicit switch such as `-Apply`.
- No `Write-Host` for data, no plaintext credentials, no real tenant names, IDs, user names or
  paths in code, tests, docs or examples. Use `contoso.com`-style fictional values.
- Export, audit and repair must keep computing identical local paths. Change the path rules in
  `src/SPOExport/Private/Path.ps1` only, and add tests.

## Checks

Run before opening a pull request (no network or tenant needed):

```powershell
Invoke-ScriptAnalyzer -Path . -Recurse -Settings ./PSScriptAnalyzerSettings.psd1   # must be empty
Invoke-Pester -Path ./tests -Output Detailed                                       # must pass
```

New PnP cmdlets used by the module need a stub in `tests/Stubs/PnP.Stubs.ps1` and mocks in the tests.
