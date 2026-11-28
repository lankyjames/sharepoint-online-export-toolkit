# CSV logging and CSV input helpers.
#
# Log writes are explicitly excluded from -WhatIf (-WhatIf:$false) so a preview run
# still produces its plan and log files under LogRoot. Log files never touch the
# export content or SharePoint.

function Initialize-SPOLogSet {
    <#
    .SYNOPSIS
        Creates the log folder and returns time-stamped log file paths.
    .DESCRIPTION
        Returns a hashtable that maps each requested name to
        '<LogRoot>/<Prefix>-<name>-<yyyyMMdd-HHmmss>.<csv|log>'. Names ending in
        'Activity' get a .log extension. The files are created on first write.
    .PARAMETER LogRoot
        Folder for log files. Created if missing.
    .PARAMETER Prefix
        Prefix that identifies the tool, for example 'export' or 'audit'.
    .PARAMETER Name
        Logical log names, for example 'success', 'errors'.
    .EXAMPLE
        $logs = Initialize-SPOLogSet -LogRoot 'D:\Logs' -Prefix 'export' -Name 'success', 'errors', 'activity'
    .NOTES
        Internal helper.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$LogRoot,

        [Parameter(Mandatory)]
        [ValidatePattern('^[a-z0-9-]+$')]
        [string]$Prefix,

        [Parameter(Mandatory)]
        [string[]]$Name
    )

    $null = New-Item -ItemType Directory -Path $LogRoot -Force -WhatIf:$false -Confirm:$false
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $set = @{ RunStamp = $stamp; LogRoot = $LogRoot }

    foreach ($item in $Name) {
        $extension = if ($item -like '*activity') { 'log' } else { 'csv' }
        $set[$item] = Join-Path -Path $LogRoot -ChildPath "$Prefix-$item-$stamp.$extension"
    }

    return $set
}

function Write-SPOCsvRow {
    <#
    .SYNOPSIS
        Appends one row to a CSV log file.
    .DESCRIPTION
        Adds a Timestamp column first, then the given ordered values. Export-Csv
        writes the header when the file does not exist yet and handles quoting.
    .PARAMETER Path
        CSV file path.
    .PARAMETER Base
        Optional ordered dictionary of leading columns, written before Row.
    .PARAMETER Row
        Ordered dictionary of column names and values.
    .EXAMPLE
        Write-SPOCsvRow -Path $logs.errors -Row ([ordered]@{ WebUrl = $url; Error = 'x' })
    .NOTES
        Not affected by -WhatIf.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Path,

        [Parameter()]
        [System.Collections.IDictionary]$Base,

        [Parameter(Mandatory)]
        [System.Collections.IDictionary]$Row
    )

    $record = [ordered]@{ Timestamp = (Get-Date -Format 's') }
    foreach ($source in @($Base, $Row)) {
        if ($null -eq $source) {
            continue
        }

        foreach ($key in $source.Keys) {
            $record[$key] = $source[$key]
        }
    }

    [pscustomobject]$record | Export-Csv -LiteralPath $Path -Append -NoTypeInformation -Encoding utf8 -WhatIf:$false -Confirm:$false
}

function Write-SPOActivity {
    <#
    .SYNOPSIS
        Records the current activity in a single-line status file and the verbose stream.
    .DESCRIPTION
        The activity file is overwritten on every call. When a run appears stuck,
        reading this file shows the exact item that was being processed.
    .PARAMETER Path
        Activity file path. When empty, only Write-Verbose is used.
    .PARAMETER Message
        Activity description.
    .EXAMPLE
        Write-SPOActivity -Path $logs.activity -Message 'Downloading /sites/a/Docs/x.pdf'
    .NOTES
        Not affected by -WhatIf.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Path,

        [Parameter(Mandatory)]
        [string]$Message
    )

    Write-Verbose $Message
    if (-not [string]::IsNullOrWhiteSpace($Path)) {
        Set-Content -LiteralPath $Path -Value "$(Get-Date -Format 's') - $Message" -Encoding utf8 -WhatIf:$false -Confirm:$false
    }
}

function Get-SPORowValue {
    <#
    .SYNOPSIS
        Returns the first non-empty value among several possible CSV column names.
    .PARAMETER Row
        A row from Import-Csv.
    .PARAMETER Name
        Candidate column names, in order of preference.
    .EXAMPLE
        Get-SPORowValue -Row $row -Name 'FileRef', 'ServerRelativeUrl'
    .NOTES
        Safe under Set-StrictMode when a column does not exist.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)]
        [psobject]$Row,

        [Parameter(Mandatory)]
        [string[]]$Name
    )

    foreach ($column in $Name) {
        $property = $Row.PSObject.Properties[$column]
        if ($property -and -not [string]::IsNullOrWhiteSpace([string]$property.Value)) {
            return ([string]$property.Value).Trim()
        }
    }

    return ''
}

function ConvertTo-SPOSize {
    <#
    .SYNOPSIS
        Parses a size value from CSV input; returns -1 when empty or invalid.
    .PARAMETER Value
        Raw value, for example '1,024' or '2048'.
    .EXAMPLE
        ConvertTo-SPOSize -Value '1,024'
    .NOTES
        Internal helper.
    #>
    [CmdletBinding()]
    [OutputType([long])]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Value
    )

    $parsed = [long]0
    $clean = if ($Value) { $Value.Replace(',', '').Trim() } else { '' }
    if ([long]::TryParse($clean, [System.Globalization.NumberStyles]::Integer, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$parsed) -and $parsed -ge 0) {
        return $parsed
    }

    return [long]-1
}

function Get-SPOCompletedLibraryIndex {
    <#
    .SYNOPSIS
        Builds an index of libraries that earlier export runs completed.
    .DESCRIPTION
        Reads every 'export-libraries-*.csv' under LogRoot (except ExcludePath) and
        returns a hashtable keyed by Get-SPOLibraryKey for rows whose Status is
        'Completed'. Unreadable files produce a warning and are ignored.
    .PARAMETER LogRoot
        Folder that holds earlier export logs.
    .PARAMETER ExcludePath
        The current run's library log, which must not be read.
    .EXAMPLE
        Get-SPOCompletedLibraryIndex -LogRoot 'D:\Logs'
    .NOTES
        A library counts as completed even when some of its files failed; failed
        files are in the error log and are handled by the audit and repair pass.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [string]$LogRoot,

        [Parameter()]
        [string]$ExcludePath
    )

    $index = @{}
    if (-not (Test-Path -LiteralPath $LogRoot -PathType Container)) {
        return $index
    }

    $logs = Get-ChildItem -LiteralPath $LogRoot -Filter 'export-libraries-*.csv' -File |
        Where-Object { -not $ExcludePath -or $_.FullName -ne $ExcludePath } |
        Sort-Object -Property LastWriteTime

    foreach ($log in $logs) {
        try {
            foreach ($row in (Import-Csv -LiteralPath $log.FullName)) {
                $status = Get-SPORowValue -Row $row -Name 'Status'
                $webUrl = Get-SPORowValue -Row $row -Name 'WebUrl'
                $library = Get-SPORowValue -Row $row -Name 'Library'
                if ($status -eq 'Completed' -and $webUrl -and $library) {
                    $index[(Get-SPOLibraryKey -WebUrl $webUrl -LibraryTitle $library)] = [pscustomobject]@{
                        WebUrl    = $webUrl
                        Library   = $library
                        Timestamp = Get-SPORowValue -Row $row -Name 'Timestamp'
                        LogFile   = $log.FullName
                    }
                }
            }
        }
        catch {
            Write-Warning "Could not read earlier library log '$($log.FullName)': $($_.Exception.Message)"
        }
    }

    return $index
}
