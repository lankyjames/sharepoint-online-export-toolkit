[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares variables between BeforeAll/BeforeEach and It blocks; the analyzer cannot follow that.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'InModuleScope parameters are used inside nested script blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers only create fixtures in TestDrive.')]
param()

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath '../Stubs/PnP.Stubs.ps1')
    Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../src/SPOExport/SPOExport.psd1') -Force
    $conn = New-SPOConnectionSetting -ClientId '00000000-0000-0000-0000-000000000000' -ConnectRetryDelaySeconds 0
    $upn = 'export.admin@contoso.com'
    $admin = 'https://contoso-admin.sharepoint.com'
}

Describe 'Test-SPOUserInAdminList' {
    It 'matches Email, UserPrincipalName or the LoginName claim, case-insensitively' {
        InModuleScope SPOExport {
            $admins = @(
                [pscustomobject]@{ LoginName = 'i:0#.f|membership|alex@contoso.com'; Email = '' }
                [pscustomobject]@{ LoginName = 'c:0t.c|tenant|00000000'; Email = 'Export.Admin@Contoso.com' }
            )
            Test-SPOUserInAdminList -Admin $admins -UserPrincipalName 'alex@contoso.com' | Should -BeTrue
            Test-SPOUserInAdminList -Admin $admins -UserPrincipalName 'export.admin@contoso.com' | Should -BeTrue
            Test-SPOUserInAdminList -Admin $admins -UserPrincipalName 'sam@contoso.com' | Should -BeFalse
            Test-SPOUserInAdminList -Admin @() -UserPrincipalName 'sam@contoso.com' | Should -BeFalse
        }
    }
}

Describe 'Grant-SPOExportSiteAdmin' {
    BeforeEach {
        $state = @{ Current = '' }
        $manifest = Join-Path $TestDrive ('manifest-' + [guid]::NewGuid().ToString('N') + '.csv')
        Mock -ModuleName SPOExport Connect-PnPOnline { $state.Current = $Url }
        Mock -ModuleName SPOExport Disconnect-PnPOnline { }
        Mock -ModuleName SPOExport Get-PnPWeb { [pscustomobject]@{ Title = 'x' } }
        Mock -ModuleName SPOExport Get-PnPTenantSite {
            [pscustomobject]@{ Url = 'https://contoso.sharepoint.com/sites/a'; Template = 'STS#3' }
            [pscustomobject]@{ Url = 'https://contoso.sharepoint.com/sites/b'; Template = 'GROUP#0' }
            [pscustomobject]@{ Url = 'https://contoso.sharepoint.com/sites/c'; Template = 'GROUP#0' }
            [pscustomobject]@{ Url = 'https://contoso-my.sharepoint.com/personal/alex_contoso_com'; Template = 'SPSPERS#10' }
        }
        Mock -ModuleName SPOExport Get-PnPSiteCollectionAdmin {
            switch -Wildcard ($state.Current) {
                '*/sites/a' { [pscustomobject]@{ LoginName = 'i:0#.f|membership|export.admin@contoso.com'; Email = 'export.admin@contoso.com' } }
                '*/sites/b' { [pscustomobject]@{ LoginName = 'i:0#.f|membership|alex@contoso.com'; Email = 'alex@contoso.com' } }
                default { throw '(403) Access denied' }
            }
        }
        Mock -ModuleName SPOExport Set-PnPTenantSite { }
    }

    It 'previews without -Apply: no changes and no manifest' {
        $r = @(Grant-SPOExportSiteAdmin -ConnectionSetting $conn -TenantAdminUrl $admin -UserPrincipalName $upn -ManifestPath $manifest -AllSites -WarningAction SilentlyContinue)
        $r | Should -HaveCount 3
        ($r | Where-Object SiteUrl -Like '*/sites/a').Action | Should -Be 'NoChange'
        ($r | Where-Object SiteUrl -Like '*/sites/b').Action | Should -Be 'WouldGrant'
        ($r | Where-Object SiteUrl -Like '*/sites/c').PreState | Should -Be 'Unknown'
        Should -Invoke -ModuleName SPOExport Set-PnPTenantSite -Times 0 -Exactly
        Test-Path -LiteralPath $manifest | Should -BeFalse
    }

    It 'never includes OneDrive personal sites' {
        $r = @(Grant-SPOExportSiteAdmin -ConnectionSetting $conn -TenantAdminUrl $admin -UserPrincipalName $upn -ManifestPath $manifest -AllSites -WarningAction SilentlyContinue)
        $r.SiteUrl | Should -Not -Contain 'https://contoso-my.sharepoint.com/personal/alex_contoso_com'
    }

    It 'grants only where needed with -Apply and records before-state in the manifest' {
        $r = @(Grant-SPOExportSiteAdmin -ConnectionSetting $conn -TenantAdminUrl $admin -UserPrincipalName $upn -ManifestPath $manifest -AllSites -Apply -Confirm:$false -WarningAction SilentlyContinue)
        Should -Invoke -ModuleName SPOExport Set-PnPTenantSite -Times 2 -Exactly
        Should -Invoke -ModuleName SPOExport Set-PnPTenantSite -Times 0 -Exactly -ParameterFilter { $Identity -like '*/sites/a' }
        ($r | Where-Object SiteUrl -Like '*/sites/a').Action | Should -Be 'AlreadyAdmin'

        $rows = @(Import-Csv -LiteralPath $manifest)
        $rows | Should -HaveCount 3
        ($rows | Where-Object SiteUrl -Like '*/sites/b').PreState | Should -Be 'NotAdmin'
        ($rows | Where-Object SiteUrl -Like '*/sites/b').Action | Should -Be 'Granted'
    }

    It 'changes nothing with -Apply -WhatIf' {
        $null = Grant-SPOExportSiteAdmin -ConnectionSetting $conn -TenantAdminUrl $admin -UserPrincipalName $upn -ManifestPath $manifest -AllSites -Apply -WhatIf -WarningAction SilentlyContinue
        Should -Invoke -ModuleName SPOExport Set-PnPTenantSite -Times 0 -Exactly
        Test-Path -LiteralPath $manifest | Should -BeFalse
    }

    It 'records failures and continues' {
        Mock -ModuleName SPOExport Set-PnPTenantSite { throw 'Site is locked' } -ParameterFilter { $Identity -like '*/sites/b' }
        $r = @(Grant-SPOExportSiteAdmin -ConnectionSetting $conn -TenantAdminUrl $admin -UserPrincipalName $upn -ManifestPath $manifest -AllSites -Apply -Confirm:$false -WarningAction SilentlyContinue)
        ($r | Where-Object SiteUrl -Like '*/sites/b').Action | Should -Be 'Failed'
        ($r | Where-Object SiteUrl -Like '*/sites/c').Action | Should -Be 'Granted'
    }

    It 'requires an explicit scope: -SiteUrl or -AllSites, not neither or both' {
        { Grant-SPOExportSiteAdmin -ConnectionSetting $conn -TenantAdminUrl $admin -UserPrincipalName $upn -ManifestPath $manifest -WarningAction SilentlyContinue } | Should -Throw '*-AllSites*'
        { Grant-SPOExportSiteAdmin -ConnectionSetting $conn -TenantAdminUrl $admin -UserPrincipalName $upn -ManifestPath $manifest -SiteUrl 'https://contoso.sharepoint.com/sites/b' -AllSites } | Should -Throw '*not both*'
        Should -Invoke -ModuleName SPOExport Get-PnPTenantSite -Times 0 -Exactly
    }

    It 'limits the grant to the given -SiteUrl list' {
        $r = @(Grant-SPOExportSiteAdmin -ConnectionSetting $conn -TenantAdminUrl $admin -UserPrincipalName $upn -ManifestPath $manifest -SiteUrl 'https://contoso.sharepoint.com/sites/b' -Apply -Confirm:$false -WarningAction SilentlyContinue)
        $r | Should -HaveCount 1
        Should -Invoke -ModuleName SPOExport Set-PnPTenantSite -Times 1 -Exactly -ParameterFilter { $Identity -like '*/sites/b' }
        Should -Invoke -ModuleName SPOExport Get-PnPTenantSite -Times 0 -Exactly
    }

    It 'rejects an invalid tenant admin URL' {
        { Grant-SPOExportSiteAdmin -ConnectionSetting $conn -TenantAdminUrl 'https://contoso.sharepoint.com' -UserPrincipalName $upn -ManifestPath $manifest } | Should -Throw
    }
}

Describe 'Revoke-SPOExportSiteAdmin' {
    BeforeEach {
        $manifest = Join-Path $TestDrive ('manifest-' + [guid]::NewGuid().ToString('N') + '.csv')
        @(
            [pscustomobject]@{ Timestamp = 't'; SiteUrl = 'https://contoso.sharepoint.com/sites/a'; UserPrincipalName = $upn; PreState = 'AlreadyAdmin'; Action = 'AlreadyAdmin'; Error = '' }
            [pscustomobject]@{ Timestamp = 't'; SiteUrl = 'https://contoso.sharepoint.com/sites/b'; UserPrincipalName = $upn; PreState = 'NotAdmin'; Action = 'Granted'; Error = '' }
            [pscustomobject]@{ Timestamp = 't'; SiteUrl = 'https://contoso.sharepoint.com/sites/c'; UserPrincipalName = $upn; PreState = 'Unknown'; Action = 'Granted'; Error = '' }
            [pscustomobject]@{ Timestamp = 't'; SiteUrl = 'https://contoso.sharepoint.com/sites/d'; UserPrincipalName = $upn; PreState = 'NotChecked'; Action = 'Granted'; Error = '' }
            [pscustomobject]@{ Timestamp = 't'; SiteUrl = 'https://contoso.sharepoint.com/sites/e'; UserPrincipalName = $upn; PreState = 'NotAdmin'; Action = 'Failed'; Error = 'x' }
        ) | Export-Csv -LiteralPath $manifest -NoTypeInformation

        Mock -ModuleName SPOExport Connect-PnPOnline { }
        Mock -ModuleName SPOExport Get-PnPWeb { [pscustomobject]@{ Title = 'x' } }
        Mock -ModuleName SPOExport Remove-PnPSiteCollectionAdmin { }
    }

    It 'previews without -Apply' {
        $r = @(Revoke-SPOExportSiteAdmin -ConnectionSetting $conn -ManifestPath $manifest -WarningAction SilentlyContinue)
        $r.SiteUrl | Should -BeExactly @('https://contoso.sharepoint.com/sites/b', 'https://contoso.sharepoint.com/sites/c')
        $r.Action | Should -Not -Contain 'Revoked'
        Should -Invoke -ModuleName SPOExport Remove-PnPSiteCollectionAdmin -Times 0 -Exactly
    }

    It 'revokes only grants made by the tool, never pre-existing admin rights' {
        $r = @(Revoke-SPOExportSiteAdmin -ConnectionSetting $conn -ManifestPath $manifest -Apply -Confirm:$false -WarningAction SilentlyContinue)
        @($r | Where-Object Action -EQ 'Revoked').Count | Should -Be 2
        Should -Invoke -ModuleName SPOExport Remove-PnPSiteCollectionAdmin -Times 2 -Exactly -ParameterFilter { $Owners -contains 'export.admin@contoso.com' }
        @(Import-Csv -LiteralPath "$manifest.revoke.csv") | Should -HaveCount 2
    }

    It 'includes unchecked grants only with -IncludeUnchecked' {
        $r = @(Revoke-SPOExportSiteAdmin -ConnectionSetting $conn -ManifestPath $manifest -IncludeUnchecked -WarningAction SilentlyContinue)
        $r.SiteUrl | Should -Contain 'https://contoso.sharepoint.com/sites/d'
    }

    It 'skips manifest rows that do not point at SharePoint Online' {
        [pscustomobject]@{ Timestamp = 't'; SiteUrl = 'https://attacker.example.com/sites/x'; UserPrincipalName = $upn; PreState = 'NotAdmin'; Action = 'Granted'; Error = '' } |
            Export-Csv -LiteralPath $manifest -Append -NoTypeInformation
        $r = @(Revoke-SPOExportSiteAdmin -ConnectionSetting $conn -ManifestPath $manifest -WarningAction SilentlyContinue)
        $r.SiteUrl | Should -Not -Contain 'https://attacker.example.com/sites/x'
    }

    It 'changes nothing with -Apply -WhatIf' {
        $null = Revoke-SPOExportSiteAdmin -ConnectionSetting $conn -ManifestPath $manifest -Apply -WhatIf -WarningAction SilentlyContinue
        Should -Invoke -ModuleName SPOExport Remove-PnPSiteCollectionAdmin -Times 0 -Exactly
        Test-Path -LiteralPath "$manifest.revoke.csv" | Should -BeFalse
    }
}
