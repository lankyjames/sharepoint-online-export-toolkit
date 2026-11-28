[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares variables between BeforeAll/BeforeEach and It blocks; the analyzer cannot follow that.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'InModuleScope parameters are used inside nested script blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers only create fixtures in TestDrive.')]
param()

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath '../Stubs/PnP.Stubs.ps1')
    Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../src/SPOExport/SPOExport.psd1') -Force

    function New-TestFile {
        param([string]$Path, [int]$Size)
        $null = New-Item -ItemType Directory -Path (Split-Path -Path $Path -Parent) -Force
        [System.IO.File]::WriteAllBytes($Path, [byte[]]::new($Size))
        $Path
    }
}

Describe 'Test-SPOSizeMatch' {
    It 'returns <Out> for expected <Expected> / actual <Actual>' -TestCases @(
        @{ Expected = 1000; Actual = 1000; Out = $true }
        @{ Expected = 20000; Actual = 16000; Out = $true }
        @{ Expected = 20000; Actual = 15000; Out = $false }
        @{ Expected = 2MB; Actual = (2MB - 1); Out = $false }
        @{ Expected = -1; Actual = 5; Out = $true }
        @{ Expected = 100; Actual = -1; Out = $false }
        @{ Expected = 0; Actual = 0; Out = $true }
    ) {
        InModuleScope SPOExport -Parameters @{ Expected = $Expected; Actual = $Actual; Out = $Out } {
            param($Expected, $Actual, $Out)
            Test-SPOSizeMatch -ExpectedSize $Expected -ActualSize $Actual | Should -Be $Out
        }
    }

    It 'requires exact sizes when the tolerance is 0' {
        InModuleScope SPOExport {
            Test-SPOSizeMatch -ExpectedSize 1000 -ActualSize 999 -ToleranceBytes 0 | Should -BeFalse
        }
    }
}

Describe 'Format-SPOByteSize' {
    It 'formats <Bytes> as <Out>' -TestCases @(
        @{ Bytes = 512; Out = '512 bytes' }
        @{ Bytes = 75000; Out = '73.24 KB' }
        @{ Bytes = -3MB; Out = '-3.00 MB' }
        @{ Bytes = (5GB + 123); Out = '5.00 GB' }
    ) {
        InModuleScope SPOExport -Parameters @{ Bytes = $Bytes; Out = $Out } {
            param($Bytes, $Out)
            Format-SPOByteSize -Bytes $Bytes | Should -BeExactly $Out
        }
    }
}

Describe 'Get-SPOResumeAction' {
    BeforeEach {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $null = New-Item -ItemType Directory -Path $folder
    }

    It 'downloads a missing file' {
        InModuleScope SPOExport -Parameters @{ Folder = $folder } {
            param($Folder)
            $r = Get-SPOResumeAction -TargetPath (Join-Path $Folder 'a.pdf') -ExpectedSize 10
            $r.Action | Should -Be 'Download'
            $r.Reason | Should -Be 'Missing'
        }
    }

    It 'skips an existing file with matching size' {
        $path = New-TestFile -Path (Join-Path $folder 'a.pdf') -Size 2048
        InModuleScope SPOExport -Parameters @{ P = $path } {
            param($P)
            $r = Get-SPOResumeAction -TargetPath $P -ExpectedSize 2048
            $r.Action | Should -Be 'Skip'
            $r.Reason | Should -Be 'ExactPathPresent'
        }
    }

    It 'skips an existing file when the source size is unknown' {
        $path = New-TestFile -Path (Join-Path $folder 'a.pdf') -Size 7
        InModuleScope SPOExport -Parameters @{ P = $path } {
            param($P)
            (Get-SPOResumeAction -TargetPath $P -ExpectedSize -1).Reason | Should -Be 'ExactPathSizeUnknown'
        }
    }

    It 'logs but does not redownload a size mismatch by default' {
        $path = New-TestFile -Path (Join-Path $folder 'big.bin') -Size (2MB)
        InModuleScope SPOExport -Parameters @{ P = $path } {
            param($P)
            $r = Get-SPOResumeAction -TargetPath $P -ExpectedSize (3MB)
            $r.Action | Should -Be 'SkipMismatch'
            $r.ExistingSize | Should -Be (2MB)
        }
    }

    It 'redownloads a size mismatch with -RedownloadSizeMismatch' {
        $path = New-TestFile -Path (Join-Path $folder 'big.bin') -Size (2MB)
        InModuleScope SPOExport -Parameters @{ P = $path } {
            param($P)
            (Get-SPOResumeAction -TargetPath $P -ExpectedSize (3MB) -RedownloadSizeMismatch).Action | Should -Be 'Download'
        }
    }

    Context 'approximate matching' {
        BeforeAll {
            # Approximate matching compares the first 60 characters of the base name,
            # so it only applies to long (truncated) names.
            $stem = 'Quarterly report for the board of directors including appendices'
            $target = "${stem}_1a2b3c4d.pdf"
        }

        It 'is off by default' {
            $null = New-TestFile -Path (Join-Path $folder "${stem} (old copy).pdf") -Size 500
            InModuleScope SPOExport -Parameters @{ Folder = $folder; Target = $target } {
                param($Folder, $Target)
                (Get-SPOResumeAction -TargetPath (Join-Path $Folder $Target) -ExpectedSize 500).Action | Should -Be 'Download'
            }
        }

        It 'skips when an earlier-named file with the same prefix, extension and size exists' {
            $old = New-TestFile -Path (Join-Path $folder "${stem} (old copy).pdf") -Size 500
            InModuleScope SPOExport -Parameters @{ Folder = $folder; Old = $old; Target = $target } {
                param($Folder, $Old, $Target)
                $r = Get-SPOResumeAction -TargetPath (Join-Path $Folder $Target) -ExpectedSize 500 -ApproximateMatch
                $r.Action | Should -Be 'Skip'
                $r.Reason | Should -Be 'ApproximateNamePresent'
                $r.ExistingPath | Should -Be $Old
            }
        }

        It 'does not skip when the earlier-named file has a different size' {
            $null = New-TestFile -Path (Join-Path $folder "${stem} (old copy).pdf") -Size (2MB)
            InModuleScope SPOExport -Parameters @{ Folder = $folder; Target = $target } {
                param($Folder, $Target)
                (Get-SPOResumeAction -TargetPath (Join-Path $Folder $Target) -ExpectedSize (3MB) -ApproximateMatch).Action | Should -Be 'Download'
            }
        }

        It 'does not match a different extension' {
            $null = New-TestFile -Path (Join-Path $folder "${stem} (old copy).docx") -Size 500
            InModuleScope SPOExport -Parameters @{ Folder = $folder; Target = $target } {
                param($Folder, $Target)
                (Get-SPOResumeAction -TargetPath (Join-Path $Folder $Target) -ExpectedSize 500 -ApproximateMatch).Action | Should -Be 'Download'
            }
        }

        It 'never matches when the expected size is unknown' {
            $null = New-TestFile -Path (Join-Path $folder "${stem} (old copy).pdf") -Size 500
            InModuleScope SPOExport -Parameters @{ Folder = $folder; Target = $target } {
                param($Folder, $Target)
                (Get-SPOResumeAction -TargetPath (Join-Path $Folder $Target) -ExpectedSize -1 -ApproximateMatch).Action | Should -Be 'Download'
            }
        }
    }
}

Describe 'Compare-SPOItemToLocal' {
    BeforeAll {
        $root = Join-Path $TestDrive 'cmp'
        $null = New-Item -ItemType Directory -Path (Join-Path $root 'present-folder') -Force
        $null = New-TestFile -Path (Join-Path $root 'ok.txt') -Size 100
        $null = New-TestFile -Path (Join-Path $root 'short.bin') -Size (2MB)
    }

    It 'reports <Status> for <Name>' -TestCases @(
        @{ Name = 'present-folder'; Folder = $true; Size = -1; Status = 'FolderPresent' }
        @{ Name = 'missing-folder'; Folder = $true; Size = -1; Status = 'FolderMissing' }
        @{ Name = 'ok.txt'; Folder = $false; Size = 100; Status = 'Present' }
        @{ Name = 'short.bin'; Folder = $false; Size = 3MB; Status = 'SizeMismatch' }
        @{ Name = 'gone.txt'; Folder = $false; Size = 50; Status = 'Missing' }
    ) {
        $item = [pscustomobject]@{ IsFolder = $Folder; TargetPath = (Join-Path $root $Name); Size = [long]$Size }
        InModuleScope SPOExport -Parameters @{ Item = $item; Status = $Status } {
            param($Item, $Status)
            (Compare-SPOItemToLocal -PlanItem $Item).Status | Should -Be $Status
        }
    }

    It 'reports the size delta for mismatches' {
        $item = [pscustomobject]@{ IsFolder = $false; TargetPath = (Join-Path $root 'short.bin'); Size = [long](3MB) }
        InModuleScope SPOExport -Parameters @{ Item = $item } {
            param($Item)
            $r = Compare-SPOItemToLocal -PlanItem $Item
            $r.DeltaBytes | Should -Be (1MB)
            $r.MatchType | Should -Be 'ExactPath'
        }
    }
}
