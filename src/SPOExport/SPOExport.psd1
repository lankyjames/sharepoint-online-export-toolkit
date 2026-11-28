@{
    RootModule        = 'SPOExport.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '5b0f6c1e-8a43-4f0e-9d2b-7c51a3e9b260'
    Author            = 'lankyjames'
    Copyright         = '(c) 2026 lankyjames. MIT License.'
    Description       = 'Export SharePoint Online document libraries to local disk and verify the export: resumable download, audit against the source, repair from audit CSVs, ZIP validation.'
    PowerShellVersion = '7.2'
    FunctionsToExport = @(
        'Grant-SPOExportSiteAdmin'
        'Import-SPOExportConfig'
        'Invoke-SPOExport'
        'Invoke-SPOExportAudit'
        'Invoke-SPOExportRepair'
        'Invoke-SPOZipValidation'
        'New-SPOConnectionSetting'
        'Revoke-SPOExportSiteAdmin'
        'Test-SPOZipArchive'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags         = @('SharePoint', 'SharePointOnline', 'PnP', 'Export', 'Migration', 'M365')
            LicenseUri   = 'https://opensource.org/licenses/MIT'
            ReleaseNotes = 'Initial release. See CHANGELOG.md.'
        }
    }
}
