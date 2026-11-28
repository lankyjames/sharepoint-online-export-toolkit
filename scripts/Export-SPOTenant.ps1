#Requires -Version 7.2
#Requires -Modules PnP.PowerShell
<#
.SYNOPSIS
    Exports SharePoint Online document libraries to local disk (resumable).
.DESCRIPTION
    Entry script for Invoke-SPOExport. Reads settings from a configuration file
    (see config/export.example.psd1); parameters given here override the file.
    Safe to re-run: existing files with matching sizes and completed libraries are
    skipped. Use -WhatIf for a plan without downloading anything.
.PARAMETER ConfigPath
    Configuration file (.psd1).
.PARAMETER CertificatePassword
    PFX password when the configuration uses a certificate file. Prompted if needed.
.PARAMETER SiteUrl
    Override the configured site collection URLs.
.PARAMETER OnlyWebUrl
    Process only this web (site or subsite) URL.
.PARAMETER OnlyLibraryTitle
    Process only libraries with this title.
.PARAMETER ReprocessCompletedLibraries
    Re-check libraries that earlier runs completed.
.PARAMETER RedownloadSizeMismatch
    Re-download files whose local size differs from SharePoint.
.EXAMPLE
    ./scripts/Export-SPOTenant.ps1 -ConfigPath ./config/export.psd1 -WhatIf
.EXAMPLE
    ./scripts/Export-SPOTenant.ps1 -ConfigPath ./config/export.psd1 -OnlyWebUrl 'https://contoso.sharepoint.com/sites/projects' -Verbose
.NOTES
    Exit code 1 on a fatal error. Per-file failures are logged and do not stop the run.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$ConfigPath,

    [Parameter()]
    [securestring]$CertificatePassword,

    [Parameter()]
    [string[]]$SiteUrl,

    [Parameter()]
    [string]$OnlyWebUrl,

    [Parameter()]
    [string]$OnlyLibraryTitle,

    [Parameter()]
    [switch]$ReprocessCompletedLibraries,

    [Parameter()]
    [switch]$RedownloadSizeMismatch
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'EntryCommon.ps1')
    $run = Get-SPOEntryInvocation -ConfigPath $ConfigPath -CommandName 'Invoke-SPOExport' -BoundParameters $PSBoundParameters -CertificatePassword $CertificatePassword -WhatIfPreferenceValue $WhatIfPreference
    $parameters = $run.Parameters
    Invoke-SPOExport -ConnectionSetting $run.Connection @parameters
}
catch {
    Write-Error -ErrorRecord $_ -ErrorAction Continue
    exit 1
}
