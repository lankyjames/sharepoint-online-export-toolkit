#Requires -Version 7.2
#Requires -Modules PnP.PowerShell
<#
.SYNOPSIS
    Repair pass: downloads missing files and replaces size-mismatched
    files listed by the audit. Preview unless -Apply is given.
.DESCRIPTION
    Entry script for Invoke-SPOExportRepair. Pass the audit CSVs explicitly, or use
    -FromLatestAudit to pick the most recent audit run in the configured LogRoot.
    Without -Apply only the work list is written. With -Apply each file is downloaded
    to a temporary name and verified before it replaces the local copy.
.PARAMETER ConfigPath
    Configuration file (.psd1).
.PARAMETER CertificatePassword
    PFX password when the configuration uses a certificate file. Prompted if needed.
.PARAMETER FromLatestAudit
    Use the missing-files, size-mismatches, missing-folders and missing-libraries CSVs
    of the most recent audit in LogRoot.
.PARAMETER MissingFilesCsv
    audit-missing-files CSV.
.PARAMETER SizeMismatchCsv
    audit-size-mismatches CSV.
.PARAMETER MissingFoldersCsv
    audit-missing-folders CSV.
.PARAMETER MissingLibrariesCsv
    audit-missing-libraries CSV.
.PARAMETER RedownloadCsv
    CSV of files to re-download regardless of size (for example invalid ZIPs).
.PARAMETER IncludeExtension
    Only process these extensions.
.PARAMETER ExcludeExtension
    Skip these extensions.
.PARAMETER MaxFileSizeGB
    Skip files larger than this. 0 disables.
.PARAMETER SizeMismatchAction
    Discard (default) keeps the existing file when a new download still mismatches;
    Keep moves the new download into place anyway.
.PARAMETER KeepPartial
    Keep the '.partial' file of a failed download for inspection.
.PARAMETER Apply
    Perform the downloads.
.EXAMPLE
    ./scripts/Repair-SPOExport.ps1 -ConfigPath ./config/export.psd1 -FromLatestAudit
    Writes the work list only.
.EXAMPLE
    ./scripts/Repair-SPOExport.ps1 -ConfigPath ./config/export.psd1 -FromLatestAudit -ExcludeExtension .zip -Apply
.NOTES
    Re-run the audit afterwards.
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$ConfigPath,

    [Parameter()]
    [securestring]$CertificatePassword,

    [Parameter()]
    [switch]$FromLatestAudit,

    [Parameter()]
    [string]$MissingFilesCsv,

    [Parameter()]
    [string]$SizeMismatchCsv,

    [Parameter()]
    [string]$MissingFoldersCsv,

    [Parameter()]
    [string]$MissingLibrariesCsv,

    [Parameter()]
    [string]$RedownloadCsv,

    [Parameter()]
    [string[]]$IncludeExtension,

    [Parameter()]
    [string[]]$ExcludeExtension,

    [Parameter()]
    [ValidateRange(0, 100000)]
    [double]$MaxFileSizeGB,

    [Parameter()]
    [ValidateSet('Keep', 'Discard')]
    [string]$SizeMismatchAction,

    [Parameter()]
    [switch]$KeepPartial,

    [Parameter()]
    [switch]$Apply
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'EntryCommon.ps1')
    $run = Get-SPOEntryInvocation -ConfigPath $ConfigPath -CommandName 'Invoke-SPOExportRepair' -BoundParameters $PSBoundParameters -CertificatePassword $CertificatePassword -WhatIfPreferenceValue $WhatIfPreference
    $parameters = $run.Parameters

    if ($FromLatestAudit) {
        if (-not $parameters.ContainsKey('LogRoot')) {
            throw 'LogRoot is not configured; cannot locate the latest audit.'
        }

        $latest = Get-ChildItem -LiteralPath $parameters['LogRoot'] -Filter 'audit-summary-*.csv' -File | Sort-Object -Property Name | Select-Object -Last 1
        if (-not $latest) {
            throw "No audit summary found in $($parameters['LogRoot']). Run Test-SPOExportCompleteness.ps1 first."
        }

        $stamp = $latest.BaseName.Substring('audit-summary-'.Length)
        $map = @{ MissingFilesCsv = 'missing-files'; SizeMismatchCsv = 'size-mismatches'; MissingFoldersCsv = 'missing-folders'; MissingLibrariesCsv = 'missing-libraries' }
        foreach ($key in $map.Keys) {
            $candidate = Join-Path -Path $parameters['LogRoot'] -ChildPath "audit-$($map[$key])-$stamp.csv"
            if (-not $parameters.ContainsKey($key) -and (Test-Path -LiteralPath $candidate -PathType Leaf)) {
                $parameters[$key] = $candidate
            }
        }

        Write-Verbose "Using audit run $stamp"
    }

    Invoke-SPOExportRepair -ConnectionSetting $run.Connection @parameters
}
catch {
    Write-Error -ErrorRecord $_ -ErrorAction Continue
    exit 1
}
