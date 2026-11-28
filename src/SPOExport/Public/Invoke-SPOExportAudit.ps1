function Invoke-SPOExportAudit {
    <#
    .SYNOPSIS
        Audits a local export against a fresh SharePoint Online inventory.
    .DESCRIPTION
        Re-inventories every document library in scope and compares each folder and
        file with the local export, using the same path rules as Invoke-SPOExport.
        Read-only: it never changes SharePoint or the export folder.

        Writes these CSV logs to LogRoot (prefix 'audit-'):
          missing-files      Files not found locally (input for Invoke-SPOExportRepair)
          size-mismatches    Files found with a different size (repair input)
          missing-folders    Folders not found locally (repair input)
          missing-libraries  Library folders not found locally (repair input)
          present-files      Files verified present (only with -LogPresentFiles)
          webs               Web inventory with local folder names
          errors             Enumeration errors (for example access denied)
          summary            One row with all totals
        Small files may differ by up to SmallFileToleranceBytes (see Test-SPOSizeMatch).
    .PARAMETER ConnectionSetting
        Object from New-SPOConnectionSetting.
    .PARAMETER ExportRoot
        Local export root used by Invoke-SPOExport.
    .PARAMETER LogRoot
        Folder for audit CSV logs.
    .PARAMETER SiteUrl
        Site collection URLs. When omitted, TenantAdminUrl is used to discover all sites.
    .PARAMETER TenantAdminUrl
        Tenant admin URL for discovery.
    .PARAMETER IncludeSubWebs
        Include subsites.
    .PARAMETER IncludePersonalSites
        Include OneDrive personal sites during discovery.
    .PARAMETER ExcludeSiteUrlPattern
        Wildcard patterns of site URLs to skip.
    .PARAMETER ExcludeLibraryTitle
        Library titles to skip.
    .PARAMETER ExcludeHiddenLibraries
        Skip hidden libraries.
    .PARAMETER ApproximateMatch
        Accept earlier-named files with matching size as present.
    .PARAMETER LogPresentFiles
        Also log every verified file (large; useful as a FileRef lookup for ZIP validation).
    .PARAMETER MaxPathPartLength
        Must match the value used for the export.
    .PARAMETER PageSize
        Paging size for list item queries.
    .PARAMETER SmallFileToleranceBytes
        Allowed size difference for small files.
    .PARAMETER SmallFileToleranceMaxSizeBytes
        Largest file size to which the tolerance applies.
    .EXAMPLE
        Invoke-SPOExportAudit -ConnectionSetting $conn -TenantAdminUrl 'https://contoso-admin.sharepoint.com' -IncludeSubWebs -ExportRoot 'D:\SPOExport' -LogRoot 'D:\SPOExport-Logs'
    .NOTES
        Sites the account cannot read appear in the errors log, not as missing files.
        Grant access (see Grant-SPOExportSiteAdmin) and re-run the audit.
    #>
    [CmdletBinding()]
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
        [string[]]$ExcludeLibraryTitle,

        [Parameter()]
        [switch]$ExcludeHiddenLibraries,

        [Parameter()]
        [switch]$ApproximateMatch,

        [Parameter()]
        [switch]$LogPresentFiles,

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

    $logs = Initialize-SPOLogSet -LogRoot $LogRoot -Prefix 'audit' -Name 'webs', 'present-files', 'missing-files', 'size-mismatches', 'missing-folders', 'missing-libraries', 'errors', 'summary', 'activity'
    $compareParams = @{
        ApproximateMatch      = [bool]$ApproximateMatch
        ToleranceBytes        = $SmallFileToleranceBytes
        ToleranceMaxSizeBytes = $SmallFileToleranceMaxSizeBytes
    }

    $t = [ordered]@{
        SiteCollections = 0; Webs = 0; Libraries = 0; SourceFolders = 0; MissingFolders = 0
        SourceFiles = 0; PresentFiles = 0; MissingFiles = 0; SizeMismatches = 0; MissingLibraries = 0; Errors = 0
        SourceBytes = [long]0; PresentBytes = [long]0; MissingBytes = [long]0; MismatchExpectedBytes = [long]0; MismatchActualBytes = [long]0
    }

    $sites = @(Get-SPOSiteUrlList -ConnectionSetting $ConnectionSetting -SiteUrl $SiteUrl -TenantAdminUrl $TenantAdminUrl -IncludePersonalSites:$IncludePersonalSites -ExcludeSiteUrlPattern $ExcludeSiteUrlPattern)
    $t.SiteCollections = $sites.Count
    $webs = @(Get-SPOWebScope -ConnectionSetting $ConnectionSetting -SiteUrl $sites -IncludeSubWebs:$IncludeSubWebs -ErrorLogPath $logs.errors)

    foreach ($web in ($webs | Sort-Object -Property Url)) {
        $t.Webs++
        $webFolder = [System.IO.Path]::Combine($ExportRoot, (Get-SPOWebFolderName -Title $web.Title -Url $web.Url -MaxLength $MaxPathPartLength))
        Write-SPOCsvRow -Path $logs.webs -Row ([ordered]@{ WebUrl = $web.Url; WebTitle = $web.Title; ServerRelativeUrl = $web.ServerRelativeUrl; WebLocalFolder = $webFolder })
        Write-SPOActivity -Path $logs.activity -Message "Auditing web $($web.Url)"

        try {
            Connect-SPOExportSite -Url $web.Url -ConnectionSetting $ConnectionSetting
            $lists = @(Get-PnPList -Includes 'RootFolder', 'Hidden', 'BaseTemplate', 'ItemCount' -ErrorAction Stop)
            $libraries = @(Select-SPODocumentLibrary -List $lists -ExcludeHidden:$ExcludeHiddenLibraries -ExcludeTitle $ExcludeLibraryTitle)
        }
        catch {
            $t.Errors++
            Write-SPOCsvRow -Path $logs.errors -Row ([ordered]@{ Stage = 'Web'; WebUrl = $web.Url; Library = ''; Target = $web.Url; Error = $_.Exception.Message })
            continue
        }

        foreach ($library in $libraries) {
            $t.Libraries++
            $libraryRoot = [System.IO.Path]::Combine($webFolder, (ConvertTo-SPOSafePathPart -Name $library.Title -MaxLength $MaxPathPartLength))
            Write-SPOActivity -Path $logs.activity -Message "Auditing library $($web.Url) | $($library.Title)"

            if (-not [System.IO.Directory]::Exists($libraryRoot)) {
                $t.MissingLibraries++
                Write-SPOCsvRow -Path $logs.'missing-libraries' -Row ([ordered]@{ WebUrl = $web.Url; Library = $library.Title; LibraryRootUrl = $library.RootFolderUrl; TargetLocalPath = $libraryRoot })
            }

            try {
                $items = @(Get-SPOLibraryItem -Library $library -PageSize $PageSize)
                $plan = @(Get-SPOLibraryItemPlan -Item $items -LibraryRootUrl $library.RootFolderUrl -LibraryLocalRoot $libraryRoot -MaxPathPartLength $MaxPathPartLength)
            }
            catch {
                $t.Errors++
                Write-SPOCsvRow -Path $logs.errors -Row ([ordered]@{ Stage = 'ListItems'; WebUrl = $web.Url; Library = $library.Title; Target = $library.RootFolderUrl; Error = $_.Exception.Message })
                continue
            }

            foreach ($entry in $plan) {
                $base = [ordered]@{ WebUrl = $web.Url; Library = $library.Title; FileRef = $entry.FileRef; TargetLocalPath = $entry.TargetPath }
                $comparison = Compare-SPOItemToLocal -PlanItem $entry @compareParams

                switch ($comparison.Status) {
                    'FolderPresent' {
                        $t.SourceFolders++
                    }
                    'FolderMissing' {
                        $t.SourceFolders++
                        $t.MissingFolders++
                        Write-SPOCsvRow -Path $logs.'missing-folders' -Row ([ordered]@{ WebUrl = $web.Url; Library = $library.Title; FolderRef = $entry.FileRef; TargetLocalPath = $entry.TargetPath })
                    }
                    'Present' {
                        $t.SourceFiles++
                        $t.PresentFiles++
                        $t.SourceBytes += [Math]::Max([long]0, $entry.Size)
                        $t.PresentBytes += [Math]::Max([long]0, $comparison.ActualSize)
                        if ($LogPresentFiles) {
                            Write-SPOCsvRow -Path $logs.'present-files' -Base $base -Row ([ordered]@{ ExpectedSizeBytes = $entry.Size; ActualSizeBytes = $comparison.ActualSize; MatchType = $comparison.MatchType; ExistingPath = $comparison.ExistingPath })
                        }
                    }
                    'Missing' {
                        $t.SourceFiles++
                        $t.MissingFiles++
                        $t.SourceBytes += [Math]::Max([long]0, $entry.Size)
                        $t.MissingBytes += [Math]::Max([long]0, $entry.Size)
                        Write-SPOCsvRow -Path $logs.'missing-files' -Base $base -Row ([ordered]@{ ExpectedSizeBytes = $entry.Size; Reason = 'NotFoundLocally' })
                    }
                    'SizeMismatch' {
                        $t.SourceFiles++
                        $t.SizeMismatches++
                        $t.SourceBytes += [Math]::Max([long]0, $entry.Size)
                        $t.MismatchExpectedBytes += [Math]::Max([long]0, $entry.Size)
                        $t.MismatchActualBytes += [Math]::Max([long]0, $comparison.ActualSize)
                        Write-SPOCsvRow -Path $logs.'size-mismatches' -Base $base -Row ([ordered]@{
                                ExistingPath = $comparison.ExistingPath; ExpectedSizeBytes = $entry.Size; ActualSizeBytes = $comparison.ActualSize
                                SizeDeltaBytes = $comparison.DeltaBytes; SizeDelta = (Format-SPOByteSize -Bytes $comparison.DeltaBytes); MatchType = $comparison.MatchType
                            })
                    }
                }
            }
        }
    }

    Write-SPOActivity -Path $logs.activity -Message 'Audit finished.'
    Write-SPOCsvRow -Path $logs.summary -Row $t

    $summary = [ordered]@{ PSTypeName = 'SPOExport.AuditSummary'; Operation = 'Audit' }
    foreach ($key in $t.Keys) {
        $summary[$key] = $t[$key]
    }

    $summary['FileCoveragePercent'] = if ($t.SourceFiles -gt 0) { [Math]::Round(100.0 * $t.PresentFiles / $t.SourceFiles, 2) } else { 100.0 }
    $summary['MissingFilesCsv'] = $logs.'missing-files'
    $summary['SizeMismatchCsv'] = $logs.'size-mismatches'
    $summary['MissingFoldersCsv'] = $logs.'missing-folders'
    $summary['MissingLibrariesCsv'] = $logs.'missing-libraries'
    [pscustomobject]$summary
}
