[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares variables between BeforeAll/BeforeEach and It blocks; the analyzer cannot follow that.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'InModuleScope parameters are used inside nested script blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers only create fixtures in TestDrive.')]
param()

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath '../Stubs/PnP.Stubs.ps1')
    Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../src/SPOExport/SPOExport.psd1') -Force
    . (Join-Path -Path $PSScriptRoot -ChildPath '../FakeTenant.ps1')
    $conn = New-SPOConnectionSetting -ClientId '00000000-0000-0000-0000-000000000000' -ConnectRetryDelaySeconds 0
}

Describe 'Invoke-SPOExportAudit' {
    BeforeAll {
        $exportRoot = Join-Path $TestDrive 'export'
        $common = @{ ConnectionSetting = $conn; SiteUrl = 'https://contoso.sharepoint.com'; IncludeSubWebs = $true; ExportRoot = $exportRoot }
        $null = Invoke-SPOExport @common -LogRoot (Join-Path $TestDrive 'export-logs') -RetryDelaySeconds 0

        $rootLib = [System.IO.Path]::Combine($exportRoot, 'Team Site - contoso.sharepoint.com', 'Documents')
        $downloadsBefore = $fake.DownloadCalls.Count
    }

    It 'reports a complete export as 100 percent present' {
        $r = Invoke-SPOExportAudit @common -LogRoot (Join-Path $TestDrive 'audit-clean')
        $r.SourceFiles | Should -Be 6
        $r.PresentFiles | Should -Be 6
        $r.MissingFiles | Should -Be 0
        $r.SizeMismatches | Should -Be 0
        $r.SourceFolders | Should -Be 2
        $r.MissingFolders | Should -Be 0
        $r.MissingLibraries | Should -Be 0
        $r.FileCoveragePercent | Should -Be 100
    }

    It 'never downloads anything' {
        $null = Invoke-SPOExportAudit @common -LogRoot (Join-Path $TestDrive 'audit-readonly')
        $fake.DownloadCalls.Count | Should -Be $downloadsBefore
    }

    Context 'with damage to the local export' {
        BeforeAll {
            Remove-Item -LiteralPath ([System.IO.Path]::Combine($rootLib, 'readme.txt'))
            [System.IO.File]::WriteAllBytes([System.IO.Path]::Combine($rootLib, 'Finance', 'Budget_ 2026.xlsx'), [byte[]]::new(2MB))
            Remove-Item -LiteralPath ([System.IO.Path]::Combine($rootLib, 'Empty'))
            Remove-Item -LiteralPath ([System.IO.Path]::Combine($exportRoot, 'Projects - contoso.sharepoint.com_projects', 'Documents')) -Recurse

            $logRoot = Join-Path $TestDrive 'audit-damaged'
            $result = Invoke-SPOExportAudit @common -LogRoot $logRoot -LogPresentFiles
        }

        It 'counts missing files, mismatches, folders and libraries' {
            $result.MissingFiles | Should -Be 2
            $result.SizeMismatches | Should -Be 1
            $result.MissingFolders | Should -Be 1
            $result.MissingLibraries | Should -Be 1
            $result.PresentFiles | Should -Be 3
            $result.FileCoveragePercent | Should -Be 50
        }

        It 'writes repair-ready CSVs with target paths inside the export root' {
            $missing = @(Import-Csv -LiteralPath $result.MissingFilesCsv)
            $missing.FileRef | Should -Contain '/Shared Documents/readme.txt'
            $missing.FileRef | Should -Contain '/projects/Shared Documents/plan.docx'
            ($missing | Where-Object FileRef -EQ '/Shared Documents/readme.txt').TargetLocalPath | Should -Be ([System.IO.Path]::Combine($rootLib, 'readme.txt'))
            ($missing | Where-Object FileRef -EQ '/Shared Documents/readme.txt').ExpectedSizeBytes | Should -Be '10'

            $mismatch = @(Import-Csv -LiteralPath $result.SizeMismatchCsv)
            $mismatch[0].ExpectedSizeBytes | Should -Be '100'
            $mismatch[0].ActualSizeBytes | Should -Be ([string](2MB))
            $mismatch[0].MatchType | Should -Be 'ExactPath'
            $mismatch[0].ExistingPath | Should -Be $mismatch[0].TargetLocalPath

            @(Import-Csv -LiteralPath $result.MissingFoldersCsv)[0].FolderRef | Should -Be '/Shared Documents/Empty'
            @(Import-Csv -LiteralPath $result.MissingLibrariesCsv)[0].WebUrl | Should -Be 'https://contoso.sharepoint.com/projects'
        }

        It 'writes a summary row and the present-files log' {
            @(Import-Csv -LiteralPath (Get-ChildItem -LiteralPath $logRoot -Filter 'audit-summary-*.csv').FullName)[0].MissingFiles | Should -Be '2'
            @(Import-Csv -LiteralPath (Get-ChildItem -LiteralPath $logRoot -Filter 'audit-present-files-*.csv').FullName) | Should -HaveCount 3
        }
    }

    It 'logs webs it cannot read as errors instead of missing files' {
        Mock -ModuleName SPOExport Get-PnPList { throw '(403) Forbidden' } -ParameterFilter { $fake.CurrentUrl -like '*projects' }
        $r = Invoke-SPOExportAudit @common -LogRoot (Join-Path $TestDrive 'audit-denied')
        $r.Errors | Should -Be 1
        $r.Libraries | Should -Be 2
    }
}
