#Requires -Version 7.2
#Requires -Modules PnP.PowerShell
<#
.SYNOPSIS
    Audits the local export against a fresh SharePoint Online inventory.
.DESCRIPTION
    Entry script for Invoke-SPOExportAudit. Read-only. Writes missing-files,
    size-mismatches, missing-folders and missing-libraries CSVs (inputs for
    Repair-SPOExport.ps1) and a summary with the file coverage percentage.
.PARAMETER ConfigPath
    Configuration file (.psd1).
.PARAMETER CertificatePassword
    PFX password when the configuration uses a certificate file. Prompted if needed.
.PARAMETER SiteUrl
    Override the configured site collection URLs.
.PARAMETER LogPresentFiles
    Also log every verified file (large; useful as a lookup for ZIP validation).
.EXAMPLE
    ./scripts/Test-SPOExportCompleteness.ps1 -ConfigPath ./config/export.psd1
.NOTES
    Sites the account cannot read appear in the audit errors log.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$ConfigPath,

    [Parameter()]
    [securestring]$CertificatePassword,

    [Parameter()]
    [string[]]$SiteUrl,

    [Parameter()]
    [switch]$LogPresentFiles
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'EntryCommon.ps1')
    $run = Get-SPOEntryInvocation -ConfigPath $ConfigPath -CommandName 'Invoke-SPOExportAudit' -BoundParameters $PSBoundParameters -CertificatePassword $CertificatePassword
    $parameters = $run.Parameters
    Invoke-SPOExportAudit -ConnectionSetting $run.Connection @parameters
}
catch {
    Write-Error -ErrorRecord $_ -ErrorAction Continue
    exit 1
}
