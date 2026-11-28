# Path building and filename sanitization.
#
# Every tool in the module (export, audit, repair) computes local paths with these
# functions, so a file always maps to the same local path no matter which tool asks.

$script:SPOReservedDeviceNames = @(
    'CON', 'PRN', 'AUX', 'NUL',
    'COM1', 'COM2', 'COM3', 'COM4', 'COM5', 'COM6', 'COM7', 'COM8', 'COM9',
    'LPT1', 'LPT2', 'LPT3', 'LPT4', 'LPT5', 'LPT6', 'LPT7', 'LPT8', 'LPT9'
)

# Windows-invalid characters, control characters, and characters that caused trouble
# with PowerShell wildcards or URL handling during exports (# % [ ] { } ~).
$script:SPOUnsafeCharPattern = '[\x00-\x1F\\/:*?"<>|#%\[\]{}~]'

# Extensions longer than this (including the dot) are not preserved on truncation.
$script:SPOMaxPreservedExtensionLength = 10

function Get-SPOShortHash {
    <#
    .SYNOPSIS
        Returns a short, stable hexadecimal hash of a string.
    .DESCRIPTION
        Computes SHA-256 over the UTF-8 bytes of the input and returns the first
        four bytes as eight lowercase hex characters. Used to keep truncated or
        de-duplicated names unique and deterministic between runs.
    .PARAMETER InputText
        Text to hash. Null or empty input returns '00000000'.
    .EXAMPLE
        Get-SPOShortHash -InputText 'Quarterly Report.docx'
    .NOTES
        Not a security control; only used for naming.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$InputText
    )

    if ([string]::IsNullOrEmpty($InputText)) {
        return '00000000'
    }

    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        $hashBytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($InputText))
    }
    finally {
        $sha.Dispose()
    }

    return (($hashBytes[0..3] | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Add-SPOHashSuffix {
    <#
    .SYNOPSIS
        Appends a hash suffix to an already-safe name while keeping its extension.
    .DESCRIPTION
        Produces '<base>_<hash><ext>' and trims <base> so the result fits MaxLength.
        The hash is computed from OriginalName, so different source names always get
        different suffixes.
    .PARAMETER SafeName
        A name already passed through ConvertTo-SPOSafePathPart.
    .PARAMETER OriginalName
        The original SharePoint name used as hash input.
    .PARAMETER MaxLength
        Maximum length of the returned name.
    .EXAMPLE
        Add-SPOHashSuffix -SafeName 'a_b.txt' -OriginalName 'a#b.txt' -MaxLength 80
    .NOTES
        Internal helper.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$SafeName,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$OriginalName,

        [Parameter()]
        [ValidateRange(32, 255)]
        [int]$MaxLength = 80
    )

    $extension = [System.IO.Path]::GetExtension($SafeName)
    if ($extension.Length -gt $script:SPOMaxPreservedExtensionLength -or $extension -match '\s') {
        $extension = ''
    }

    $base = $SafeName.Substring(0, $SafeName.Length - $extension.Length)
    $suffix = '_' + (Get-SPOShortHash -InputText $OriginalName) + $extension
    $baseLength = [Math]::Max(1, $MaxLength - $suffix.Length)

    if ($base.Length -gt $baseLength) {
        $base = $base.Substring(0, $baseLength)
    }

    $base = $base.TrimEnd('.', ' ')
    if ($base.Length -eq 0) {
        $base = '_'
    }

    return "$base$suffix"
}

function ConvertTo-SPOSafePathPart {
    <#
    .SYNOPSIS
        Converts one SharePoint name (file or folder) into a safe local path segment.
    .DESCRIPTION
        - Replaces Windows-invalid characters, control characters and # % [ ] { } ~ with '_'.
        - Collapses whitespace and trims leading/trailing spaces and trailing dots.
        - Prefixes Windows reserved device names (CON, NUL, COM1, also CON.txt) with '_'.
        - Truncates names longer than MaxLength and appends a hash of the ORIGINAL name,
          preserving a short file extension, so truncated names stay unique and stable.
        - Returns '_blank' for names that are empty after cleanup.
        The input is not URL-decoded: SharePoint FileLeafRef and FileRef values are
        already decoded, and decoding again corrupts names that contain a literal
        '%20' or '+'.
    .PARAMETER Name
        The SharePoint file or folder name.
    .PARAMETER MaxLength
        Maximum length of the returned segment (32 to 255). Default 80.
    .EXAMPLE
        ConvertTo-SPOSafePathPart -Name 'Budget: Q1/Q2 [draft].xlsx'
        Returns 'Budget_ Q1_Q2 _draft_.xlsx'.
    .NOTES
        Different source names can map to the same safe name (for example 'a#b' and
        'a%b'). Get-SPOLibraryItemPlan resolves those collisions for files.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory, ValueFromPipeline)]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Name,

        [Parameter()]
        [ValidateRange(32, 255)]
        [int]$MaxLength = 80
    )

    process {
        if ([string]::IsNullOrWhiteSpace($Name)) {
            return '_blank'
        }

        $safe = $Name -replace $script:SPOUnsafeCharPattern, '_'
        $safe = ($safe -replace '\s+', ' ').Trim().TrimEnd('.', ' ')

        if ([string]::IsNullOrWhiteSpace($safe)) {
            return '_blank'
        }

        $stem = $safe.Split('.')[0].Trim()
        if ($script:SPOReservedDeviceNames -contains $stem.ToUpperInvariant()) {
            $safe = "_$safe"
        }

        if ($safe.Length -gt $MaxLength) {
            $safe = Add-SPOHashSuffix -SafeName $safe -OriginalName $Name -MaxLength $MaxLength
        }

        return $safe
    }
}

function ConvertTo-SPONormalizedPath {
    <#
    .SYNOPSIS
        Normalizes a SharePoint server-relative path.
    .DESCRIPTION
        Converts backslashes to forward slashes and collapses repeated slashes.
        Does not URL-decode (see ConvertTo-SPOSafePathPart).
    .PARAMETER Path
        Server-relative path such as '/sites/hr/Shared Documents/a.docx'.
    .EXAMPLE
        ConvertTo-SPONormalizedPath -Path '/sites//hr\Docs/'
    .NOTES
        Internal helper.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return ''
    }

    return (($Path -replace '\\', '/') -replace '/{2,}', '/')
}

function Get-SPORelativeLibraryPath {
    <#
    .SYNOPSIS
        Returns an item's path relative to its library root folder.
    .DESCRIPTION
        Strips the library root (for example '/sites/hr/Shared Documents') from the
        item's FileRef. The comparison is case-insensitive and respects path segment
        boundaries. Returns '' for the library root itself.
    .PARAMETER FileRef
        Server-relative path of the item.
    .PARAMETER LibraryRootUrl
        Server-relative URL of the library root folder.
    .EXAMPLE
        Get-SPORelativeLibraryPath -FileRef '/sites/hr/Docs/A/b.txt' -LibraryRootUrl '/sites/hr/Docs'
        Returns 'A/b.txt'.
    .NOTES
        Internal helper.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$FileRef,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$LibraryRootUrl
    )

    $file = ConvertTo-SPONormalizedPath -Path $FileRef
    $root = (ConvertTo-SPONormalizedPath -Path $LibraryRootUrl).TrimEnd('/')

    if ($root.Length -gt 0) {
        if ($file.Equals($root, [System.StringComparison]::OrdinalIgnoreCase)) {
            return ''
        }

        if ($file.StartsWith("$root/", [System.StringComparison]::OrdinalIgnoreCase)) {
            return $file.Substring($root.Length + 1).Trim('/')
        }
    }

    return $file.Trim('/')
}

function Get-SPOLocalItemPath {
    <#
    .SYNOPSIS
        Builds the local path for a library-relative SharePoint path.
    .DESCRIPTION
        Sanitizes each segment of RelativePath with ConvertTo-SPOSafePathPart and
        combines them under LibraryLocalRoot.
    .PARAMETER LibraryLocalRoot
        Local folder that represents the library.
    .PARAMETER RelativePath
        Path relative to the library root, using '/' separators.
    .PARAMETER MaxPathPartLength
        Maximum length of each segment.
    .EXAMPLE
        Get-SPOLocalItemPath -LibraryLocalRoot 'D:\Export\Site\Documents' -RelativePath 'Finance/Q1: plan.xlsx'
    .NOTES
        Internal helper.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [string]$LibraryLocalRoot,

        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$RelativePath,

        [Parameter()]
        [ValidateRange(32, 255)]
        [int]$MaxPathPartLength = 80
    )

    $combined = $LibraryLocalRoot
    foreach ($part in ((ConvertTo-SPONormalizedPath -Path $RelativePath) -split '/')) {
        if (-not [string]::IsNullOrWhiteSpace($part)) {
            $combined = [System.IO.Path]::Combine($combined, (ConvertTo-SPOSafePathPart -Name $part -MaxLength $MaxPathPartLength))
        }
    }

    return $combined
}

function Get-SPOWebFolderName {
    <#
    .SYNOPSIS
        Returns the local folder name for a SharePoint web (site or subsite).
    .DESCRIPTION
        Format: '<Web title> - <host><server-relative path with / replaced by _>',
        sanitized as one segment. Including the URL keeps webs with identical titles
        apart; including the title keeps the folder readable.
    .PARAMETER Title
        Web title. Falls back to the host name when empty.
    .PARAMETER Url
        Absolute web URL.
    .PARAMETER MaxLength
        Maximum folder name length.
    .EXAMPLE
        Get-SPOWebFolderName -Title 'HR' -Url 'https://contoso.sharepoint.com/sites/hr'
        Returns 'HR - contoso.sharepoint.com_sites_hr'.
    .NOTES
        A web renamed between export and audit gets a different folder name.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Title,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Url,

        [Parameter()]
        [ValidateRange(32, 255)]
        [int]$MaxLength = 80
    )

    $uri = [Uri]$Url
    $pathPart = $uri.AbsolutePath.Trim('/') -replace '/', '_'
    $hostPart = if ($pathPart) { "$($uri.Host)_$pathPart" } else { $uri.Host }
    $titlePart = if ([string]::IsNullOrWhiteSpace($Title)) { $uri.Host } else { $Title }

    return (ConvertTo-SPOSafePathPart -Name "$titlePart - $hostPart" -MaxLength $MaxLength)
}

function Get-SPODownloadUrlCandidate {
    <#
    .SYNOPSIS
        Returns the URL variants to try when downloading a file with Get-PnPFile.
    .DESCRIPTION
        Names that contain '%' or '#' fail with a plain server-relative URL. The
        variants are tried in order: as-is, with '%' and '#' encoded, with only '#'
        encoded, and URL-decoded (only when that differs).
    .PARAMETER FileRef
        Server-relative file path.
    .EXAMPLE
        Get-SPODownloadUrlCandidate -FileRef '/sites/a/Docs/100% #1.pdf'
    .NOTES
        Internal helper.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$FileRef
    )

    $candidates = [System.Collections.Generic.List[string]]::new()
    $candidates.Add($FileRef)
    $candidates.Add($FileRef.Replace('%', '%25').Replace('#', '%23'))
    $candidates.Add($FileRef.Replace('#', '%23'))

    try {
        $decoded = [System.Uri]::UnescapeDataString($FileRef)
        $candidates.Add($decoded)
    }
    catch {
        Write-Verbose "Could not URL-decode '$FileRef': $($_.Exception.Message)"
    }

    $seen = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    return [string[]]@($candidates | Where-Object { $seen.Add($_) })
}

function Test-SPOPathUnderPrefix {
    <#
    .SYNOPSIS
        Tests whether a server-relative path equals or lies under any of the prefixes.
    .DESCRIPTION
        Case-insensitive, segment-aware: '/a/b' matches '/a/b' and '/a/b/c.txt' but
        not '/a/bc.txt'.
    .PARAMETER Path
        Server-relative path to test.
    .PARAMETER Prefix
        One or more server-relative folder paths.
    .EXAMPLE
        Test-SPOPathUnderPrefix -Path '/sites/a/Docs/Old/x.pst' -Prefix '/sites/a/Docs/Old'
    .NOTES
        Used by the export skip list.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Path,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [string[]]$Prefix
    )

    if ([string]::IsNullOrWhiteSpace($Path) -or -not $Prefix) {
        return $false
    }

    $normalizedPath = (ConvertTo-SPONormalizedPath -Path $Path).TrimEnd('/')
    foreach ($item in $Prefix) {
        if ([string]::IsNullOrWhiteSpace($item)) {
            continue
        }

        $normalizedPrefix = (ConvertTo-SPONormalizedPath -Path $item).TrimEnd('/')
        if ($normalizedPath.Equals($normalizedPrefix, [System.StringComparison]::OrdinalIgnoreCase) -or
            $normalizedPath.StartsWith("$normalizedPrefix/", [System.StringComparison]::OrdinalIgnoreCase)) {
            return $true
        }
    }

    return $false
}

function Test-SPOPathWithinRoot {
    <#
    .SYNOPSIS
        Tests whether a local path resolves to a location inside a root folder.
    .DESCRIPTION
        Resolves both paths to full paths and checks containment, so '..' segments
        cannot escape the root. Used to refuse writes outside the export root when
        target paths come from CSV input.
    .PARAMETER Path
        Local path to test.
    .PARAMETER Root
        Root folder.
    .EXAMPLE
        Test-SPOPathWithinRoot -Path 'D:\Export\a\b.txt' -Root 'D:\Export'
    .NOTES
        Comparison is case-insensitive.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyString()]
        [string]$Path,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Root
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $false
    }

    try {
        $fullPath = [System.IO.Path]::GetFullPath($Path)
        $fullRoot = [System.IO.Path]::GetFullPath($Root).TrimEnd([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    }
    catch {
        return $false
    }

    $rootWithSeparator = $fullRoot + [System.IO.Path]::DirectorySeparatorChar
    return $fullPath.StartsWith($rootWithSeparator, [System.StringComparison]::OrdinalIgnoreCase)
}

function Get-SPOLibraryKey {
    <#
    .SYNOPSIS
        Returns a normalized key for a web URL and library title pair.
    .PARAMETER WebUrl
        Absolute web URL.
    .PARAMETER LibraryTitle
        Library title.
    .EXAMPLE
        Get-SPOLibraryKey -WebUrl 'https://contoso.sharepoint.com/sites/a/' -LibraryTitle 'Documents'
    .NOTES
        Used to match libraries against earlier export logs.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$WebUrl,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$LibraryTitle
    )

    $web = if ($WebUrl) { $WebUrl.Trim().TrimEnd('/').ToLowerInvariant() } else { '' }
    $library = if ($LibraryTitle) { $LibraryTitle.Trim().ToLowerInvariant() } else { '' }
    return "$web|$library"
}
