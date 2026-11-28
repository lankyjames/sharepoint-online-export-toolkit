#Requires -Version 7.2
#Requires -Modules PnP.PowerShell
<#
.SYNOPSIS
    Removes the site collection admin grants recorded in the grant manifest.
    Preview unless -Apply is given.
.DESCRIPTION
    Entry script for Revoke-SPOExportSiteAdmin. Only grants made by
    Grant-SPOExportSiteAdmin are removed; accounts that were already administrators
    before the grant are left alone.
.PARAMETER ConfigPath
    Configuration file (.psd1).
.PARAMETER CertificatePassword
    PFX password when the configuration uses a certificate file. Prompted if needed.
.PARAMETER ManifestPath
    Override the configured manifest path.
.PARAMETER Apply
    Make the changes.
.PARAMETER IncludeUnchecked
    Also revoke grants made with -SkipPreCheck.
.EXAMPLE
    ./scripts/Revoke-SPOExportSiteAdmin.ps1 -ConfigPath ./config/export.psd1
.EXAMPLE
    ./scripts/Revoke-SPOExportSiteAdmin.ps1 -ConfigPath ./config/export.psd1 -Apply -Confirm:$false
.NOTES
    Run with an account or app that can still manage the sites after the removal.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$ConfigPath,

    [Parameter()]
    [securestring]$CertificatePassword,

    [Parameter()]
    [string]$ManifestPath,

    [Parameter()]
    [switch]$Apply,

    [Parameter()]
    [switch]$IncludeUnchecked
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'EntryCommon.ps1')
    $run = Get-SPOEntryInvocation -ConfigPath $ConfigPath -CommandName 'Revoke-SPOExportSiteAdmin' -BoundParameters $PSBoundParameters -CertificatePassword $CertificatePassword -WhatIfPreferenceValue $WhatIfPreference
    $parameters = $run.Parameters
    Revoke-SPOExportSiteAdmin -ConnectionSetting $run.Connection @parameters
}
catch {
    Write-Error -ErrorRecord $_ -ErrorAction Continue
    exit 1
}
