# File download with URL-variant fallback, CSOM fallback, retry, and size verification.

function Save-SPOFileViaCsom {
    <#
    .SYNOPSIS
        Downloads a file through CSOM OpenBinaryStream on the current PnP connection.
    .DESCRIPTION
        Fallback for names that Get-PnPFile cannot address (literal '%', '#', and
        similar). Uses ResourcePath.FromDecodedUrl, which accepts the decoded path.
    .PARAMETER FileRef
        Server-relative file path (decoded).
    .PARAMETER Path
        Local file to write. Overwritten if it exists.
    .EXAMPLE
        Save-SPOFileViaCsom -FileRef '/sites/a/Docs/100%.pdf' -Path 'D:\tmp\x.partial'
    .NOTES
        Requires the CSOM assemblies loaded by PnP.PowerShell. Not covered by unit
        tests; statically validated only.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [string]$FileRef,

        [Parameter(Mandatory)]
        [string]$Path
    )

    $resourcePathType = 'Microsoft.SharePoint.Client.ResourcePath' -as [type]
    if ($null -eq $resourcePathType) {
        throw 'CSOM types are not loaded (PnP.PowerShell required).'
    }

    $context = Get-PnPContext
    $file = $context.Web.GetFileByServerRelativePath($resourcePathType::FromDecodedUrl($FileRef))
    $stream = $file.OpenBinaryStream()
    $context.Load($file)
    $context.ExecuteQuery()

    if ($null -eq $stream.Value) {
        throw 'OpenBinaryStream returned no data.'
    }

    $output = [System.IO.File]::Open($Path, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write)
    try {
        $stream.Value.CopyTo($output)
    }
    finally {
        $output.Dispose()
        $stream.Value.Dispose()
    }
}

function Save-SPOFileWithFallback {
    <#
    .SYNOPSIS
        Tries Get-PnPFile with each URL variant, then the CSOM fallback.
    .DESCRIPTION
        Returns an object with Success, Method and Error. Does not retry or verify
        size; Invoke-SPOFileDownload does that.
    .PARAMETER FileRef
        Server-relative file path.
    .PARAMETER Folder
        Local folder to write into.
    .PARAMETER FileName
        Local file name to write.
    .EXAMPLE
        Save-SPOFileWithFallback -FileRef '/sites/a/Docs/x.pdf' -Folder 'D:\tmp' -FileName 'x.pdf.partial'
    .NOTES
        Internal helper.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$FileRef,

        [Parameter(Mandatory)]
        [string]$Folder,

        [Parameter(Mandatory)]
        [string]$FileName
    )

    $errors = [System.Collections.Generic.List[string]]::new()

    foreach ($url in (Get-SPODownloadUrlCandidate -FileRef $FileRef)) {
        try {
            Get-PnPFile -Url $url -Path $Folder -FileName $FileName -AsFile -Force -ErrorAction Stop
            return [pscustomobject]@{ Success = $true; Method = 'Get-PnPFile'; Error = '' }
        }
        catch {
            $errors.Add("Get-PnPFile [$url]: $($_.Exception.Message)")
        }
    }

    try {
        Save-SPOFileViaCsom -FileRef $FileRef -Path (Join-Path -Path $Folder -ChildPath $FileName)
        return [pscustomobject]@{ Success = $true; Method = 'CSOM'; Error = '' }
    }
    catch {
        $errors.Add("CSOM: $($_.Exception.Message)")
    }

    return [pscustomobject]@{ Success = $false; Method = ''; Error = ($errors -join ' | ') }
}

function Invoke-SPOFileDownload {
    <#
    .SYNOPSIS
        Downloads one file to a temporary name, verifies its size, then moves it into place.
    .DESCRIPTION
        Each attempt downloads to '<target>.partial' in the target folder. When the
        size matches (Test-SPOSizeMatch), the partial file replaces the target. An
        existing target is therefore never removed until a verified replacement exists.

        When the size does not match:
          SizeMismatchAction 'Discard' (default): retry; after the last attempt the
            partial file is deleted (or kept with -KeepPartial) and the target is
            left untouched.
          SizeMismatchAction 'Keep': the downloaded file is moved into place anyway
            and the result reports SizeVerified = $false.

        Errors that look transient (Test-SPOTransientError) trigger a forced
        reconnect to ReconnectUrl before the next attempt. Waits RetryDelaySeconds * attempt between
        attempts.
    .PARAMETER FileRef
        Server-relative file path.
    .PARAMETER TargetPath
        Final local path.
    .PARAMETER ExpectedSize
        SharePoint size in bytes, or -1 when unknown.
    .PARAMETER MaxAttempts
        Number of attempts.
    .PARAMETER RetryDelaySeconds
        Base delay between attempts.
    .PARAMETER SizeMismatchAction
        Keep or Discard (see description).
    .PARAMETER KeepPartial
        Keep the last '.partial' file on failure for inspection.
    .PARAMETER ReconnectUrl
        Web URL to reconnect to after a transient error. Requires ConnectionSetting.
    .PARAMETER ConnectionSetting
        Object from New-SPOConnectionSetting, used for reconnects.
    .PARAMETER ToleranceBytes
        See Test-SPOSizeMatch.
    .PARAMETER ToleranceMaxSizeBytes
        See Test-SPOSizeMatch.
    .EXAMPLE
        Invoke-SPOFileDownload -FileRef '/sites/a/Docs/x.pdf' -TargetPath 'D:\Export\x.pdf' -ExpectedSize 1024
    .NOTES
        Returns Success, SizeVerified, Method, Attempts, ExpectedSize, ActualSize, Error.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$FileRef,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$TargetPath,

        [Parameter()]
        [long]$ExpectedSize = -1,

        [Parameter()]
        [ValidateRange(1, 20)]
        [int]$MaxAttempts = 3,

        [Parameter()]
        [ValidateRange(0, 3600)]
        [int]$RetryDelaySeconds = 30,

        [Parameter()]
        [ValidateSet('Keep', 'Discard')]
        [string]$SizeMismatchAction = 'Discard',

        [Parameter()]
        [switch]$KeepPartial,

        [Parameter()]
        [string]$ReconnectUrl,

        [Parameter()]
        [PSTypeName('SPOExport.ConnectionSetting')]
        [psobject]$ConnectionSetting,

        [Parameter()]
        [long]$ToleranceBytes = 4096,

        [Parameter()]
        [long]$ToleranceMaxSizeBytes = 1MB
    )

    $result = [pscustomobject]@{
        Success      = $false
        SizeVerified = $false
        Method       = ''
        Attempts     = 0
        ExpectedSize = $ExpectedSize
        ActualSize   = [long]-1
        Error        = ''
    }

    if (-not $PSCmdlet.ShouldProcess($TargetPath, "Download $FileRef")) {
        $result.Error = 'Skipped (WhatIf)'
        return $result
    }

    $folder = [System.IO.Path]::GetDirectoryName($TargetPath)
    $partialName = [System.IO.Path]::GetFileName($TargetPath) + '.partial'
    $partialPath = Join-Path -Path $folder -ChildPath $partialName
    $null = [System.IO.Directory]::CreateDirectory($folder)

    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $result.Attempts = $attempt

        if ([System.IO.File]::Exists($partialPath)) {
            [System.IO.File]::Delete($partialPath)
        }

        $save = Save-SPOFileWithFallback -FileRef $FileRef -Folder $folder -FileName $partialName

        if ($save.Success) {
            $actual = Get-SPOLocalFileLength -Path $partialPath
            $result.ActualSize = $actual
            $result.Method = $save.Method

            $sizeParams = @{
                ExpectedSize          = $ExpectedSize
                ActualSize            = $actual
                ToleranceBytes        = $ToleranceBytes
                ToleranceMaxSizeBytes = $ToleranceMaxSizeBytes
            }
            if (Test-SPOSizeMatch @sizeParams) {
                Move-Item -LiteralPath $partialPath -Destination $TargetPath -Force -WhatIf:$false -Confirm:$false
                $result.Success = $true
                $result.SizeVerified = $ExpectedSize -ge 0
                $result.Error = ''
                return $result
            }

            $result.Error = "Size mismatch after download: expected $ExpectedSize bytes, got $actual bytes ($(Format-SPOByteSize -Bytes ($ExpectedSize - $actual)) short)."

            if ($SizeMismatchAction -eq 'Keep') {
                Move-Item -LiteralPath $partialPath -Destination $TargetPath -Force -WhatIf:$false -Confirm:$false
                $result.Success = $true
                $result.SizeVerified = $false
                return $result
            }
        }
        else {
            $result.Error = $save.Error
            if ($ReconnectUrl -and $ConnectionSetting -and $attempt -lt $MaxAttempts -and (Test-SPOTransientError -Message $save.Error)) {
                try {
                    Write-Verbose "Transient error; re-authenticating before retry: $($save.Error)"
                    Connect-SPOExportSite -Url $ReconnectUrl -ConnectionSetting $ConnectionSetting -Force
                }
                catch {
                    $result.Error = "$($save.Error) | Reconnect failed: $($_.Exception.Message)"
                }
            }
        }

        if ($attempt -lt $MaxAttempts) {
            Write-Warning "Attempt $attempt/$MaxAttempts failed for ${FileRef}: $($result.Error)"
            if ($RetryDelaySeconds -gt 0) {
                Start-Sleep -Seconds ($RetryDelaySeconds * $attempt)
            }
        }
    }

    if ([System.IO.File]::Exists($partialPath) -and -not $KeepPartial) {
        [System.IO.File]::Delete($partialPath)
    }

    return $result
}
