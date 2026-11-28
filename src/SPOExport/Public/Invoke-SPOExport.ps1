function Invoke-SPOExport {
    <#
    .SYNOPSIS
        Exports SharePoint Online document libraries to local disk, resumably.
    .DESCRIPTION
        For each site collection (explicit SiteUrl list, or discovered through
        TenantAdminUrl), and optionally each subsite, exports every document library,
        including hidden and system libraries, to:

            <ExportRoot>\<Web title - host_path>\<Library>\<folders...>\<file>

        Behaviour:
        - Resumable: files already present with a matching size are skipped, and
          libraries that an earlier run logged as Completed are skipped unless
          -ReprocessCompletedLibraries is set.
        - Size mismatches on existing files are logged and left alone unless
          -RedownloadSizeMismatch is set; the audit and repair pass handles them.
          With -RedownloadSizeMismatch, the existing file is replaced only when the
          new download passes size verification.
        - Long names are truncated with a stable hash suffix; invalid characters are
          replaced; colliding file names are disambiguated.
        - Each download goes to a '.partial' file first, is checked against the
          SharePoint size, then moved into place. Transient errors trigger
          re-authentication and retry with backoff. Names that Get-PnPFile cannot
          address fall back to CSOM OpenBinaryStream.
        - Logs (CSV) are written to LogRoot with the prefix 'export-'. The activity
          file shows the item currently being processed.

        With -WhatIf, nothing is downloaded and no folders are created; files that
        would be downloaded are written to the export-planned-*.csv log.
    .PARAMETER ConnectionSetting
        Object from New-SPOConnectionSetting.
    .PARAMETER ExportRoot
        Local root folder for the export.
    .PARAMETER LogRoot
        Folder for CSV logs. Keep it outside ExportRoot.
    .PARAMETER SiteUrl
        Site collection URLs to export. When omitted, TenantAdminUrl is used to discover all sites.
    .PARAMETER TenantAdminUrl
        Tenant admin URL for discovery, for example https://contoso-admin.sharepoint.com.
    .PARAMETER IncludeSubWebs
        Also export all subsites (recursively) of each site collection.
    .PARAMETER IncludePersonalSites
        Include OneDrive personal sites during discovery.
    .PARAMETER ExcludeSiteUrlPattern
        Wildcard patterns of site URLs to skip.
    .PARAMETER OnlyWebUrl
        Process only this web URL (for targeted re-runs).
    .PARAMETER OnlyLibraryTitle
        Process only libraries with this title.
    .PARAMETER ExcludeLibraryTitle
        Library titles to skip.
    .PARAMETER ExcludeHiddenLibraries
        Skip hidden libraries (by default they are exported).
    .PARAMETER SkipFolderRef
        Server-relative folder paths whose contents are skipped and logged (known problem folders).
    .PARAMETER SkipFileRef
        Server-relative file paths to skip and log.
    .PARAMETER ApproximateMatch
        Treat an existing file with the same name prefix, extension and size as already exported.
        Only useful when the export folder already holds files saved with different name truncation.
    .PARAMETER RedownloadSizeMismatch
        Re-download files whose local size differs from SharePoint.
    .PARAMETER ReprocessCompletedLibraries
        Ignore earlier 'Completed' library log entries.
    .PARAMETER LogSkippedFiles
        Write a row for every skipped file (can be very large).
    .PARAMETER MaxDownloadAttempts
        Attempts per file.
    .PARAMETER RetryDelaySeconds
        Base delay between attempts (multiplied by the attempt number).
    .PARAMETER DelayBetweenDownloadsMilliseconds
        Optional pause between downloads.
    .PARAMETER MaxPathPartLength
        Maximum length of each local path segment.
    .PARAMETER PageSize
        Paging size for list item queries.
    .PARAMETER SmallFileToleranceBytes
        Allowed size difference for small files.
    .PARAMETER SmallFileToleranceMaxSizeBytes
        Largest file size to which the tolerance applies.
    .EXAMPLE
        $conn = New-SPOConnectionSetting -ClientId $appId -AuthMode Interactive
        Invoke-SPOExport -ConnectionSetting $conn -SiteUrl 'https://contoso.sharepoint.com' -IncludeSubWebs -ExportRoot 'D:\SPOExport' -LogRoot 'D:\SPOExport-Logs'
    .EXAMPLE
        Invoke-SPOExport -ConnectionSetting $conn -TenantAdminUrl 'https://contoso-admin.sharepoint.com' -ExportRoot 'D:\SPOExport' -LogRoot 'D:\SPOExport-Logs' -WhatIf
    .NOTES
        Requires PnP.PowerShell and read access to every exported site (see docs/app-registration.md).
        Outputs one summary object per library, then one run summary object.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSShouldProcess', '', Justification = 'ShouldProcess is called per folder and per file in Export-SPOLibrary and Invoke-SPOFileDownload, which inherit WhatIf/Confirm preferences from this function.')]
    [CmdletBinding(SupportsShouldProcess)]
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
        [string[]]$SiteUrl,

        [Parameter()]
        [string]$TenantAdminUrl,

        [Parameter()]
        [switch]$IncludeSubWebs,

        [Parameter()]
        [switch]$IncludePersonalSites,

        [Parameter()]
        [string[]]$ExcludeSiteUrlPattern,

        [Parameter()]
        [string]$OnlyWebUrl,

        [Parameter()]
        [string]$OnlyLibraryTitle,

        [Parameter()]
        [string[]]$ExcludeLibraryTitle,

        [Parameter()]
        [switch]$ExcludeHiddenLibraries,

        [Parameter()]
        [string[]]$SkipFolderRef,

        [Parameter()]
        [string[]]$SkipFileRef,

        [Parameter()]
        [switch]$ApproximateMatch,

        [Parameter()]
        [switch]$RedownloadSizeMismatch,

        [Parameter()]
        [switch]$ReprocessCompletedLibraries,

        [Parameter()]
        [switch]$LogSkippedFiles,

        [Parameter()]
        [ValidateRange(1, 20)]
        [int]$MaxDownloadAttempts = 5,

        [Parameter()]
        [ValidateRange(0, 3600)]
        [int]$RetryDelaySeconds = 30,

        [Parameter()]
        [ValidateRange(0, 60000)]
        [int]$DelayBetweenDownloadsMilliseconds = 0,

        [Parameter()]
        [ValidateRange(32, 255)]
        [int]$MaxPathPartLength = 80,

        [Parameter()]
        [ValidateRange(100, 5000)]
        [int]$PageSize = 1000,

        [Parameter()]
        [ValidateRange(0, [long]::MaxValue)]
        [long]$SmallFileToleranceBytes = 4096,

        [Parameter()]
        [ValidateRange(0, [long]::MaxValue)]
        [long]$SmallFileToleranceMaxSizeBytes = 1MB
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    Test-SPOPnPAvailable

    $logs = Initialize-SPOLogSet -LogRoot $LogRoot -Prefix 'export' -Name 'success', 'errors', 'webs', 'libraries', 'mismatches', 'skipped', 'planned', 'activity'

    $completed = @{}
    if (-not $ReprocessCompletedLibraries) {
        $completed = Get-SPOCompletedLibraryIndex -LogRoot $LogRoot -ExcludePath $logs.libraries
        Write-Verbose "Libraries completed by earlier runs: $($completed.Count)"
    }

    $option = @{
        ExportRoot                        = $ExportRoot
        Logs                              = $logs
        ConnectionSetting                 = $ConnectionSetting
        MaxPathPartLength                 = $MaxPathPartLength
        PageSize                          = $PageSize
        SkipFolderRef                     = $SkipFolderRef
        SkipFileRef                       = $SkipFileRef
        ApproximateMatch                  = [bool]$ApproximateMatch
        RedownloadSizeMismatch            = [bool]$RedownloadSizeMismatch
        LogSkippedFiles                   = [bool]$LogSkippedFiles
        MaxDownloadAttempts               = $MaxDownloadAttempts
        RetryDelaySeconds                 = $RetryDelaySeconds
        DelayBetweenDownloadsMilliseconds = $DelayBetweenDownloadsMilliseconds
        SmallFileToleranceBytes           = $SmallFileToleranceBytes
        SmallFileToleranceMaxSizeBytes    = $SmallFileToleranceMaxSizeBytes
    }

    $totals = [ordered]@{
        Webs              = 0
        WebsFailed        = 0
        Libraries         = 0
        LibrariesSkipped  = 0
        LibrariesFailed   = 0
        SourceFiles       = 0
        Downloaded        = 0
        Planned           = 0
        Skipped           = 0
        Mismatched        = 0
        Failed            = 0
        ExportedBytes     = [long]0
    }

    $sites = @(Get-SPOSiteUrlList -ConnectionSetting $ConnectionSetting -SiteUrl $SiteUrl -TenantAdminUrl $TenantAdminUrl -IncludePersonalSites:$IncludePersonalSites -ExcludeSiteUrlPattern $ExcludeSiteUrlPattern)
    Write-Verbose "Site collections in scope: $($sites.Count)"

    $webs = @(Get-SPOWebScope -ConnectionSetting $ConnectionSetting -SiteUrl $sites -IncludeSubWebs:$IncludeSubWebs -ErrorLogPath $logs.errors)
    if ($OnlyWebUrl) {
        $webs = @($webs | Where-Object { $_.Url.TrimEnd('/') -eq $OnlyWebUrl.TrimEnd('/') })
    }

    $webs = @($webs | Sort-Object -Property Url)
    Write-Verbose "Webs in scope: $($webs.Count)"

    foreach ($web in $webs) {
        $totals.Webs++
        Write-SPOActivity -Path $logs.activity -Message "Processing web $($web.Url)"
        Write-SPOCsvRow -Path $logs.webs -Row ([ordered]@{ WebTitle = $web.Title; WebUrl = $web.Url; Status = 'Started' })

        try {
            Connect-SPOExportSite -Url $web.Url -ConnectionSetting $ConnectionSetting
            $lists = @(Get-PnPList -Includes 'RootFolder', 'Hidden', 'BaseTemplate', 'ItemCount' -ErrorAction Stop)
            $libraries = @(Select-SPODocumentLibrary -List $lists -ExcludeHidden:$ExcludeHiddenLibraries -ExcludeTitle $ExcludeLibraryTitle -OnlyTitle $OnlyLibraryTitle)
        }
        catch {
            $totals.WebsFailed++
            Write-Warning "Failed web $($web.Url): $($_.Exception.Message)"
            Write-SPOCsvRow -Path $logs.errors -Row ([ordered]@{ Stage = 'Web'; WebUrl = $web.Url; Library = ''; Target = $web.Url; Error = $_.Exception.Message })
            Write-SPOCsvRow -Path $logs.webs -Row ([ordered]@{ WebTitle = $web.Title; WebUrl = $web.Url; Status = 'Failed' })
            continue
        }

        foreach ($library in $libraries) {
            $key = Get-SPOLibraryKey -WebUrl $web.Url -LibraryTitle $library.Title
            $libraryRow = [ordered]@{ WebUrl = $web.Url; Library = $library.Title; Hidden = $library.Hidden; ItemCount = $library.ItemCount }

            if ($completed.ContainsKey($key)) {
                $totals.LibrariesSkipped++
                Write-Verbose "Skipping library completed on $($completed[$key].Timestamp): $($library.Title)"
                Write-SPOCsvRow -Path $logs.libraries -Base $libraryRow -Row ([ordered]@{ SourceFolders = ''; SourceFiles = ''; SourceBytes = ''; Downloaded = 0; Planned = 0; Skipped = 0; Mismatched = 0; Failed = 0; ExportedBytes = 0; Status = 'SkippedPreviouslyCompleted' })
                continue
            }

            $totals.Libraries++
            try {
                $result = Export-SPOLibrary -Web $web -Library $library -Option $option
            }
            catch {
                $totals.LibrariesFailed++
                Write-Warning "Failed library $($library.Title) in $($web.Url): $($_.Exception.Message)"
                Write-SPOCsvRow -Path $logs.errors -Row ([ordered]@{ Stage = 'Library'; WebUrl = $web.Url; Library = $library.Title; Target = $library.RootFolderUrl; Error = $_.Exception.Message })
                Write-SPOCsvRow -Path $logs.libraries -Base $libraryRow -Row ([ordered]@{ SourceFolders = ''; SourceFiles = ''; SourceBytes = ''; Downloaded = 0; Planned = 0; Skipped = 0; Mismatched = 0; Failed = 0; ExportedBytes = 0; Status = 'Failed' })
                continue
            }

            # A WhatIf run must not mark libraries as completed.
            $status = if ($WhatIfPreference) { 'Previewed' } else { $result.Status }
            Write-SPOCsvRow -Path $logs.libraries -Base $libraryRow -Row ([ordered]@{
                    SourceFolders = $result.SourceFolders; SourceFiles = $result.SourceFiles; SourceBytes = $result.SourceBytes
                    Downloaded = $result.Downloaded; Planned = $result.Planned; Skipped = $result.Skipped; Mismatched = $result.Mismatched
                    Failed = $result.Failed; ExportedBytes = $result.ExportedBytes; Status = $status
                })

            foreach ($name in @('SourceFiles', 'Downloaded', 'Planned', 'Skipped', 'Mismatched', 'Failed', 'ExportedBytes')) {
                $totals[$name] += $result.$name
            }

            $result
        }

        Write-SPOCsvRow -Path $logs.webs -Row ([ordered]@{ WebTitle = $web.Title; WebUrl = $web.Url; Status = 'Completed' })
    }

    Write-SPOActivity -Path $logs.activity -Message 'Export finished.'

    $summary = [ordered]@{ PSTypeName = 'SPOExport.RunSummary'; Operation = 'Export'; WhatIf = [bool]$WhatIfPreference }
    foreach ($key in $totals.Keys) {
        $summary[$key] = $totals[$key]
    }

    $summary['LogRoot'] = $LogRoot
    $summary['RunStamp'] = $logs.RunStamp
    [pscustomobject]$summary
}
