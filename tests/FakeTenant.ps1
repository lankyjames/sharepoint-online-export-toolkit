<#
.SYNOPSIS
    Builds an in-memory fictional tenant and mocks the PnP stubs against it.
.DESCRIPTION
    Dot-source inside a Pester BeforeAll block, after PnP.Stubs.ps1 and the module
    have been loaded. Defines $fake (tenant data and call records) and registers
    mocks in the SPOExport module scope. All names are fictional (contoso.com).

    Tenant layout:
      https://contoso.sharepoint.com            root web 'Team Site'
        Documents (/Shared Documents)           folders Finance, Empty; 4 files
                                                ('a#b.txt' and 'a%b.txt' collide
                                                after sanitization)
        Preservation Hold Library (hidden)      1 file
        Tasks (generic list, BaseTemplate 100)  ignored
      https://contoso.sharepoint.com/projects   subweb 'Projects'
        Documents (/projects/Shared Documents)  1 file
.NOTES
    Get-PnPFile writes zero-filled files of the configured size, or throws a
    404-style error for unknown URLs.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Variables are consumed by the dot-sourcing test file.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helper builds in-memory fixtures only.')]
[CmdletBinding()]
param()

function New-FakeItem {
    param([string]$FileRef, [long]$Size = -1, [switch]$Folder)
    $values = @{
        FileRef     = $FileRef
        FileLeafRef = $FileRef.Split('/')[-1]
        FSObjType   = if ($Folder) { 1 } else { 0 }
    }
    if (-not $Folder -and $Size -ge 0) {
        $values['File_x0020_Size'] = [string]$Size
    }
    [pscustomobject]@{ FieldValues = $values }
}

$rootUrl = 'https://contoso.sharepoint.com'
$projectsUrl = 'https://contoso.sharepoint.com/projects'
$docsId = 'list-documents'
$holdId = 'list-preservation-hold'
$tasksId = 'list-tasks'
$projectDocsId = 'list-project-documents'

$fake = @{
    CurrentUrl    = ''
    ConnectCalls  = [System.Collections.Generic.List[string]]::new()
    DownloadCalls = [System.Collections.Generic.List[string]]::new()
    Webs          = @{
        $rootUrl     = [pscustomobject]@{ Title = 'Team Site'; Url = $rootUrl; ServerRelativeUrl = '/' }
        $projectsUrl = [pscustomobject]@{ Title = 'Projects'; Url = $projectsUrl; ServerRelativeUrl = '/projects' }
    }
    SubWebs       = @{
        $rootUrl     = @([pscustomobject]@{ Title = 'Projects'; Url = $projectsUrl; ServerRelativeUrl = '/projects' })
        $projectsUrl = @()
    }
    Lists         = @{
        $rootUrl     = @(
            [pscustomobject]@{ Title = 'Documents'; Id = $docsId; Hidden = $false; BaseTemplate = 101; ItemCount = 7; RootFolder = [pscustomobject]@{ ServerRelativeUrl = '/Shared Documents' } }
            [pscustomobject]@{ Title = 'Preservation Hold Library'; Id = $holdId; Hidden = $true; BaseTemplate = 101; ItemCount = 1; RootFolder = [pscustomobject]@{ ServerRelativeUrl = '/PreservationHoldLibrary' } }
            [pscustomobject]@{ Title = 'Tasks'; Id = $tasksId; Hidden = $false; BaseTemplate = 100; ItemCount = 0; RootFolder = [pscustomobject]@{ ServerRelativeUrl = '/Lists/Tasks' } }
        )
        $projectsUrl = @(
            [pscustomobject]@{ Title = 'Documents'; Id = $projectDocsId; Hidden = $false; BaseTemplate = 101; ItemCount = 1; RootFolder = [pscustomobject]@{ ServerRelativeUrl = '/projects/Shared Documents' } }
        )
    }
    Items         = @{
        "$docsId"        = @(
            New-FakeItem -FileRef '/Shared Documents/Finance' -Folder
            New-FakeItem -FileRef '/Shared Documents/Empty' -Folder
            New-FakeItem -FileRef '/Shared Documents/Finance/Budget: 2026.xlsx' -Size 100
            New-FakeItem -FileRef '/Shared Documents/readme.txt' -Size 10
            New-FakeItem -FileRef '/Shared Documents/a#b.txt' -Size 5
            New-FakeItem -FileRef '/Shared Documents/a%b.txt' -Size 6
        )
        "$holdId"        = @(New-FakeItem -FileRef '/PreservationHoldLibrary/held.docx' -Size 30)
        "$projectDocsId" = @(New-FakeItem -FileRef '/projects/Shared Documents/plan.docx' -Size 20)
    }
    Content       = @{
        '/Shared Documents/Finance/Budget: 2026.xlsx' = 100
        '/Shared Documents/readme.txt'                = 10
        '/Shared Documents/a#b.txt'                   = 5
        '/Shared Documents/a%b.txt'                   = 6
        '/PreservationHoldLibrary/held.docx'          = 30
        '/projects/Shared Documents/plan.docx'        = 20
    }
}

Mock -ModuleName SPOExport Connect-PnPOnline {
    $fake.CurrentUrl = $Url.TrimEnd('/')
    $fake.ConnectCalls.Add($fake.CurrentUrl)
}
Mock -ModuleName SPOExport Disconnect-PnPOnline { }
Mock -ModuleName SPOExport Get-PnPWeb { $fake.Webs[$fake.CurrentUrl] }
Mock -ModuleName SPOExport Get-PnPSubWeb { $fake.SubWebs[$fake.CurrentUrl] }
Mock -ModuleName SPOExport Get-PnPList { $fake.Lists[$fake.CurrentUrl] }
Mock -ModuleName SPOExport Get-PnPListItem { $fake.Items["$List"] }
Mock -ModuleName SPOExport Get-PnPFile {
    $fake.DownloadCalls.Add($Url)
    if (-not $fake.Content.ContainsKey($Url)) {
        throw "404 File Not Found: $Url"
    }
    [System.IO.File]::WriteAllBytes((Join-Path -Path $Path -ChildPath $FileName), [byte[]]::new($fake.Content[$Url]))
}
Mock -ModuleName SPOExport Get-PnPContext { throw 'CSOM not available in tests' }
