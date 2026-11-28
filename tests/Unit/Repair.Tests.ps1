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

Describe 'Get-SPORepairWorkItem' {
    BeforeAll {
        $root = Join-Path $TestDrive 'export'
        function New-Row {
            param([hashtable]$Values)
            $base = [ordered]@{ WebUrl = 'https://contoso.sharepoint.com'; Library = 'Documents'; FileRef = '/Shared Documents/a.pst'; TargetLocalPath = (Join-Path $root 'a.pst'); ExpectedSizeBytes = '1024' }
            foreach ($k in $Values.Keys) { $base[$k] = $Values[$k] }
            [pscustomobject]$base
        }
    }

    It 'selects a valid missing-file row' {
        $row = New-Row @{}
        InModuleScope SPOExport -Parameters @{ Row = $row; Root = $root } {
            param($Row, $Root)
            $w = Get-SPORepairWorkItem -Row $Row -Source MissingFile -ExportRoot $Root
            $w.Include | Should -BeTrue
            $w.ExpectedSize | Should -Be 1024
            $w.Extension | Should -Be '.pst'
        }
    }

    It 'skips <Case>' -TestCases @(
        @{ Case = 'rows without a FileRef'; Values = @{ FileRef = '' }; Source = 'MissingFile'; Params = @{}; Reason = 'Missing*' }
        @{ Case = 'non-SharePoint web URLs'; Values = @{ WebUrl = 'https://attacker.example.com/sites/x' }; Source = 'MissingFile'; Params = @{}; Reason = '*not an https SharePoint Online URL' }
        @{ Case = 'targets outside the export root'; Values = @{ TargetLocalPath = '/elsewhere/a.pst' }; Source = 'MissingFile'; Params = @{}; Reason = '*outside ExportRoot' }
        @{ Case = 'approximate-name mismatches'; Values = @{ ExistingPath = '/x/other.pst' }; Source = 'SizeMismatch'; Params = @{}; Reason = 'Approximate*' }
        @{ Case = 'excluded extensions'; Values = @{}; Source = 'MissingFile'; Params = @{ ExcludeExtension = @('PST') }; Reason = '*excluded' }
        @{ Case = 'extensions not included'; Values = @{}; Source = 'MissingFile'; Params = @{ IncludeExtension = @('.zip') }; Reason = '*not in IncludeExtension' }
        @{ Case = 'files above the size limit'; Values = @{ ExpectedSizeBytes = [string](3GB) }; Source = 'MissingFile'; Params = @{ MaxFileSizeGB = 2 }; Reason = 'Larger than*' }
        @{ Case = 'literal percent names when requested'; Values = @{ FileRef = '/Shared Documents/100%.pst' }; Source = 'MissingFile'; Params = @{ SkipLiteralPercentNames = $true }; Reason = 'Literal percent*' }
    ) {
        $row = New-Row $Values
        InModuleScope SPOExport -Parameters @{ Row = $row; Root = $root; Source = $Source; Params = $Params; Reason = $Reason } {
            param($Row, $Root, $Source, $Params, $Reason)
            $w = Get-SPORepairWorkItem -Row $Row -Source $Source -ExportRoot $Root @Params
            $w.Include | Should -BeFalse
            $w.Reason | Should -BeLike $Reason
        }
    }

    It 'includes approximate-name mismatches with -IncludeApproximateMatches' {
        $row = New-Row @{ ExistingPath = '/x/other.pst' }
        InModuleScope SPOExport -Parameters @{ Row = $row; Root = $root } {
            param($Row, $Root)
            (Get-SPORepairWorkItem -Row $Row -Source SizeMismatch -ExportRoot $Root -IncludeApproximateMatches).Include | Should -BeTrue
        }
    }
}

Describe 'Invoke-SPOExportRepair' {
    BeforeAll {
        $exportRoot = Join-Path $TestDrive 'export'
        $rootLib = [System.IO.Path]::Combine($exportRoot, 'Team Site - contoso.sharepoint.com', 'Documents')
        $readme = [System.IO.Path]::Combine($rootLib, 'readme.txt')
        $budget = [System.IO.Path]::Combine($rootLib, 'Finance', 'Budget_ 2026.xlsx')
        $empty = [System.IO.Path]::Combine($rootLib, 'Empty')

        $csvRoot = Join-Path $TestDrive 'csv'
        $null = New-Item -ItemType Directory -Path $csvRoot
        $missingCsv = Join-Path $csvRoot 'missing.csv'
        $mismatchCsv = Join-Path $csvRoot 'mismatch.csv'
        $foldersCsv = Join-Path $csvRoot 'folders.csv'
        $redownloadCsv = Join-Path $csvRoot 'redownload.csv'

        @(
            [pscustomobject]@{ WebUrl = 'https://contoso.sharepoint.com'; Library = 'Documents'; FileRef = '/Shared Documents/readme.txt'; TargetLocalPath = $readme; ExpectedSizeBytes = 10 }
            [pscustomobject]@{ WebUrl = 'https://contoso.sharepoint.com'; Library = 'Documents'; FileRef = '/Shared Documents/evil.txt'; TargetLocalPath = (Join-Path $TestDrive 'outside.txt'); ExpectedSizeBytes = 1 }
        ) | Export-Csv -LiteralPath $missingCsv -NoTypeInformation
        [pscustomobject]@{ WebUrl = 'https://contoso.sharepoint.com'; Library = 'Documents'; FileRef = '/Shared Documents/Finance/Budget: 2026.xlsx'; TargetLocalPath = $budget; ExistingPath = $budget; ExpectedSizeBytes = 100; ActualSizeBytes = 2MB } |
            Export-Csv -LiteralPath $mismatchCsv -NoTypeInformation
        [pscustomobject]@{ WebUrl = 'https://contoso.sharepoint.com'; Library = 'Documents'; FolderRef = '/Shared Documents/Empty'; TargetLocalPath = $empty } |
            Export-Csv -LiteralPath $foldersCsv -NoTypeInformation
        [pscustomobject]@{ WebUrl = 'https://contoso.sharepoint.com'; Library = 'Documents'; FileRef = '/Shared Documents/readme.txt'; TargetLocalPath = $readme; ExpectedSizeBytes = 10 } |
            Export-Csv -LiteralPath $redownloadCsv -NoTypeInformation

        $common = @{ ConnectionSetting = $conn; ExportRoot = $exportRoot; RetryDelaySeconds = 0 }
    }

    BeforeEach {
        $fake.DownloadCalls.Clear()
        $null = New-Item -ItemType Directory -Path ([System.IO.Path]::Combine($rootLib, 'Finance')) -Force
        if (Test-Path -LiteralPath $readme) { Remove-Item -LiteralPath $readme }
        if (Test-Path -LiteralPath $empty) { Remove-Item -LiteralPath $empty }
        [System.IO.File]::WriteAllBytes($budget, [byte[]]::new(2MB))
        $logRoot = Join-Path $TestDrive ('logs-' + [guid]::NewGuid().ToString('N'))
    }

    It 'previews by default: writes the work list and changes nothing' {
        $r = Invoke-SPOExportRepair @common -LogRoot $logRoot -MissingFilesCsv $missingCsv -SizeMismatchCsv $mismatchCsv -MissingFoldersCsv $foldersCsv -WarningAction SilentlyContinue
        $r.Applied | Should -BeFalse
        $r.Selected | Should -Be 2
        $fake.DownloadCalls.Count | Should -Be 0
        Test-Path -LiteralPath $readme | Should -BeFalse
        Test-Path -LiteralPath $empty | Should -BeFalse
        (Get-Item -LiteralPath $budget).Length | Should -Be (2MB)

        $work = @(Import-Csv -LiteralPath $r.WorklistCsv)
        $work | Should -HaveCount 3
        ($work | Where-Object FileRef -EQ '/Shared Documents/evil.txt').Reason | Should -BeLike '*outside ExportRoot'
        ($work | Where-Object FileRef -Like '*Budget*').CurrentLocalSizeBytes | Should -Be ([string](2MB))
    }

    It 'with -Apply downloads missing files, replaces mismatches and creates folders' {
        $r = Invoke-SPOExportRepair @common -LogRoot $logRoot -MissingFilesCsv $missingCsv -SizeMismatchCsv $mismatchCsv -MissingFoldersCsv $foldersCsv -Apply -Confirm:$false
        $r.Applied | Should -BeTrue
        $r.Downloaded | Should -Be 2
        $r.Failed | Should -Be 0
        $r.DirectoriesCreated | Should -Be 1
        (Get-Item -LiteralPath $readme).Length | Should -Be 10
        (Get-Item -LiteralPath $budget).Length | Should -Be 100
        Test-Path -LiteralPath $empty -PathType Container | Should -BeTrue
        Test-Path -LiteralPath (Join-Path $TestDrive 'outside.txt') | Should -BeFalse

        $success = @(Import-Csv -LiteralPath (Get-ChildItem -LiteralPath $logRoot -Filter 'repair-success-*.csv').FullName)
        ($success | Where-Object FileRef -Like '*Budget*').PreviousSizeBytes | Should -Be ([string](2MB))
    }

    It 'skips files that are already valid' {
        [System.IO.File]::WriteAllBytes($readme, [byte[]]::new(10))
        $r = Invoke-SPOExportRepair @common -LogRoot $logRoot -MissingFilesCsv $missingCsv -Apply -Confirm:$false
        $r.AlreadyValid | Should -Be 1
        $fake.DownloadCalls.Count | Should -Be 0
    }

    It 're-downloads Redownload rows even when the size matches' {
        [System.IO.File]::WriteAllBytes($readme, [byte[]]::new(10))
        $r = Invoke-SPOExportRepair @common -LogRoot $logRoot -RedownloadCsv $redownloadCsv -Apply -Confirm:$false
        $r.Downloaded | Should -Be 1
        $fake.DownloadCalls | Should -Contain '/Shared Documents/readme.txt'
    }

    It 'keeps the existing file when the replacement still mismatches' {
        $fake.Content['/Shared Documents/Finance/Budget: 2026.xlsx'] = 3MB
        try {
            $r = Invoke-SPOExportRepair @common -LogRoot $logRoot -SizeMismatchCsv $mismatchCsv -MaxDownloadAttempts 1 -Apply -Confirm:$false
            $r.Failed | Should -Be 1
            (Get-Item -LiteralPath $budget).Length | Should -Be (2MB)
            @(Import-Csv -LiteralPath (Get-ChildItem -LiteralPath $logRoot -Filter 'repair-failures-*.csv').FullName)[0].Error | Should -Match 'Size mismatch'
        }
        finally {
            $fake.Content['/Shared Documents/Finance/Budget: 2026.xlsx'] = 100
        }
    }

    It 'changes nothing with -Apply -WhatIf' {
        $r = Invoke-SPOExportRepair @common -LogRoot $logRoot -MissingFilesCsv $missingCsv -MissingFoldersCsv $foldersCsv -Apply -WhatIf
        $r.Downloaded | Should -Be 0
        $fake.DownloadCalls.Count | Should -Be 0
        Test-Path -LiteralPath $empty | Should -BeFalse
    }

    It 'requires at least one input CSV' {
        { Invoke-SPOExportRepair @common -LogRoot $logRoot } | Should -Throw '*at least one input CSV*'
    }
}
