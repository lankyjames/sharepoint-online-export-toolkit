function Invoke-SPOZipValidation {
    <#
    .SYNOPSIS
        Scans export folders for ZIP files and validates each one.
    .DESCRIPTION
        Finds every *.zip under the given paths, tests it with Test-SPOZipArchive and
        writes these CSV logs to LogRoot (prefix 'zip-'):
          valid     Valid archives (only with -LogValidZips)
          invalid   Invalid archives, enriched with WebUrl, Library, FileRef and
                    ExpectedSizeBytes when an audit CSV lists the same local path
          summary   Totals
        The invalid CSV can be passed to Invoke-SPOExportRepair -RedownloadCsv when it
        has been enriched (audit present-files, missing-files or size-mismatches CSVs
        given through -AuditCsv). Read-only for the export content.
    .PARAMETER Path
        Folders to scan (usually the export root).
    .PARAMETER LogRoot
        Folder for logs.
    .PARAMETER AuditCsv
        Audit CSVs used to look up SharePoint details by TargetLocalPath or ExistingPath.
    .PARAMETER Method
        Auto, DotNet or SevenZip (see Test-SPOZipArchive).
    .PARAMETER SevenZipPath
        Path to 7-Zip.
    .PARAMETER Deep
        DotNet method: decompress every entry.
    .PARAMETER LogValidZips
        Also log valid archives.
    .PARAMETER PassThru
        Output every test result in addition to the summary.
    .EXAMPLE
        Invoke-SPOZipValidation -Path 'D:\SPOExport' -LogRoot 'D:\SPOExport-Logs' -AuditCsv (Get-ChildItem 'D:\SPOExport-Logs\audit-present-files-*.csv').FullName
    .NOTES
        Does not need PnP.PowerShell.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string[]]$Path,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$LogRoot,

        [Parameter()]
        [string[]]$AuditCsv,

        [Parameter()]
        [ValidateSet('Auto', 'DotNet', 'SevenZip')]
        [string]$Method = 'Auto',

        [Parameter()]
        [string]$SevenZipPath,

        [Parameter()]
        [switch]$Deep,

        [Parameter()]
        [switch]$LogValidZips,

        [Parameter()]
        [switch]$PassThru
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    $logs = Initialize-SPOLogSet -LogRoot $LogRoot -Prefix 'zip' -Name 'valid', 'invalid', 'summary', 'activity'

    $lookup = @{}
    foreach ($csv in @($AuditCsv | Where-Object { $_ })) {
        if (-not (Test-Path -LiteralPath $csv -PathType Leaf)) {
            Write-Warning "Audit CSV not found: $csv"
            continue
        }

        foreach ($row in (Import-Csv -LiteralPath $csv)) {
            foreach ($column in @('TargetLocalPath', 'ExistingPath')) {
                $value = Get-SPORowValue -Row $row -Name $column
                if ($value -and -not $lookup.ContainsKey($value.ToUpperInvariant())) {
                    $lookup[$value.ToUpperInvariant()] = $row
                }
            }
        }
    }

    $testParams = @{ Method = $Method; Deep = [bool]$Deep }
    if ($SevenZipPath) {
        $testParams['SevenZipPath'] = $SevenZipPath
    }

    $zipFiles = foreach ($root in $Path) {
        if (Test-Path -LiteralPath $root -PathType Container) {
            Get-ChildItem -LiteralPath $root -Recurse -File -Filter '*.zip' -ErrorAction SilentlyContinue
        }
        else {
            Write-Warning "Scan path not found: $root"
        }
    }
    $zipFiles = @($zipFiles)

    $t = [ordered]@{ Scanned = 0; Valid = 0; Invalid = 0; TotalBytes = [long]0; InvalidBytes = [long]0 }

    foreach ($zip in $zipFiles) {
        $t.Scanned++
        $t.TotalBytes += $zip.Length
        Write-SPOActivity -Path $logs.activity -Message "Testing ZIP $($t.Scanned)/$($zipFiles.Count): $($zip.FullName)"
        Write-Progress -Activity 'Validating ZIP files' -Status $zip.Name -PercentComplete ([int](100 * $t.Scanned / $zipFiles.Count))

        $result = Test-SPOZipArchive -Path $zip.FullName @testParams

        if ($result.Valid) {
            $t.Valid++
            if ($LogValidZips) {
                Write-SPOCsvRow -Path $logs.valid -Row ([ordered]@{ LocalPath = $zip.FullName; SizeBytes = $zip.Length; EntryCount = $result.EntryCount; Method = $result.Method })
            }
        }
        else {
            $t.Invalid++
            $t.InvalidBytes += $zip.Length
            $audit = $lookup[$zip.FullName.ToUpperInvariant()]
            $get = { param([string[]]$Names) if ($audit) { Get-SPORowValue -Row $audit -Name $Names } else { '' } }
            Write-SPOCsvRow -Path $logs.invalid -Row ([ordered]@{
                    LocalPath = $zip.FullName; SizeBytes = $zip.Length; Method = $result.Method; Error = $result.Error
                    WebUrl = (& $get 'WebUrl'); Library = (& $get 'Library'); FileRef = (& $get 'FileRef')
                    ExpectedSizeBytes = (& $get 'ExpectedSizeBytes'); TargetLocalPath = $(if ($audit) { & $get 'TargetLocalPath' } else { $zip.FullName })
                })
        }

        if ($PassThru) {
            $result
        }
    }

    Write-Progress -Activity 'Validating ZIP files' -Completed
    Write-SPOActivity -Path $logs.activity -Message 'ZIP validation finished.'
    Write-SPOCsvRow -Path $logs.summary -Row $t

    $summary = [ordered]@{ PSTypeName = 'SPOExport.ZipSummary'; Operation = 'ZipValidation' }
    foreach ($key in $t.Keys) {
        $summary[$key] = $t[$key]
    }

    $summary['InvalidCsv'] = $logs.invalid
    [pscustomobject]$summary
}
