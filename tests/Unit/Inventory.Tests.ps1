[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares variables between BeforeAll/BeforeEach and It blocks; the analyzer cannot follow that.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'InModuleScope parameters are used inside nested script blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers only create fixtures in TestDrive.')]
param()

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath '../Stubs/PnP.Stubs.ps1')
    Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../src/SPOExport/SPOExport.psd1') -Force
}

Describe 'Select-SPOTenantSite' {
    BeforeAll {
        $sites = @(
            [pscustomobject]@{ Url = 'https://contoso.sharepoint.com/'; Template = 'SITEPAGEPUBLISHING#0' }
            [pscustomobject]@{ Url = 'https://contoso.sharepoint.com/sites/hr'; Template = 'GROUP#0' }
            [pscustomobject]@{ Url = 'https://contoso.sharepoint.com/sites/old'; Template = 'REDIRECTSITE#0' }
            [pscustomobject]@{ Url = 'https://contoso-my.sharepoint.com/personal/alex_example_com'; Template = 'SPSPERS#10' }
            [pscustomobject]@{ Url = 'https://contoso.sharepoint.com/sites/archive-2019'; Template = 'STS#3' }
            [pscustomobject]@{ Url = 'https://contoso.sharepoint.com/sites/hr'; Template = 'GROUP#0' }
        )
    }

    It 'drops redirect and personal sites, de-duplicates and sorts' {
        InModuleScope SPOExport -Parameters @{ Sites = $sites } {
            param($Sites)
            Select-SPOTenantSite -Site $Sites | Should -BeExactly @(
                'https://contoso.sharepoint.com'
                'https://contoso.sharepoint.com/sites/archive-2019'
                'https://contoso.sharepoint.com/sites/hr'
            )
        }
    }

    It 'keeps personal sites with -IncludePersonalSites and applies exclusions' {
        InModuleScope SPOExport -Parameters @{ Sites = $sites } {
            param($Sites)
            $r = Select-SPOTenantSite -Site $Sites -IncludePersonalSites -ExcludeUrlPattern '*/sites/archive*'
            $r | Should -Contain 'https://contoso-my.sharepoint.com/personal/alex_example_com'
            $r | Should -Not -Contain 'https://contoso.sharepoint.com/sites/archive-2019'
        }
    }
}

Describe 'Get-SPOSiteUrlList' {
    BeforeAll {
        $conn = New-SPOConnectionSetting -ClientId '00000000-0000-0000-0000-000000000000' -ConnectRetryDelaySeconds 0
    }

    It 'uses explicit site URLs without connecting' {
        Mock -ModuleName SPOExport Connect-SPOExportSite { }
        InModuleScope SPOExport -Parameters @{ Conn = $conn } {
            param($Conn)
            Get-SPOSiteUrlList -ConnectionSetting $Conn -SiteUrl 'https://contoso.sharepoint.com/sites/b/', 'https://contoso.sharepoint.com/sites/a' |
                Should -BeExactly @('https://contoso.sharepoint.com/sites/a', 'https://contoso.sharepoint.com/sites/b')
        }
        Should -Invoke -ModuleName SPOExport Connect-SPOExportSite -Times 0 -Exactly
    }

    It 'discovers sites through the tenant admin URL' {
        Mock -ModuleName SPOExport Connect-SPOExportSite { }
        Mock -ModuleName SPOExport Get-PnPTenantSite {
            [pscustomobject]@{ Url = 'https://contoso.sharepoint.com/sites/a'; Template = 'STS#3' }
            [pscustomobject]@{ Url = 'https://contoso.sharepoint.com/sites/r'; Template = 'REDIRECTSITE#0' }
        }
        InModuleScope SPOExport -Parameters @{ Conn = $conn } {
            param($Conn)
            Get-SPOSiteUrlList -ConnectionSetting $Conn -TenantAdminUrl 'https://contoso-admin.sharepoint.com' | Should -BeExactly @('https://contoso.sharepoint.com/sites/a')
        }
        Should -Invoke -ModuleName SPOExport Connect-SPOExportSite -Times 1 -Exactly -ParameterFilter { $Url -eq 'https://contoso-admin.sharepoint.com' }
    }

    It 'throws when neither SiteUrl nor TenantAdminUrl is given' {
        InModuleScope SPOExport -Parameters @{ Conn = $conn } {
            param($Conn)
            { Get-SPOSiteUrlList -ConnectionSetting $Conn } | Should -Throw '*TenantAdminUrl*'
        }
    }
}

Describe 'Select-SPODocumentLibrary' {
    BeforeAll {
        $lists = @(
            [pscustomobject]@{ Title = 'Documents'; Id = 1; Hidden = $false; BaseTemplate = 101; ItemCount = 5; RootFolder = [pscustomobject]@{ ServerRelativeUrl = '/Shared Documents' } }
            [pscustomobject]@{ Title = 'Preservation Hold Library'; Id = 2; Hidden = $true; BaseTemplate = 101; ItemCount = 1; RootFolder = [pscustomobject]@{ ServerRelativeUrl = '/PreservationHoldLibrary' } }
            [pscustomobject]@{ Title = 'Tasks'; Id = 3; Hidden = $false; BaseTemplate = 100; ItemCount = 0; RootFolder = [pscustomobject]@{ ServerRelativeUrl = '/Lists/Tasks' } }
            [pscustomobject]@{ Title = 'Form Templates'; Id = 4; Hidden = $false; BaseTemplate = 101; ItemCount = 0; RootFolder = [pscustomobject]@{ ServerRelativeUrl = '/FormServerTemplates' } }
        )
    }

    It 'includes hidden document libraries by default and ignores other list types' {
        InModuleScope SPOExport -Parameters @{ Lists = $lists } {
            param($Lists)
            (Select-SPODocumentLibrary -List $Lists).Title | Should -BeExactly @('Documents', 'Preservation Hold Library', 'Form Templates')
        }
    }

    It 'applies hidden, title and single-library filters' {
        InModuleScope SPOExport -Parameters @{ Lists = $lists } {
            param($Lists)
            (Select-SPODocumentLibrary -List $Lists -ExcludeHidden -ExcludeTitle 'Form Templates').Title | Should -BeExactly @('Documents')
            (Select-SPODocumentLibrary -List $Lists -OnlyTitle 'Form Templates').RootFolderUrl | Should -BeExactly '/FormServerTemplates'
        }
    }
}

Describe 'ConvertTo-SPOSourceItem' {
    It 'maps folders, files and missing sizes' {
        InModuleScope SPOExport {
            $items = @(
                [pscustomobject]@{ FieldValues = @{ FileRef = '/D/F'; FileLeafRef = 'F'; FSObjType = 1 } }
                [pscustomobject]@{ FieldValues = @{ FileRef = '/D/F/a.txt'; FileLeafRef = 'a.txt'; FSObjType = '0'; File_x0020_Size = '1,024' } }
                [pscustomobject]@{ FieldValues = @{ FileRef = '/D/b.txt'; FSObjType = 0 } }
                [pscustomobject]@{ FieldValues = @{ FileRef = ''; FSObjType = 0 } }
            )
            $r = @($items | ConvertTo-SPOSourceItem)
            $r | Should -HaveCount 3
            $r[0].IsFolder | Should -BeTrue
            $r[1].Size | Should -Be 1024
            $r[2].Size | Should -Be -1
            $r[2].LeafName | Should -Be 'b.txt'
        }
    }
}

Describe 'Get-SPOLibraryItemPlan' {
    It 'maps items to local paths and resolves file name collisions deterministically' {
        InModuleScope SPOExport -Parameters @{ Root = (Join-Path $TestDrive 'lib') } {
            param($Root)
            $items = @(
                [pscustomobject]@{ FileRef = '/D'; LeafName = 'D'; IsFolder = $true; Size = -1 }
                [pscustomobject]@{ FileRef = '/D/Sub: A'; LeafName = 'Sub: A'; IsFolder = $true; Size = -1 }
                [pscustomobject]@{ FileRef = '/D/Sub: A/x.txt'; LeafName = 'x.txt'; IsFolder = $false; Size = 1 }
                [pscustomobject]@{ FileRef = '/D/a#b.txt'; LeafName = 'a#b.txt'; IsFolder = $false; Size = 2 }
                [pscustomobject]@{ FileRef = '/D/a%b.txt'; LeafName = 'a%b.txt'; IsFolder = $false; Size = 3 }
                [pscustomobject]@{ FileRef = '/D/a_b.txt'; LeafName = 'a_b.txt'; IsFolder = $false; Size = 4 }
            )
            $plan = @(Get-SPOLibraryItemPlan -Item $items -LibraryRootUrl '/D' -LibraryLocalRoot $Root)
            $plan | Should -HaveCount 5

            ($plan | Where-Object FileRef -EQ '/D/Sub: A').TargetPath | Should -Be ([System.IO.Path]::Combine($Root, 'Sub_ A'))
            ($plan | Where-Object FileRef -EQ '/D/Sub: A/x.txt').TargetPath | Should -Be ([System.IO.Path]::Combine($Root, 'Sub_ A', 'x.txt'))

            # The unchanged name keeps its clean path; changed names get distinct hash suffixes.
            ($plan | Where-Object FileRef -EQ '/D/a_b.txt').TargetPath | Should -Be ([System.IO.Path]::Combine($Root, 'a_b.txt'))
            $hash = ($plan | Where-Object FileRef -EQ '/D/a#b.txt').TargetPath
            $pct = ($plan | Where-Object FileRef -EQ '/D/a%b.txt').TargetPath
            $hash | Should -Match 'a_b_[0-9a-f]{8}\.txt$'
            $pct | Should -Match 'a_b_[0-9a-f]{8}\.txt$'
            $hash | Should -Not -Be $pct
            @($plan | Where-Object Collision).Count | Should -Be 3

            # Order independence.
            $reversed = @(Get-SPOLibraryItemPlan -Item ($items[($items.Count - 1)..0]) -LibraryRootUrl '/D' -LibraryLocalRoot $Root)
            ($reversed | Where-Object FileRef -EQ '/D/a#b.txt').TargetPath | Should -Be $hash
        }
    }
}

Describe 'Get-SPOCompletedLibraryIndex' {
    It 'indexes only Completed rows from earlier export library logs' {
        $logRoot = Join-Path $TestDrive 'logs'
        $null = New-Item -ItemType Directory -Path $logRoot
        @(
            [pscustomobject]@{ Timestamp = '2026-01-01T00:00:00'; WebUrl = 'https://contoso.sharepoint.com/'; Library = 'Documents'; Status = 'Completed' }
            [pscustomobject]@{ Timestamp = '2026-01-01T00:00:00'; WebUrl = 'https://contoso.sharepoint.com'; Library = 'Archive'; Status = 'Failed' }
        ) | Export-Csv -LiteralPath (Join-Path $logRoot 'export-libraries-20260101-000000.csv') -NoTypeInformation
        [pscustomobject]@{ WebUrl = 'https://contoso.sharepoint.com'; Library = 'Other'; Status = 'Completed' } |
            Export-Csv -LiteralPath (Join-Path $logRoot 'audit-summary-20260101-000000.csv') -NoTypeInformation

        InModuleScope SPOExport -Parameters @{ LogRoot = $logRoot } {
            param($LogRoot)
            $index = Get-SPOCompletedLibraryIndex -LogRoot $LogRoot
            $index.Keys | Should -BeExactly @('https://contoso.sharepoint.com|documents')
        }
    }

    It 'returns an empty index for a missing folder' {
        InModuleScope SPOExport -Parameters @{ LogRoot = (Join-Path $TestDrive 'nope') } {
            param($LogRoot)
            (Get-SPOCompletedLibraryIndex -LogRoot $LogRoot).Count | Should -Be 0
        }
    }
}
