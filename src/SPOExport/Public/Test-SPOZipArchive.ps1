function Test-SPOZipArchive {
    <#
    .SYNOPSIS
        Tests whether a ZIP file is structurally valid.
    .DESCRIPTION
        Methods:
          DotNet    Opens the archive with System.IO.Compression and enumerates the
                    central directory. Catches truncated files (the central directory
                    sits at the end of a ZIP), which is the typical failure of an
                    interrupted or short download. With -Deep, every entry is also
                    decompressed to a null stream, which catches damaged data inside
                    the archive. Deep testing reads the whole archive and is slow for
                    large files.
          SevenZip  Runs '7z t' (full integrity test with CRC checks). Requires 7-Zip.
          Auto      SevenZip when -SevenZipPath is given or 7-Zip is installed in its
                    standard Windows location, otherwise DotNet. PATH is not searched,
                    so a writable PATH entry cannot substitute another program.
        Returns Path, Valid, Method, EntryCount, SizeBytes and Error.
    .PARAMETER Path
        ZIP file path.
    .PARAMETER Method
        Auto, DotNet or SevenZip.
    .PARAMETER SevenZipPath
        Path to 7z/7z.exe. Default: the standard Windows location (Program Files\7-Zip).
        On Linux or macOS, pass it explicitly (for example /usr/bin/7z).
    .PARAMETER Deep
        DotNet method only: decompress every entry.
    .EXAMPLE
        Test-SPOZipArchive -Path 'D:\SPOExport\Site\Docs\archive.zip' -Method DotNet -Deep
    .NOTES
        Encrypted entries cannot be decompressed by .NET; use SevenZip for those.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ValueFromPipeline, ValueFromPipelineByPropertyName)]
        [Alias('FullName')]
        [ValidateNotNullOrEmpty()]
        [string]$Path,

        [Parameter()]
        [ValidateSet('Auto', 'DotNet', 'SevenZip')]
        [string]$Method = 'Auto',

        [Parameter()]
        [string]$SevenZipPath,

        [Parameter()]
        [switch]$Deep
    )

    begin {
        Set-StrictMode -Version Latest
        Add-Type -AssemblyName 'System.IO.Compression', 'System.IO.Compression.FileSystem'

        if (-not $SevenZipPath -and $Method -ne 'DotNet') {
            if ($env:ProgramFiles) {
                $candidate = Join-Path -Path $env:ProgramFiles -ChildPath '7-Zip\7z.exe'
                if (Test-Path -LiteralPath $candidate -PathType Leaf) {
                    $SevenZipPath = $candidate
                }
            }
        }

        $resolvedMethod = switch ($Method) {
            'Auto' { if ($SevenZipPath) { 'SevenZip' } else { 'DotNet' } }
            default { $Method }
        }

        if ($resolvedMethod -eq 'SevenZip' -and -not ($SevenZipPath -and (Test-Path -LiteralPath $SevenZipPath -PathType Leaf))) {
            throw '7-Zip was not found. Specify -SevenZipPath or use -Method DotNet.'
        }

        if ($resolvedMethod -eq 'SevenZip') {
            Write-Verbose "Using 7-Zip at $SevenZipPath"
        }
    }

    process {
        $result = [pscustomobject]@{
            Path       = $Path
            Valid      = $false
            Method     = $resolvedMethod
            EntryCount = 0
            SizeBytes  = Get-SPOLocalFileLength -Path $Path
            Error      = ''
        }

        if ($result.SizeBytes -lt 0) {
            $result.Error = 'File not found.'
            return $result
        }

        if ($resolvedMethod -eq 'SevenZip') {
            try {
                $output = & $SevenZipPath 't' '-bd' '--' $Path 2>&1
                if ($LASTEXITCODE -eq 0) {
                    $result.Valid = $true
                }
                else {
                    $result.Error = "7-Zip exit code ${LASTEXITCODE}: " + (($output | Select-Object -Last 5) -join ' ')
                }
            }
            catch {
                $result.Error = $_.Exception.Message
            }

            return $result
        }

        $archive = $null
        try {
            $archive = [System.IO.Compression.ZipFile]::OpenRead($Path)
            $count = 0
            $buffer = [byte[]]::new(81920)

            foreach ($entry in $archive.Entries) {
                $count++
                if ($Deep -and $entry.Length -gt 0) {
                    $stream = $entry.Open()
                    try {
                        # Decompress only; content is discarded.
                        do {
                            $read = $stream.Read($buffer, 0, $buffer.Length)
                        } while ($read -gt 0)
                    }
                    finally {
                        $stream.Dispose()
                    }
                }
            }

            $result.EntryCount = $count
            $result.Valid = $true
        }
        catch {
            $result.Error = $_.Exception.Message
        }
        finally {
            if ($archive) {
                $archive.Dispose()
            }
        }

        return $result
    }
}
