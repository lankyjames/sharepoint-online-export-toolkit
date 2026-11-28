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

Describe 'Invoke-SPOExport' {
    BeforeEach {
        $exportRoot = Join-Path $TestDrive ('export-' + [guid]::NewGuid().ToString('N'))
        $logRoot = Join-Path $TestDrive ('logs-' + [guid]::NewGuid().ToString('N'))
        $fake.DownloadCalls.Clear()
        $params = @{
            ConnectionSetting = $conn
            SiteUrl           = 'https://contoso.sharepoint.com'
            IncludeSubWebs    = $true
            ExportRoot        = $exportRoot
            LogRoot           = $logRoot
            RetryDelaySeconds = 0
        }
        $rootLib = [System.IO.Path]::Combine($exportRoot, 'Team Site - contoso.sharepoint.com', 'Documents')
    }

    It 'exports every document library of the root web and subsites, including hidden ones' {
        $results = @(Invoke-SPOExport @params)
        $summary = $results[-1]

        $summary.Operation | Should -Be 'Export'
        $summary.Webs | Should -Be 2
        $summary.Libraries | Should -Be 3
        $summary.Downloaded | Should -Be 6
        $summary.Failed | Should -Be 0
        $summary.ExportedBytes | Should -Be 171

        Test-Path -LiteralPath ([System.IO.Path]::Combine($rootLib, 'Finance', 'Budget_ 2026.xlsx')) | Should -BeTrue
        Test-Path -LiteralPath ([System.IO.Path]::Combine($rootLib, 'Empty')) -PathType Container | Should -BeTrue
        Test-Path -LiteralPath ([System.IO.Path]::Combine($exportRoot, 'Team Site - contoso.sharepoint.com', 'Preservation Hold Library', 'held.docx')) | Should -BeTrue
        Test-Path -LiteralPath ([System.IO.Path]::Combine($exportRoot, 'Projects - contoso.sharepoint.com_projects', 'Documents', 'plan.docx')) | Should -BeTrue
        @(Get-ChildItem -LiteralPath $rootLib -Filter 'a_b_*.txt').Count | Should -Be 2
        @(Get-ChildItem -LiteralPath $exportRoot -Recurse -Filter '*.partial').Count | Should -Be 0
    }

    It 'writes success and library logs' {
        $null = Invoke-SPOExport @params
        $success = @(Import-Csv -LiteralPath (Get-ChildItem -LiteralPath $logRoot -Filter 'export-success-*.csv').FullName)
        $success | Should -HaveCount 6
        $success[0].SizeVerified | Should -Be 'True'
        $libraries = @(Import-Csv -LiteralPath (Get-ChildItem -LiteralPath $logRoot -Filter 'export-libraries-*.csv').FullName)
        @($libraries | Where-Object Status -EQ 'Completed').Count | Should -Be 3
        (Get-Content -LiteralPath (Get-ChildItem -LiteralPath $logRoot -Filter 'export-activity-*.log').FullName) | Should -Match 'Export finished'
    }

    It 'skips completed libraries on a second run and re-checks files with -ReprocessCompletedLibraries' {
        $null = Invoke-SPOExport @params
        Start-Sleep -Seconds 1
        $fake.DownloadCalls.Clear()

        $second = @(Invoke-SPOExport @params)[-1]
        $second.LibrariesSkipped | Should -Be 3
        $second.Downloaded | Should -Be 0
        $fake.DownloadCalls.Count | Should -Be 0

        Start-Sleep -Seconds 1
        $third = @(Invoke-SPOExport @params -ReprocessCompletedLibraries)[-1]
        $third.Skipped | Should -Be 6
        $third.Downloaded | Should -Be 0
        $fake.DownloadCalls.Count | Should -Be 0
    }

    It 'downloads only missing files when resuming' {
        $null = Invoke-SPOExport @params
        Remove-Item -LiteralPath ([System.IO.Path]::Combine($rootLib, 'readme.txt'))
        Start-Sleep -Seconds 1
        $fake.DownloadCalls.Clear()

        $r = @(Invoke-SPOExport @params -ReprocessCompletedLibraries)[-1]
        $r.Downloaded | Should -Be 1
        $fake.DownloadCalls | Should -BeExactly @('/Shared Documents/readme.txt')
    }

    It 'logs size mismatches and leaves the file alone unless -RedownloadSizeMismatch' {
        $null = Invoke-SPOExport @params
        $budget = [System.IO.Path]::Combine($rootLib, 'Finance', 'Budget_ 2026.xlsx')
        $fake.Content['/Shared Documents/Finance/Budget: 2026.xlsx'] = 100
        foreach ($item in $fake.Items['list-documents']) {
            if ($item.FieldValues.FileRef -like '*Budget*') { $item.FieldValues.File_x0020_Size = [string](2MB) }
        }
        $fake.Content['/Shared Documents/Finance/Budget: 2026.xlsx'] = 2MB

        try {
            Start-Sleep -Seconds 1
            $r = @(Invoke-SPOExport @params -ReprocessCompletedLibraries)[-1]
            $r.Mismatched | Should -Be 1
            (Get-Item -LiteralPath $budget).Length | Should -Be 100
            @(Import-Csv -LiteralPath (Get-ChildItem -LiteralPath $logRoot -Filter 'export-mismatches-*.csv' | Select-Object -Last 1).FullName)[0].Action | Should -Be 'SkipMismatch'

            Start-Sleep -Seconds 1
            $r2 = @(Invoke-SPOExport @params -ReprocessCompletedLibraries -RedownloadSizeMismatch)[-1]
            $r2.Downloaded | Should -Be 1
            (Get-Item -LiteralPath $budget).Length | Should -Be (2MB)
        }
        finally {
            foreach ($item in $fake.Items['list-documents']) {
                if ($item.FieldValues.FileRef -like '*Budget*') { $item.FieldValues.File_x0020_Size = '100' }
            }
            $fake.Content['/Shared Documents/Finance/Budget: 2026.xlsx'] = 100
        }
    }

    It 'never replaces an existing file with an unverified download (-RedownloadSizeMismatch)' {
        $null = Invoke-SPOExport @params
        $budget = [System.IO.Path]::Combine($rootLib, 'Finance', 'Budget_ 2026.xlsx')
        foreach ($item in $fake.Items['list-documents']) {
            if ($item.FieldValues.FileRef -like '*Budget*') { $item.FieldValues.File_x0020_Size = [string](3MB) }
        }
        # SharePoint now reports 3 MB but serves 2 MB: the new download fails verification.
        $fake.Content['/Shared Documents/Finance/Budget: 2026.xlsx'] = 2MB

        try {
            Start-Sleep -Seconds 1
            $r = @(Invoke-SPOExport @params -ReprocessCompletedLibraries -RedownloadSizeMismatch -MaxDownloadAttempts 2 -WarningAction SilentlyContinue)[-1]
            $r.Failed | Should -Be 1
            $r.Downloaded | Should -Be 0
            (Get-Item -LiteralPath $budget).Length | Should -Be 100
            Test-Path -LiteralPath "$budget.partial" | Should -BeFalse
        }
        finally {
            foreach ($item in $fake.Items['list-documents']) {
                if ($item.FieldValues.FileRef -like '*Budget*') { $item.FieldValues.File_x0020_Size = '100' }
            }
            $fake.Content['/Shared Documents/Finance/Budget: 2026.xlsx'] = 100
        }
    }

    It 'keeps a size-mismatched download of a new file and logs it' {
        foreach ($item in $fake.Items['list-documents']) {
            if ($item.FieldValues.FileRef -like '*readme*') { $item.FieldValues.File_x0020_Size = [string](3MB) }
        }
        try {
            $r = @(Invoke-SPOExport @params)[-1]
            $r.Downloaded | Should -Be 6
            $r.Mismatched | Should -Be 1
            (Get-Item -LiteralPath ([System.IO.Path]::Combine($rootLib, 'readme.txt'))).Length | Should -Be 10
            @(Import-Csv -LiteralPath (Get-ChildItem -LiteralPath $logRoot -Filter 'export-mismatches-*.csv').FullName)[0].Action | Should -Be 'DownloadedSizeMismatch'
        }
        finally {
            foreach ($item in $fake.Items['list-documents']) {
                if ($item.FieldValues.FileRef -like '*readme*') { $item.FieldValues.File_x0020_Size = '10' }
            }
        }
    }

    It 'skips and logs files under SkipFolderRef and SkipFileRef' {
        $r = @(Invoke-SPOExport @params -SkipFolderRef '/Shared Documents/Finance' -SkipFileRef '/Shared Documents/readme.txt')[-1]
        $r.Downloaded | Should -Be 4
        $errors = @(Import-Csv -LiteralPath (Get-ChildItem -LiteralPath $logRoot -Filter 'export-errors-*.csv').FullName)
        @($errors | Where-Object Stage -EQ 'SkipList').Count | Should -Be 2
    }

    It 'records failed downloads and continues' {
        $fake.Content.Remove('/Shared Documents/readme.txt')
        try {
            $r = @(Invoke-SPOExport @params -MaxDownloadAttempts 1 -WarningAction SilentlyContinue)[-1]
            $r.Failed | Should -Be 1
            $r.Downloaded | Should -Be 5
            $errors = @(Import-Csv -LiteralPath (Get-ChildItem -LiteralPath $logRoot -Filter 'export-errors-*.csv').FullName)
            ($errors | Where-Object Stage -EQ 'Download').Target | Should -Be '/Shared Documents/readme.txt'
        }
        finally {
            $fake.Content['/Shared Documents/readme.txt'] = 10
        }
    }

    It 'honours -ExcludeHiddenLibraries, -OnlyWebUrl and -OnlyLibraryTitle' {
        $r = @(Invoke-SPOExport @params -ExcludeHiddenLibraries -OnlyWebUrl 'https://contoso.sharepoint.com/' -OnlyLibraryTitle 'Documents')[-1]
        $r.Webs | Should -Be 1
        $r.Libraries | Should -Be 1
        $r.Downloaded | Should -Be 4
    }

    It 'downloads nothing with -WhatIf, writes a plan, and does not mark libraries completed' {
        $r = @(Invoke-SPOExport @params -WhatIf)[-1]
        $r.WhatIf | Should -BeTrue
        $r.Planned | Should -Be 6
        $r.Downloaded | Should -Be 0
        $fake.DownloadCalls.Count | Should -Be 0
        Test-Path -LiteralPath $exportRoot | Should -BeFalse
        @(Import-Csv -LiteralPath (Get-ChildItem -LiteralPath $logRoot -Filter 'export-planned-*.csv').FullName) | Should -HaveCount 6
        @(Import-Csv -LiteralPath (Get-ChildItem -LiteralPath $logRoot -Filter 'export-libraries-*.csv').FullName).Status | Should -Not -Contain 'Completed'
    }

    It 'discovers sites through the tenant admin URL when no SiteUrl is given' {
        Mock -ModuleName SPOExport Get-PnPTenantSite { [pscustomobject]@{ Url = 'https://contoso.sharepoint.com'; Template = 'STS#3' } }
        $params.Remove('SiteUrl')
        $r = @(Invoke-SPOExport @params -TenantAdminUrl 'https://contoso-admin.sharepoint.com')[-1]
        $r.Webs | Should -Be 2
        $fake.ConnectCalls | Should -Contain 'https://contoso-admin.sharepoint.com'
    }
}
