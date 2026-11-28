#Requires -Version 7.2
<#
.SYNOPSIS
    Root module for SPOExport, a SharePoint Online export and verification toolkit.

.DESCRIPTION
    Dot-sources the private helper files and the public function files, then exports
    the public functions. PnP.PowerShell is not imported here; it is required only by
    the functions that talk to SharePoint Online, so the pure logic (path building,
    size verification, ZIP validation) can be used and tested without it.

.NOTES
    One public function per file under Public/. Helpers live under Private/.
#>

Set-StrictMode -Version Latest

$privateFiles = @(Get-ChildItem -Path (Join-Path -Path $PSScriptRoot -ChildPath 'Private') -Filter '*.ps1' -File)
$publicFiles = @(Get-ChildItem -Path (Join-Path -Path $PSScriptRoot -ChildPath 'Public') -Filter '*.ps1' -File)

foreach ($file in @($privateFiles + $publicFiles)) {
    try {
        . $file.FullName
    }
    catch {
        throw "Failed to load '$($file.FullName)': $($_.Exception.Message)"
    }
}

Export-ModuleMember -Function @($publicFiles | ForEach-Object { $_.BaseName })
