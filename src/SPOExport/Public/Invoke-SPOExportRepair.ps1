function Invoke-SPOExportRepair {
    <#
    .SYNOPSIS
        Repair pass driven by audit CSVs: downloads missing files and
        replaces size-mismatched files.
    .DESCRIPTION
        Reads the CSVs written by Invoke-SPOExportAudit (and optionally any CSV of
        files to re-download), builds a work list with an include/skip decision per
        row, and writes it to repair-worklist-*.csv.

        PREVIEW BY DEFAULT. Without -Apply nothing is downloaded or created; review the
        work list first. With -Apply:
          1. Missing library and folder directories are created.
          2. Each selected file is downloaded to a '.partial' file, its size verified,
             and only then moved over the target. A mismatched local file is never
             deleted before a verified replacement exists.
          3. Files that already match (except Redownload rows) are skipped.
          4. The PnP connection is re-established when moving between webs and after
             session, throttling or network errors.
        Every target must lie inside ExportRoot; rows pointing elsewhere are refused.
    .PARAMETER ConnectionSetting
        Object from New-SPOConnectionSetting.
    .PARAMETER ExportRoot
        Export root. Targets outside it are refused.
    .PARAMETER LogRoot
        Folder for repair logs.
    .PARAMETER MissingFilesCsv
        audit-missing-files CSV.
    .PARAMETER SizeMismatchCsv
        audit-size-mismatches CSV.
    .PARAMETER MissingFoldersCsv
        audit-missing-folders CSV.
    .PARAMETER MissingLibrariesCsv
        audit-missing-libraries CSV.
    .PARAMETER RedownloadCsv
        CSV of files to re-download regardless of size (WebUrl, FileRef, TargetLocalPath,
        optional ExpectedSizeBytes), for example invalid ZIPs.
    .PARAMETER Apply
        Perform the downloads. Without it, only the work list is written.
    .PARAMETER IncludeApproximateMatches
        Also process size-mismatch rows that matched by approximate name.
    .PARAMETER IncludeExtension
        Only process these extensions.
    .PARAMETER ExcludeExtension
        Skip these extensions.
    .PARAMETER MaxFileSizeGB
        Skip files larger than this. 0 disables.
    .PARAMETER SkipLiteralPercentNames
        Skip file names that contain a literal '%'.
    .PARAMETER MaxDownloadAttempts
        Attempts per file.
    .PARAMETER RetryDelaySeconds
        Base delay between attempts.
    .PARAMETER SizeMismatchAction
        Discard (default) keeps the existing file when the new download still
        mismatches; Keep moves the new download into place anyway.
    .PARAMETER KeepPartial
        Keep the last '.partial' file of a failed download for inspection.
    .PARAMETER SmallFileToleranceBytes
        Allowed size difference for small files.
    .PARAMETER SmallFileToleranceMaxSizeBytes
        Largest file size to which the tolerance applies.
    .EXAMPLE
        Invoke-SPOExportRepair -ConnectionSetting $conn -ExportRoot 'D:\SPOExport' -LogRoot 'D:\SPOExport-Logs' -MissingFilesCsv $audit.MissingFilesCsv -MissingFoldersCsv $audit.MissingFoldersCsv
        Writes the work list only.
    .EXAMPLE
        Invoke-SPOExportRepair -ConnectionSetting $conn -ExportRoot 'D:\SPOExport' -LogRoot 'D:\SPOExport-Logs' -SizeMismatchCsv $audit.SizeMismatchCsv -ExcludeExtension '.zip' -Apply
    .NOTES
        Run the audit again afterwards to confirm the result.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'Medium')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('SPOExport.ConnectionSetting')]
        [psobject]$ConnectionSetting,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$ExportRoot,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$LogRoot,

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
        [switch]$Apply,

        [Parameter()]
        [switch]$IncludeApproximateMatches,

        [Parameter()]
        [string[]]$IncludeExtension,

        [Parameter()]
        [string[]]$ExcludeExtension,

        [Parameter()]
        [ValidateRange(0, 100000)]
        [double]$MaxFileSizeGB = 0,

        [Parameter()]
        [switch]$SkipLiteralPercentNames,

        [Parameter()]
        [ValidateRange(1, 20)]
        [int]$MaxDownloadAttempts = 2,

        [Parameter()]
        [ValidateRange(0, 3600)]
        [int]$RetryDelaySeconds = 30,

        [Parameter()]
        [ValidateSet('Keep', 'Discard')]
        [string]$SizeMismatchAction = 'Discard',

        [Parameter()]
        [switch]$KeepPartial,

        [Parameter()]
        [ValidateRange(0, [long]::MaxValue)]
        [long]$SmallFileToleranceBytes = 4096,

        [Parameter()]
        [ValidateRange(0, [long]::MaxValue)]
        [long]$SmallFileToleranceMaxSizeBytes = 1MB
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    $inputs = [ordered]@{ MissingFile = $MissingFilesCsv; SizeMismatch = $SizeMismatchCsv; Redownload = $RedownloadCsv }
    $allInputs = @(@($inputs.Values) + @($MissingFoldersCsv, $MissingLibrariesCsv))
    if (-not ($allInputs | Where-Object { $_ })) {
        throw 'Specify at least one input CSV (MissingFilesCsv, SizeMismatchCsv, RedownloadCsv, MissingFoldersCsv or MissingLibrariesCsv).'
    }

    foreach ($path in $allInputs) {
        if ($path -and -not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "Input CSV not found: $path"
        }
    }

    $logs = Initialize-SPOLogSet -LogRoot $LogRoot -Prefix 'repair' -Name 'worklist', 'success', 'failures', 'skipped', 'folders', 'summary', 'activity'
    $tolerance = @{ ToleranceBytes = $SmallFileToleranceBytes; ToleranceMaxSizeBytes = $SmallFileToleranceMaxSizeBytes }
    $filters = @{
        ExportRoot                = $ExportRoot
        IncludeApproximateMatches = [bool]$IncludeApproximateMatches
        IncludeExtension          = $IncludeExtension
        ExcludeExtension          = $ExcludeExtension
        MaxFileSizeGB             = $MaxFileSizeGB
        SkipLiteralPercentNames   = [bool]$SkipLiteralPercentNames
    }

    # Build the work list. Later sources win for the same target path.
    $work = [ordered]@{}
    foreach ($source in $inputs.Keys) {
        if (-not $inputs[$source]) {
            continue
        }

        foreach ($row in (Import-Csv -LiteralPath $inputs[$source])) {
            $item = Get-SPORepairWorkItem -Row $row -Source $source @filters
            Write-SPOCsvRow -Path $logs.worklist -Row ([ordered]@{
                    Source = $item.Source; Include = $item.Include; Reason = $item.Reason; WebUrl = $item.WebUrl; Library = $item.Library
                    FileRef = $item.FileRef; TargetLocalPath = $item.TargetLocalPath; ExistingPath = $item.ExistingPath
                    ExpectedSizeBytes = $item.ExpectedSize; CurrentLocalSizeBytes = (Get-SPOLocalFileLength -Path $item.TargetLocalPath)
                })
            if ($item.Include) {
                $work[$item.TargetLocalPath.ToUpperInvariant()] = $item
            }
        }
    }

    $directories = [System.Collections.Generic.List[object]]::new()
    foreach ($csv in @($MissingLibrariesCsv, $MissingFoldersCsv)) {
        if ($csv) {
            foreach ($row in (Import-Csv -LiteralPath $csv)) {
                $directories.Add($row)
            }
        }
    }

    $t = [ordered]@{ Selected = $work.Count; Directories = $directories.Count; DirectoriesCreated = 0; Downloaded = 0; AlreadyValid = 0; Failed = 0; Skipped = 0; DownloadedBytes = [long]0 }

    if (-not $Apply) {
        Write-Warning "Preview only: $($work.Count) file(s) selected, $($directories.Count) folder(s) listed. Review $($logs.worklist), then re-run with -Apply."
    }
    else {
        foreach ($row in $directories) {
            $target = Get-SPORowValue -Row $row -Name 'TargetLocalPath'
            if (-not $target -or -not (Test-SPOPathWithinRoot -Path $target -Root $ExportRoot)) {
                $t.Skipped++
                Write-SPOCsvRow -Path $logs.skipped -Row ([ordered]@{ Target = $target; Reason = 'Folder target missing or outside ExportRoot' })
                continue
            }

            try {
                if (-not [System.IO.Directory]::Exists($target) -and $PSCmdlet.ShouldProcess($target, 'Create folder')) {
                    $null = [System.IO.Directory]::CreateDirectory($target)
                    $t.DirectoriesCreated++
                    Write-SPOCsvRow -Path $logs.folders -Row ([ordered]@{ Target = $target; Action = 'Created' })
                }
            }
            catch {
                $t.Failed++
                Write-SPOCsvRow -Path $logs.failures -Row ([ordered]@{ Stage = 'CreateFolder'; WebUrl = ''; FileRef = ''; TargetLocalPath = $target; ExpectedSizeBytes = ''; ActualSizeBytes = ''; Error = $_.Exception.Message })
            }
        }

        Test-SPOPnPAvailable
        $currentWeb = $null
        $index = 0

        foreach ($item in $work.Values) {
            $index++
            Write-SPOActivity -Path $logs.activity -Message "Repair $index/$($work.Count) | $($item.FileRef)"
            $base = [ordered]@{ WebUrl = $item.WebUrl; Library = $item.Library; FileRef = $item.FileRef; TargetLocalPath = $item.TargetLocalPath }

            $currentSize = Get-SPOLocalFileLength -Path $item.TargetLocalPath
            if ($item.Source -ne 'Redownload' -and $item.ExpectedSize -ge 0 -and (Test-SPOSizeMatch -ExpectedSize $item.ExpectedSize -ActualSize $currentSize @tolerance)) {
                $t.AlreadyValid++
                Write-SPOCsvRow -Path $logs.skipped -Row ([ordered]@{ Target = $item.TargetLocalPath; Reason = 'Already present with matching size' })
                continue
            }

            if (-not $PSCmdlet.ShouldProcess($item.TargetLocalPath, "Download $($item.FileRef) (current size $currentSize, expected $($item.ExpectedSize))")) {
                $t.Skipped++
                continue
            }

            try {
                if ($currentWeb -ne $item.WebUrl) {
                    Connect-SPOExportSite -Url $item.WebUrl -ConnectionSetting $ConnectionSetting -Force
                    $currentWeb = $item.WebUrl
                }
            }
            catch {
                $currentWeb = $null
                $t.Failed++
                Write-SPOCsvRow -Path $logs.failures -Base $base -Row ([ordered]@{ ExpectedSizeBytes = $item.ExpectedSize; ActualSizeBytes = $currentSize; Stage = 'Connect'; Error = $_.Exception.Message })
                continue
            }

            $downloadParams = @{
                FileRef            = $item.FileRef
                TargetPath         = $item.TargetLocalPath
                ExpectedSize       = $item.ExpectedSize
                MaxAttempts        = $MaxDownloadAttempts
                RetryDelaySeconds  = $RetryDelaySeconds
                SizeMismatchAction = $SizeMismatchAction
                KeepPartial        = [bool]$KeepPartial
                ReconnectUrl       = $item.WebUrl
                ConnectionSetting  = $ConnectionSetting
                Confirm            = $false
            }
            $result = Invoke-SPOFileDownload @downloadParams @tolerance

            if ($result.Success) {
                $t.Downloaded++
                $t.DownloadedBytes += [Math]::Max([long]0, $result.ActualSize)
                Write-SPOCsvRow -Path $logs.success -Base $base -Row ([ordered]@{
                        ExpectedSizeBytes = $item.ExpectedSize; PreviousSizeBytes = $currentSize; ActualSizeBytes = $result.ActualSize
                        SizeVerified = $result.SizeVerified; Method = $result.Method; Attempts = $result.Attempts
                    })
            }
            else {
                $t.Failed++
                Write-SPOCsvRow -Path $logs.failures -Base $base -Row ([ordered]@{ ExpectedSizeBytes = $item.ExpectedSize; ActualSizeBytes = $result.ActualSize; Stage = 'Download'; Error = $result.Error })
            }
        }
    }

    Write-SPOActivity -Path $logs.activity -Message 'Repair finished.'
    Write-SPOCsvRow -Path $logs.summary -Base ([ordered]@{ Applied = [bool]$Apply }) -Row $t

    $summary = [ordered]@{ PSTypeName = 'SPOExport.RepairSummary'; Operation = 'Repair'; Applied = [bool]$Apply }
    foreach ($key in $t.Keys) {
        $summary[$key] = $t[$key]
    }

    $summary['WorklistCsv'] = $logs.worklist
    [pscustomobject]$summary
}
