# Work item selection for Invoke-SPOExportRepair.

function Get-SPORepairWorkItem {
    <#
    .SYNOPSIS
        Turns one audit CSV row into a repair work item with an include/skip decision.
    .DESCRIPTION
        Sources:
          MissingFile   Row from audit missing-files CSV.
          SizeMismatch  Row from audit size-mismatches CSV. Rows whose ExistingPath
                        differs from TargetLocalPath (approximate-name matches) are
                        skipped unless IncludeApproximateMatches is set.
          Redownload    Row from any CSV with WebUrl, FileRef, TargetLocalPath (for
                        example enriched invalid-ZIP rows). Downloaded even when the
                        local size already matches.
        Common skip rules: required columns missing, WebUrl not a SharePoint Online
        URL, target outside ExportRoot,
        extension filters, maximum size, literal '%' in the file name.
        Returns WebUrl, Library, FileRef, TargetLocalPath, ExistingPath, ExpectedSize,
        Extension, Source, Include and Reason.
    .PARAMETER Row
        CSV row.
    .PARAMETER Source
        MissingFile, SizeMismatch or Redownload.
    .PARAMETER ExportRoot
        Export root; targets outside it are refused.
    .PARAMETER IncludeApproximateMatches
        Process size-mismatch rows that matched by approximate name.
    .PARAMETER IncludeExtension
        Only process these extensions (for example '.pst', '.zip').
    .PARAMETER ExcludeExtension
        Skip these extensions.
    .PARAMETER MaxFileSizeGB
        Skip files larger than this; 0 disables.
    .PARAMETER SkipLiteralPercentNames
        Skip files whose name contains a literal '%'.
    .EXAMPLE
        Import-Csv $missing | ForEach-Object { Get-SPORepairWorkItem -Row $_ -Source MissingFile -ExportRoot 'D:\SPOExport' }
    .NOTES
        Pure function apart from path normalization.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [psobject]$Row,

        [Parameter(Mandatory)]
        [ValidateSet('MissingFile', 'SizeMismatch', 'Redownload')]
        [string]$Source,

        [Parameter(Mandatory)]
        [string]$ExportRoot,

        [Parameter()]
        [switch]$IncludeApproximateMatches,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [string[]]$IncludeExtension,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [string[]]$ExcludeExtension,

        [Parameter()]
        [ValidateRange(0, 100000)]
        [double]$MaxFileSizeGB = 0,

        [Parameter()]
        [switch]$SkipLiteralPercentNames
    )

    $target = Get-SPORowValue -Row $Row -Name 'TargetLocalPath', 'LocalPath'
    $fileRef = Get-SPORowValue -Row $Row -Name 'FileRef', 'ServerRelativeUrl'
    $item = [pscustomobject]@{
        WebUrl          = Get-SPORowValue -Row $Row -Name 'WebUrl', 'SiteUrl'
        Library         = Get-SPORowValue -Row $Row -Name 'Library'
        FileRef         = $fileRef
        TargetLocalPath = $target
        ExistingPath    = Get-SPORowValue -Row $Row -Name 'ExistingPath'
        ExpectedSize    = ConvertTo-SPOSize -Value (Get-SPORowValue -Row $Row -Name 'ExpectedSizeBytes')
        Extension       = if ($target) { [System.IO.Path]::GetExtension($target).ToLowerInvariant() } else { '' }
        Source          = $Source
        Include         = $false
        Reason          = ''
    }

    $normalize = {
        param([string[]]$Values)
        @($Values | Where-Object { $_ } | ForEach-Object { $e = $_.Trim().ToLowerInvariant(); if ($e.StartsWith('.')) { $e } else { ".$e" } })
    }
    $include = @(& $normalize $IncludeExtension)
    $exclude = @(& $normalize $ExcludeExtension)

    if (-not $item.WebUrl -or -not $item.FileRef -or -not $item.TargetLocalPath) {
        $item.Reason = 'Missing WebUrl, FileRef or TargetLocalPath'
    }
    elseif (-not (Test-SPOSharePointUrl -Url $item.WebUrl)) {
        $item.Reason = 'WebUrl is not an https SharePoint Online URL'
    }
    elseif (-not (Test-SPOPathWithinRoot -Path $item.TargetLocalPath -Root $ExportRoot)) {
        $item.Reason = 'TargetLocalPath is outside ExportRoot'
    }
    elseif ($Source -eq 'SizeMismatch' -and -not $IncludeApproximateMatches -and $item.ExistingPath -and
        -not $item.ExistingPath.Equals($item.TargetLocalPath, [System.StringComparison]::OrdinalIgnoreCase)) {
        $item.Reason = 'Approximate-name match skipped'
    }
    elseif ($include.Count -gt 0 -and $include -notcontains $item.Extension) {
        $item.Reason = "Extension $($item.Extension) not in IncludeExtension"
    }
    elseif ($exclude -contains $item.Extension) {
        $item.Reason = "Extension $($item.Extension) excluded"
    }
    elseif ($MaxFileSizeGB -gt 0 -and $item.ExpectedSize -gt [long]($MaxFileSizeGB * 1GB)) {
        $item.Reason = "Larger than $MaxFileSizeGB GB"
    }
    elseif ($SkipLiteralPercentNames -and $item.FileRef.Split('/')[-1].Contains('%')) {
        $item.Reason = 'Literal percent file name skipped'
    }
    else {
        $item.Include = $true
        $item.Reason = 'Selected'
    }

    return $item
}
