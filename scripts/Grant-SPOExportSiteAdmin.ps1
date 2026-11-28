#Requires -Version 7.2
#Requires -Modules PnP.PowerShell
<#
.SYNOPSIS
    HIGH IMPACT. Adds the export account as site collection administrator on every
    site in scope. Preview unless -Apply is given.
.DESCRIPTION
    Entry script for Grant-SPOExportSiteAdmin. Gives the account FULL CONTROL of every
    site in scope (OneDrive excluded). Use it only when delegated (interactive) access
    is unavoidable and the data owner has approved it; certificate-based app-only
    access with Sites.Read.All needs no per-site grants.

    Without -Apply: reports what would change. With -Apply: prompts per site (pass
    -Confirm:$false to skip prompts), records before-state and actions in the manifest.
    Undo with Revoke-SPOExportSiteAdmin.ps1.
.PARAMETER ConfigPath
    Configuration file (.psd1).
.PARAMETER CertificatePassword
    PFX password when the configuration uses a certificate file. Prompted if needed.
.PARAMETER UserPrincipalName
    Override the configured account.
.PARAMETER SiteUrl
    Site collections to grant on (overrides the configuration).
.PARAMETER AllSites
    Grant on every site collection in the tenant. Required when no SiteUrl is set.
.PARAMETER ManifestPath
    Override the configured manifest path.
.PARAMETER Apply
    Make the changes.
.PARAMETER SkipPreCheck
    Do not read current admin lists (not recommended).
.EXAMPLE
    ./scripts/Grant-SPOExportSiteAdmin.ps1 -ConfigPath ./config/export.psd1 -SiteUrl 'https://contoso.sharepoint.com/sites/projects'
    Preview for one site.
.EXAMPLE
    ./scripts/Grant-SPOExportSiteAdmin.ps1 -ConfigPath ./config/export.psd1 -AllSites -Apply
.NOTES
    Requires SharePoint Administrator rights.
#>
[CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$ConfigPath,

    [Parameter()]
    [securestring]$CertificatePassword,

    [Parameter()]
    [string]$UserPrincipalName,

    [Parameter()]
    [string[]]$SiteUrl,

    [Parameter()]
    [string]$ManifestPath,

    [Parameter()]
    [switch]$AllSites,

    [Parameter()]
    [switch]$Apply,

    [Parameter()]
    [switch]$SkipPreCheck
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'EntryCommon.ps1')
    $run = Get-SPOEntryInvocation -ConfigPath $ConfigPath -CommandName 'Grant-SPOExportSiteAdmin' -BoundParameters $PSBoundParameters -CertificatePassword $CertificatePassword -WhatIfPreferenceValue $WhatIfPreference
    $parameters = $run.Parameters
    Grant-SPOExportSiteAdmin -ConnectionSetting $run.Connection @parameters
}
catch {
    Write-Error -ErrorRecord $_ -ErrorAction Continue
    exit 1
}
