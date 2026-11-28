#Requires -Version 7.2
<#
.SYNOPSIS
    Validates every ZIP file in the export.
.DESCRIPTION
    Entry script for Invoke-SPOZipValidation. Does not need PnP.PowerShell or a
    SharePoint connection. With -ConfigPath, scans ExportRoot and logs to LogRoot from
    the configuration; otherwise pass -Path and -LogRoot.
.PARAMETER ConfigPath
    Optional configuration file (.psd1).
.PARAMETER Path
    Folders to scan. Default: ExportRoot from the configuration.
.PARAMETER LogRoot
    Log folder. Default: LogRoot from the configuration.
.PARAMETER AuditCsv
    Audit CSVs used to add SharePoint details to invalid ZIP rows.
.PARAMETER Method
    Auto, DotNet or SevenZip.
.PARAMETER Deep
    DotNet method: decompress every entry (slow, thorough).
.EXAMPLE
    ./scripts/Test-SPOExportZip.ps1 -Path 'D:\SPOExport' -LogRoot 'D:\SPOExport-Logs' -Method DotNet -Deep
.EXAMPLE
    ./scripts/Test-SPOExportZip.ps1 -ConfigPath ./config/export.psd1 -AuditCsv (Get-ChildItem 'D:\SPOExport-Logs\audit-present-files-*.csv').FullName
.NOTES
    Read-only for the export content.
#>
[CmdletBinding()]
param(
    [Parameter()]
    [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
    [string]$ConfigPath,

    [Parameter()]
    [string[]]$Path,

    [Parameter()]
    [string]$LogRoot,

    [Parameter()]
    [string[]]$AuditCsv,

    [Parameter()]
    [ValidateSet('Auto', 'DotNet', 'SevenZip')]
    [string]$Method,

    [Parameter()]
    [switch]$Deep
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

try {
    . (Join-Path -Path $PSScriptRoot -ChildPath 'EntryCommon.ps1')
    $run = Get-SPOEntryInvocation -ConfigPath $ConfigPath -CommandName 'Invoke-SPOZipValidation' -BoundParameters $PSBoundParameters -NoConnection
    $parameters = $run.Parameters

    if (-not $parameters.ContainsKey('Path') -and $ConfigPath) {
        $common = (Import-SPOExportConfig -Path $ConfigPath)['Common']
        if ($common -and $common['ExportRoot']) {
            $parameters['Path'] = @($common['ExportRoot'])
        }
    }

    if (-not $parameters.ContainsKey('Path') -or -not $parameters.ContainsKey('LogRoot')) {
        throw 'Specify -Path and -LogRoot, or a configuration file with ExportRoot and LogRoot.'
    }

    if ($parameters.ContainsKey('SevenZipPath') -and -not $parameters['SevenZipPath']) {
        $parameters.Remove('SevenZipPath')
    }

    Invoke-SPOZipValidation @parameters
}
catch {
    Write-Error -ErrorRecord $_ -ErrorAction Continue
    exit 1
}
