# Size verification, approximate-name matching, and resume/audit decisions.

function Get-SPOLocalFileLength {
    <#
    .SYNOPSIS
        Returns the length of a local file, or -1 when it does not exist.
    .PARAMETER Path
        Local file path.
    .EXAMPLE
        Get-SPOLocalFileLength -Path 'D:\Export\a.txt'
    .NOTES
        Uses System.IO so wildcard characters in names are not interpreted.
    #>
    [CmdletBinding()]
    [OutputType([long])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Path
    )

    if ([string]::IsNullOrWhiteSpace($Path) -or -not [System.IO.File]::Exists($Path)) {
        return [long]-1
    }

    return [long]([System.IO.FileInfo]::new($Path)).Length
}

function Test-SPOSizeMatch {
    <#
    .SYNOPSIS
        Decides whether a local file size matches the SharePoint size.
    .DESCRIPTION
        - Exact match: always true.
        - Unknown expected size (negative): true, because there is nothing to compare;
          callers log the reason.
        - Missing local file (negative actual size): false.
        - Small files (expected size up to ToleranceMaxSizeBytes) may differ by up to
          ToleranceBytes. SharePoint can report slightly different sizes for small
          Office and system files. Larger files must match exactly.
    .PARAMETER ExpectedSize
        Size reported by SharePoint, or -1 when unknown.
    .PARAMETER ActualSize
        Local size, or -1 when the file does not exist.
    .PARAMETER ToleranceBytes
        Allowed absolute difference for small files. 0 disables the tolerance.
    .PARAMETER ToleranceMaxSizeBytes
        Largest expected size to which the tolerance applies.
    .EXAMPLE
        Test-SPOSizeMatch -ExpectedSize 20480 -ActualSize 20100
    .NOTES
        Default tolerance: 4096 bytes for files up to 1 MB.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [long]$ExpectedSize,

        [Parameter(Mandatory)]
        [long]$ActualSize,

        [Parameter()]
        [ValidateRange(0, [long]::MaxValue)]
        [long]$ToleranceBytes = 4096,

        [Parameter()]
        [ValidateRange(0, [long]::MaxValue)]
        [long]$ToleranceMaxSizeBytes = 1MB
    )

    if ($ActualSize -lt 0) {
        return $false
    }

    if ($ExpectedSize -lt 0 -or $ActualSize -eq $ExpectedSize) {
        return $true
    }

    $delta = [Math]::Abs($ExpectedSize - $ActualSize)
    return ($ExpectedSize -le $ToleranceMaxSizeBytes -and $delta -le $ToleranceBytes)
}

function Format-SPOByteSize {
    <#
    .SYNOPSIS
        Formats a byte count (possibly negative) as a readable string.
    .PARAMETER Bytes
        Byte count.
    .EXAMPLE
        Format-SPOByteSize -Bytes 75000
        Returns '73.24 KB'.
    .NOTES
        Uses the invariant culture so CSV output is stable.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [long]$Bytes
    )

    $abs = [Math]::Abs($Bytes)
    $culture = [System.Globalization.CultureInfo]::InvariantCulture

    if ($abs -ge 1GB) { return ($Bytes / 1GB).ToString('0.00', $culture) + ' GB' }
    if ($abs -ge 1MB) { return ($Bytes / 1MB).ToString('0.00', $culture) + ' MB' }
    if ($abs -ge 1KB) { return ($Bytes / 1KB).ToString('0.00', $culture) + ' KB' }
    return "$Bytes bytes"
}

function Find-SPOApproxLocalFile {
    <#
    .SYNOPSIS
        Looks for a file saved earlier under a different (truncated or older) name.
    .DESCRIPTION
        Searches the target's folder for other files with the same extension whose
        name starts with the first PrefixLength characters of the target base name.
        A candidate counts only when its size matches the expected size (see
        Test-SPOSizeMatch). Unknown expected sizes never match approximately.
        Returns the candidate's full path, or $null.
    .PARAMETER TargetPath
        The canonical local path for the file.
    .PARAMETER ExpectedSize
        SharePoint size in bytes.
    .PARAMETER PrefixLength
        Number of leading base-name characters that must match.
    .PARAMETER ToleranceBytes
        See Test-SPOSizeMatch.
    .PARAMETER ToleranceMaxSizeBytes
        See Test-SPOSizeMatch.
    .EXAMPLE
        Find-SPOApproxLocalFile -TargetPath 'D:\Export\Lib\Long name_1a2b3c4d.pdf' -ExpectedSize 1024
    .NOTES
        Useful when an export folder already holds files saved with different name truncation.
        Disabled by default in the public functions.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$TargetPath,

        [Parameter(Mandatory)]
        [long]$ExpectedSize,

        [Parameter()]
        [ValidateRange(8, 255)]
        [int]$PrefixLength = 60,

        [Parameter()]
        [long]$ToleranceBytes = 4096,

        [Parameter()]
        [long]$ToleranceMaxSizeBytes = 1MB
    )

    if ($ExpectedSize -lt 0) {
        return $null
    }

    $folder = [System.IO.Path]::GetDirectoryName($TargetPath)
    if ([string]::IsNullOrWhiteSpace($folder) -or -not [System.IO.Directory]::Exists($folder)) {
        return $null
    }

    $fileName = [System.IO.Path]::GetFileName($TargetPath)
    $extension = [System.IO.Path]::GetExtension($fileName)
    $baseName = [System.IO.Path]::GetFileNameWithoutExtension($fileName)
    if ([string]::IsNullOrWhiteSpace($baseName)) {
        return $null
    }

    $prefix = $baseName.Substring(0, [Math]::Min($PrefixLength, $baseName.Length))

    try {
        foreach ($candidatePath in [System.IO.Directory]::EnumerateFiles($folder)) {
            $candidate = [System.IO.FileInfo]::new($candidatePath)
            if ($candidate.Name.Equals($fileName, [System.StringComparison]::OrdinalIgnoreCase)) {
                continue
            }

            if (-not $candidate.Extension.Equals($extension, [System.StringComparison]::OrdinalIgnoreCase)) {
                continue
            }

            if (-not $candidate.Name.StartsWith($prefix, [System.StringComparison]::OrdinalIgnoreCase)) {
                continue
            }

            $sizeParams = @{
                ExpectedSize          = $ExpectedSize
                ActualSize            = $candidate.Length
                ToleranceBytes        = $ToleranceBytes
                ToleranceMaxSizeBytes = $ToleranceMaxSizeBytes
            }
            if (Test-SPOSizeMatch @sizeParams) {
                return $candidate.FullName
            }
        }
    }
    catch {
        Write-Verbose "Approximate match scan failed in '$folder': $($_.Exception.Message)"
    }

    return $null
}

function Get-SPOResumeAction {
    <#
    .SYNOPSIS
        Decides what the export should do with one file on a resumed run.
    .DESCRIPTION
        Returns an object with:
          Action        Skip | Download | SkipMismatch
          Reason        ExactPathPresent | ExactPathSizeUnknown | ExactPathSizeMismatch |
                        ApproximateNamePresent | Missing
          ExistingPath  Local file that was found, if any
          ExistingSize  Its size, or -1
        Rules:
          1. The canonical path exists and the size matches: Skip.
          2. It exists with a different size: Download when RedownloadSizeMismatch is
             set, otherwise SkipMismatch (logged for the repair pass).
          3. It does not exist and ApproximateMatch is set and an earlier-named file
             with a matching size exists: Skip.
          4. Otherwise: Download.
    .PARAMETER TargetPath
        Canonical local path.
    .PARAMETER ExpectedSize
        SharePoint size, or -1 when unknown.
    .PARAMETER RedownloadSizeMismatch
        Re-download files whose local size differs.
    .PARAMETER ApproximateMatch
        Accept earlier-named files (see Find-SPOApproxLocalFile).
    .PARAMETER ToleranceBytes
        See Test-SPOSizeMatch.
    .PARAMETER ToleranceMaxSizeBytes
        See Test-SPOSizeMatch.
    .EXAMPLE
        Get-SPOResumeAction -TargetPath 'D:\Export\Lib\a.pdf' -ExpectedSize 2048
    .NOTES
        Pure decision logic apart from reading the local file system.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$TargetPath,

        [Parameter(Mandatory)]
        [long]$ExpectedSize,

        [Parameter()]
        [switch]$RedownloadSizeMismatch,

        [Parameter()]
        [switch]$ApproximateMatch,

        [Parameter()]
        [long]$ToleranceBytes = 4096,

        [Parameter()]
        [long]$ToleranceMaxSizeBytes = 1MB
    )

    $tolerance = @{ ToleranceBytes = $ToleranceBytes; ToleranceMaxSizeBytes = $ToleranceMaxSizeBytes }
    $existingSize = Get-SPOLocalFileLength -Path $TargetPath

    if ($existingSize -ge 0) {
        if (Test-SPOSizeMatch -ExpectedSize $ExpectedSize -ActualSize $existingSize @tolerance) {
            $reason = if ($ExpectedSize -lt 0) { 'ExactPathSizeUnknown' } else { 'ExactPathPresent' }
            return [pscustomobject]@{ Action = 'Skip'; Reason = $reason; ExistingPath = $TargetPath; ExistingSize = $existingSize }
        }

        $action = if ($RedownloadSizeMismatch) { 'Download' } else { 'SkipMismatch' }
        return [pscustomobject]@{ Action = $action; Reason = 'ExactPathSizeMismatch'; ExistingPath = $TargetPath; ExistingSize = $existingSize }
    }

    if ($ApproximateMatch) {
        $approx = Find-SPOApproxLocalFile -TargetPath $TargetPath -ExpectedSize $ExpectedSize @tolerance
        if ($approx) {
            return [pscustomobject]@{ Action = 'Skip'; Reason = 'ApproximateNamePresent'; ExistingPath = $approx; ExistingSize = (Get-SPOLocalFileLength -Path $approx) }
        }
    }

    return [pscustomobject]@{ Action = 'Download'; Reason = 'Missing'; ExistingPath = $null; ExistingSize = [long]-1 }
}

function Compare-SPOItemToLocal {
    <#
    .SYNOPSIS
        Compares one planned SharePoint item with the local export (audit logic).
    .DESCRIPTION
        Returns an object with Status (FolderPresent, FolderMissing, Present, Missing,
        SizeMismatch), MatchType (ExactPath, ApproximateName, or ''), ExistingPath,
        ActualSize and DeltaBytes (expected minus actual).
    .PARAMETER PlanItem
        An item produced by Get-SPOLibraryItemPlan (IsFolder, TargetPath, Size).
    .PARAMETER ApproximateMatch
        Accept earlier-named files with a matching size.
    .PARAMETER ToleranceBytes
        See Test-SPOSizeMatch.
    .PARAMETER ToleranceMaxSizeBytes
        See Test-SPOSizeMatch.
    .EXAMPLE
        Compare-SPOItemToLocal -PlanItem $item
    .NOTES
        Read-only.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$PlanItem,

        [Parameter()]
        [switch]$ApproximateMatch,

        [Parameter()]
        [long]$ToleranceBytes = 4096,

        [Parameter()]
        [long]$ToleranceMaxSizeBytes = 1MB
    )

    if ($PlanItem.IsFolder) {
        $status = if ([System.IO.Directory]::Exists($PlanItem.TargetPath)) { 'FolderPresent' } else { 'FolderMissing' }
        return [pscustomobject]@{ Status = $status; MatchType = ''; ExistingPath = $null; ActualSize = [long]-1; DeltaBytes = [long]0 }
    }

    $tolerance = @{ ToleranceBytes = $ToleranceBytes; ToleranceMaxSizeBytes = $ToleranceMaxSizeBytes }
    $expected = [long]$PlanItem.Size
    $actual = Get-SPOLocalFileLength -Path $PlanItem.TargetPath

    if ($actual -ge 0) {
        $delta = if ($expected -ge 0) { $expected - $actual } else { [long]0 }
        $status = if (Test-SPOSizeMatch -ExpectedSize $expected -ActualSize $actual @tolerance) { 'Present' } else { 'SizeMismatch' }
        return [pscustomobject]@{ Status = $status; MatchType = 'ExactPath'; ExistingPath = $PlanItem.TargetPath; ActualSize = $actual; DeltaBytes = $delta }
    }

    if ($ApproximateMatch) {
        $approx = Find-SPOApproxLocalFile -TargetPath $PlanItem.TargetPath -ExpectedSize $expected @tolerance
        if ($approx) {
            $approxSize = Get-SPOLocalFileLength -Path $approx
            return [pscustomobject]@{ Status = 'Present'; MatchType = 'ApproximateName'; ExistingPath = $approx; ActualSize = $approxSize; DeltaBytes = ($expected - $approxSize) }
        }
    }

    return [pscustomobject]@{ Status = 'Missing'; MatchType = ''; ExistingPath = $null; ActualSize = [long]-1; DeltaBytes = $expected }
}
