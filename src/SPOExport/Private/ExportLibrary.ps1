# Export of one document library. Called by Invoke-SPOExport.

function Export-SPOLibrary {
    <#
    .SYNOPSIS
        Exports one document library to its local folder.
    .DESCRIPTION
        Enumerates folders and files, creates every folder (including empty ones),
        applies the skip lists, decides per file whether to skip or download
        (Get-SPOResumeAction), downloads with Invoke-SPOFileDownload, and writes the
        success, error, skipped, mismatch and planned logs. Returns a summary object.
    .PARAMETER Web
        Web record (Title, Url) from Get-SPOWebScope.
    .PARAMETER Library
        Library record from Select-SPODocumentLibrary.
    .PARAMETER Option
        Hashtable of export options assembled by Invoke-SPOExport.
    .EXAMPLE
        Export-SPOLibrary -Web $web -Library $lib -Option $options
    .NOTES
        Requires an active PnP connection to the web.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Web,

        [Parameter(Mandatory)]
        [pscustomobject]$Library,

        [Parameter(Mandatory)]
        [hashtable]$Option
    )

    $logs = $Option.Logs
    $maxPart = $Option.MaxPathPartLength
    $tolerance = @{ ToleranceBytes = $Option.SmallFileToleranceBytes; ToleranceMaxSizeBytes = $Option.SmallFileToleranceMaxSizeBytes }

    $summary = [ordered]@{
        WebUrl        = $Web.Url
        Library       = $Library.Title
        Hidden        = $Library.Hidden
        RootFolderUrl = $Library.RootFolderUrl
        SourceFolders = 0
        SourceFiles   = 0
        SourceBytes   = [long]0
        Downloaded    = 0
        Planned       = 0
        Skipped       = 0
        Mismatched    = 0
        Failed        = 0
        ExportedBytes = [long]0
        Status        = 'Completed'
    }

    $webFolder = Get-SPOWebFolderName -Title $Web.Title -Url $Web.Url -MaxLength $maxPart
    $libraryRoot = [System.IO.Path]::Combine($Option.ExportRoot, $webFolder, (ConvertTo-SPOSafePathPart -Name $Library.Title -MaxLength $maxPart))

    Write-SPOActivity -Path $logs.activity -Message "Querying items | $($Web.Url) | $($Library.Title)"
    $items = @(Get-SPOLibraryItem -Library $Library -PageSize $Option.PageSize)
    $plan = @(Get-SPOLibraryItemPlan -Item $items -LibraryRootUrl $Library.RootFolderUrl -LibraryLocalRoot $libraryRoot -MaxPathPartLength $maxPart)
    $folders = @($plan | Where-Object { $_.IsFolder })
    $files = @($plan | Where-Object { -not $_.IsFolder })

    $summary.SourceFolders = $folders.Count
    $summary.SourceFiles = $files.Count
    $summary.SourceBytes = [long](($files | Where-Object { $_.Size -gt 0 } | Measure-Object -Property Size -Sum).Sum)

    if ($PSCmdlet.ShouldProcess($libraryRoot, 'Create library folder')) {
        $null = [System.IO.Directory]::CreateDirectory($libraryRoot)
    }

    foreach ($folder in $folders) {
        try {
            if (-not [System.IO.Directory]::Exists($folder.TargetPath) -and $PSCmdlet.ShouldProcess($folder.TargetPath, 'Create folder')) {
                $null = [System.IO.Directory]::CreateDirectory($folder.TargetPath)
            }
        }
        catch {
            Write-SPOCsvRow -Path $logs.errors -Row ([ordered]@{ Stage = 'CreateFolder'; WebUrl = $Web.Url; Library = $Library.Title; Target = $folder.FileRef; Error = $_.Exception.Message })
        }
    }

    $index = 0
    foreach ($file in $files) {
        $index++
        if ($index % 100 -eq 0 -or $index -eq $files.Count) {
            Write-Progress -Activity "Exporting $($Library.Title)" -Status "$index / $($files.Count)" -PercentComplete ([int](100 * $index / [Math]::Max(1, $files.Count)))
        }

        $base = [ordered]@{ WebUrl = $Web.Url; Library = $Library.Title; FileRef = $file.FileRef; TargetLocalPath = $file.TargetPath; ExpectedSizeBytes = $file.Size }

        if ((Test-SPOPathUnderPrefix -Path $file.FileRef -Prefix $Option.SkipFolderRef) -or (@($Option.SkipFileRef) -contains $file.FileRef)) {
            $summary.Skipped++
            Write-SPOCsvRow -Path $logs.errors -Row ([ordered]@{ Stage = 'SkipList'; WebUrl = $Web.Url; Library = $Library.Title; Target = $file.FileRef; Error = 'Skipped by SkipFolderRef/SkipFileRef configuration.' })
            continue
        }

        try {
            Write-SPOActivity -Path $logs.activity -Message "Checking $index/$($files.Count) | $($file.FileRef)"
            $decision = Get-SPOResumeAction -TargetPath $file.TargetPath -ExpectedSize $file.Size -RedownloadSizeMismatch:$Option.RedownloadSizeMismatch -ApproximateMatch:$Option.ApproximateMatch @tolerance

            if ($decision.Action -eq 'Skip') {
                $summary.Skipped++
                if ($Option.LogSkippedFiles) {
                    Write-SPOCsvRow -Path $logs.skipped -Base $base -Row ([ordered]@{ ExistingPath = $decision.ExistingPath; ExistingSizeBytes = $decision.ExistingSize; Reason = $decision.Reason })
                }
                continue
            }

            if ($decision.Reason -eq 'ExactPathSizeMismatch') {
                Write-SPOCsvRow -Path $logs.mismatches -Base $base -Row ([ordered]@{ ExistingSizeBytes = $decision.ExistingSize; Action = $decision.Action })
                if ($decision.Action -eq 'SkipMismatch') {
                    $summary.Mismatched++
                    continue
                }
            }

            Write-SPOActivity -Path $logs.activity -Message "Downloading $index/$($files.Count) | $($file.FileRef)"

            # New files: keep a size-mismatched download (logged) rather than nothing.
            # Existing files (-RedownloadSizeMismatch): replace only after the new copy
            # verifies; otherwise the existing file stays untouched.
            $mismatchAction = if ($decision.ExistingSize -ge 0) { 'Discard' } else { 'Keep' }
            $downloadParams = @{
                FileRef            = $file.FileRef
                TargetPath         = $file.TargetPath
                ExpectedSize       = $file.Size
                MaxAttempts        = $Option.MaxDownloadAttempts
                RetryDelaySeconds  = $Option.RetryDelaySeconds
                SizeMismatchAction = $mismatchAction
                ReconnectUrl       = $Web.Url
                ConnectionSetting  = $Option.ConnectionSetting
            }
            $result = Invoke-SPOFileDownload @downloadParams @tolerance

            if ($result.Error -eq 'Skipped (WhatIf)') {
                $summary.Planned++
                Write-SPOCsvRow -Path $logs.planned -Base $base -Row ([ordered]@{ Reason = $decision.Reason })
                continue
            }

            if (-not $result.Success) {
                throw $result.Error
            }

            $summary.Downloaded++
            $summary.ExportedBytes += [Math]::Max([long]0, $result.ActualSize)
            Write-SPOCsvRow -Path $logs.success -Base $base -Row ([ordered]@{ ActualSizeBytes = $result.ActualSize; SizeVerified = $result.SizeVerified; Method = $result.Method })

            if (-not $result.SizeVerified -and $file.Size -ge 0) {
                $summary.Mismatched++
                Write-SPOCsvRow -Path $logs.mismatches -Base $base -Row ([ordered]@{ ExistingSizeBytes = $result.ActualSize; Action = 'DownloadedSizeMismatch' })
            }

            if ($Option.DelayBetweenDownloadsMilliseconds -gt 0) {
                Start-Sleep -Milliseconds $Option.DelayBetweenDownloadsMilliseconds
            }
        }
        catch {
            $summary.Failed++
            Write-Warning "Failed: $($file.FileRef) - $($_.Exception.Message)"
            Write-SPOCsvRow -Path $logs.errors -Row ([ordered]@{ Stage = 'Download'; WebUrl = $Web.Url; Library = $Library.Title; Target = $file.FileRef; Error = $_.Exception.Message })
        }
    }

    Write-Progress -Activity "Exporting $($Library.Title)" -Completed
    return [pscustomobject]$summary
}
