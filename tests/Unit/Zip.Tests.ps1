[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares variables between BeforeAll/BeforeEach and It blocks; the analyzer cannot follow that.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'InModuleScope parameters are used inside nested script blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers only create fixtures in TestDrive.')]
param()

BeforeAll {
    Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../src/SPOExport/SPOExport.psd1') -Force
    Add-Type -AssemblyName 'System.IO.Compression', 'System.IO.Compression.FileSystem'

    # Builds a real ZIP with synthetic content.
    function New-TestZip {
        param([string]$Path, [int]$Entries = 3, [int]$EntrySize = 50000)
        $null = New-Item -ItemType Directory -Path (Split-Path -Path $Path -Parent) -Force
        $archive = [System.IO.Compression.ZipFile]::Open($Path, [System.IO.Compression.ZipArchiveMode]::Create)
        try {
            $random = [System.Random]::new(42)
            for ($i = 1; $i -le $Entries; $i++) {
                $entry = $archive.CreateEntry("folder/file$i.bin")
                $stream = $entry.Open()
                try {
                    $bytes = [byte[]]::new($EntrySize)
                    $random.NextBytes($bytes)
                    $stream.Write($bytes, 0, $bytes.Length)
                }
                finally {
                    $stream.Dispose()
                }
            }
        }
        finally {
            $archive.Dispose()
        }
        $Path
    }

    $zipRoot = Join-Path $TestDrive 'zips'
    $valid = New-TestZip -Path (Join-Path $zipRoot 'Site/Docs/valid.zip')

    # Truncated download: the central directory at the end is missing.
    $truncated = Join-Path $zipRoot 'Site/Docs/truncated.zip'
    $bytes = [System.IO.File]::ReadAllBytes($valid)
    [System.IO.File]::WriteAllBytes($truncated, $bytes[0..([int]($bytes.Length * 0.6))])

    # Not a ZIP at all.
    $garbage = Join-Path $zipRoot 'Site/Docs/garbage.zip'
    [System.IO.File]::WriteAllText($garbage, 'This is not a zip archive.')

    # Damaged data, intact directory: the first byte of the first entry's deflate
    # stream is set to 0xFF, a reserved block type, so decompression must fail.
    $corrupt = Join-Path $zipRoot 'Other/corrupt.zip'
    $null = New-Item -ItemType Directory -Path (Split-Path $corrupt -Parent) -Force
    $damaged = [System.IO.File]::ReadAllBytes($valid)
    $nameLength = [System.BitConverter]::ToUInt16($damaged, 26)
    $extraLength = [System.BitConverter]::ToUInt16($damaged, 28)
    $damaged[30 + $nameLength + $extraLength] = 0xFF
    [System.IO.File]::WriteAllBytes($corrupt, $damaged)
}

Describe 'Test-SPOZipArchive (DotNet)' {
    It 'accepts a valid archive and counts entries' {
        $r = Test-SPOZipArchive -Path $valid -Method DotNet
        $r.Valid | Should -BeTrue
        $r.EntryCount | Should -Be 3
        $r.Method | Should -Be 'DotNet'
    }

    It 'accepts a valid archive in deep mode' {
        (Test-SPOZipArchive -Path $valid -Method DotNet -Deep).Valid | Should -BeTrue
    }

    It 'rejects a truncated archive' {
        $r = Test-SPOZipArchive -Path $truncated -Method DotNet
        $r.Valid | Should -BeFalse
        $r.Error | Should -Not -BeNullOrEmpty
    }

    It 'rejects a file that is not a ZIP' {
        (Test-SPOZipArchive -Path $garbage -Method DotNet).Valid | Should -BeFalse
    }

    It 'detects damaged entry data only in deep mode' {
        (Test-SPOZipArchive -Path $corrupt -Method DotNet).Valid | Should -BeTrue
        (Test-SPOZipArchive -Path $corrupt -Method DotNet -Deep).Valid | Should -BeFalse
    }

    It 'reports a missing file' {
        $r = Test-SPOZipArchive -Path (Join-Path $zipRoot 'none.zip') -Method DotNet
        $r.Valid | Should -BeFalse
        $r.Error | Should -Be 'File not found.'
    }

    It 'accepts pipeline input from Get-ChildItem' {
        @(Get-ChildItem -LiteralPath $zipRoot -Recurse -Filter '*.zip' | Test-SPOZipArchive -Method DotNet) | Should -HaveCount 4
    }
}

Describe 'Test-SPOZipArchive (SevenZip)' -Skip:($IsWindows) {
    BeforeAll {
        # Fake 7-Zip: exit 0 for names containing 'valid', otherwise exit 2.
        $fake7z = Join-Path $TestDrive 'fake7z.sh'
        Set-Content -LiteralPath $fake7z -Value @(
            '#!/bin/sh'
            'case "$4" in *valid*) echo "Everything is Ok"; exit 0;; *) echo "ERROR: Data Error"; exit 2;; esac'
        )
        & chmod '+x' $fake7z
    }

    It 'uses the 7-Zip exit code' {
        (Test-SPOZipArchive -Path $valid -Method SevenZip -SevenZipPath $fake7z).Valid | Should -BeTrue
        $bad = Test-SPOZipArchive -Path $garbage -Method SevenZip -SevenZipPath $fake7z
        $bad.Valid | Should -BeFalse
        $bad.Error | Should -Match 'exit code 2'
    }

    It 'uses 7-Zip automatically when a path is given' {
        (Test-SPOZipArchive -Path $valid -SevenZipPath $fake7z).Method | Should -Be 'SevenZip'
    }

    It 'does not pick up a 7z found on PATH in Auto mode' {
        $binDir = Join-Path $TestDrive 'pathbin'
        $null = New-Item -ItemType Directory -Path $binDir -Force
        Copy-Item -LiteralPath $fake7z -Destination (Join-Path $binDir '7z')
        & chmod '+x' (Join-Path $binDir '7z')
        $oldPath = $env:PATH
        try {
            $env:PATH = "$binDir$([System.IO.Path]::PathSeparator)$oldPath"
            (Test-SPOZipArchive -Path $valid).Method | Should -Be 'DotNet'
        }
        finally {
            $env:PATH = $oldPath
        }
    }

    It 'throws when 7-Zip is requested but missing' {
        { Test-SPOZipArchive -Path $valid -Method SevenZip -SevenZipPath (Join-Path $TestDrive 'no7z') } | Should -Throw '*7-Zip was not found*'
    }
}

Describe 'Invoke-SPOZipValidation' {
    BeforeAll {
        $auditCsv = Join-Path $TestDrive 'audit-present.csv'
        [pscustomobject]@{ WebUrl = 'https://contoso.sharepoint.com'; Library = 'Documents'; FileRef = '/Shared Documents/truncated.zip'; TargetLocalPath = $truncated; ExpectedSizeBytes = 999 } |
            Export-Csv -LiteralPath $auditCsv -NoTypeInformation
        $logRoot = Join-Path $TestDrive 'ziplogs'
        $summary = Invoke-SPOZipValidation -Path $zipRoot -LogRoot $logRoot -Method DotNet -Deep -AuditCsv $auditCsv -LogValidZips
    }

    It 'counts valid and invalid archives' {
        $summary.Scanned | Should -Be 4
        $summary.Valid | Should -Be 1
        $summary.Invalid | Should -Be 3
    }

    It 'enriches invalid rows from audit CSVs so they can feed the repair step' {
        $invalid = @(Import-Csv -LiteralPath $summary.InvalidCsv)
        $row = $invalid | Where-Object LocalPath -EQ $truncated
        $row.FileRef | Should -Be '/Shared Documents/truncated.zip'
        $row.WebUrl | Should -Be 'https://contoso.sharepoint.com'
        $row.TargetLocalPath | Should -Be $truncated
        ($invalid | Where-Object LocalPath -EQ $garbage).FileRef | Should -BeNullOrEmpty
    }

    It 'logs valid archives when requested' {
        @(Import-Csv -LiteralPath (Get-ChildItem -LiteralPath $logRoot -Filter 'zip-valid-*.csv').FullName)[0].LocalPath | Should -Be $valid
    }

    It 'returns per-file results with -PassThru' {
        $r = @(Invoke-SPOZipValidation -Path (Join-Path $zipRoot 'Other') -LogRoot (Join-Path $TestDrive 'ziplogs2') -Method DotNet -PassThru)
        $r | Should -HaveCount 2
        $r[0].Path | Should -Be $corrupt
    }
}
