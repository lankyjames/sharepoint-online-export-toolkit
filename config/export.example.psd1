# SPOExport configuration example.
#
# Copy to config/export.psd1 (ignored by git) and edit. Every value here is a
# fictional placeholder. Do not commit real tenant names, client IDs or paths.
# The file is read with Import-PowerShellDataFile: data only, no code.
@{
    # How to authenticate. See docs/app-registration.md.
    Connection = @{
        # 'Certificate' (app-only, recommended for long exports) or 'Interactive'.
        AuthMode                 = 'Interactive'
        # Application (client) ID of YOUR Entra ID app registration.
        ClientId                 = '00000000-0000-0000-0000-000000000000'
        # Required for Certificate; optional for Interactive.
        Tenant                   = 'contoso.onmicrosoft.com'
        # Certificate mode: set exactly one of these. The PFX password is never stored
        # here; the entry scripts prompt for it (-CertificatePassword).
        CertificateThumbprint    = ''
        CertificatePath          = ''
        MaxConnectAttempts       = 3
        ConnectRetryDelaySeconds = 5
    }

    # Shared by all commands. Keys a command does not accept are ignored.
    Common     = @{
        TenantAdminUrl        = 'https://contoso-admin.sharepoint.com'
        # Leave empty to discover all site collections through TenantAdminUrl.
        SiteUrl               = @(
            # 'https://contoso.sharepoint.com'
            # 'https://contoso.sharepoint.com/sites/projects'
        )
        IncludeSubWebs        = $true
        ExcludeSiteUrlPattern = @(
            # '*/sites/archive-*'
        )
        ExportRoot            = 'D:\SPOExport'
        # Keep logs outside ExportRoot.
        LogRoot               = 'D:\SPOExport-Logs'
        # Must stay the same for export, audit and repair.
        MaxPathPartLength     = 80
        ExcludeLibraryTitle   = @()
    }

    # Invoke-SPOExport
    Export     = @{
        ExcludeHiddenLibraries = $false
        # Known problem folders and files (server-relative), skipped and logged.
        SkipFolderRef          = @(
            # '/sites/projects/Shared Documents/Large archives'
        )
        SkipFileRef            = @()
        ApproximateMatch       = $false
        RedownloadSizeMismatch = $false
        MaxDownloadAttempts    = 5
        RetryDelaySeconds      = 30
    }

    # Invoke-SPOExportAudit
    Audit      = @{
        ApproximateMatch = $false
        LogPresentFiles  = $false
    }

    # Invoke-SPOExportRepair (input CSV paths are usually passed on the command line)
    Repair     = @{
        ExcludeExtension    = @()
        MaxFileSizeGB       = 0
        MaxDownloadAttempts = 2
        RetryDelaySeconds   = 30
        SizeMismatchAction  = 'Discard'
    }

    # Invoke-SPOZipValidation (scan path defaults to ExportRoot in the entry script)
    Zip        = @{
        Method       = 'Auto'
        SevenZipPath = ''
        Deep         = $false
        LogValidZips = $false
    }

    # Grant-SPOExportSiteAdmin / Revoke-SPOExportSiteAdmin
    SiteAdmin  = @{
        UserPrincipalName = 'export.admin@contoso.com'
        # Grants need an explicit scope: Common.SiteUrl / -SiteUrl, or AllSites = $true.
        AllSites          = $false
        ManifestPath      = 'D:\SPOExport-Logs\site-admin-manifest.csv'
    }
}
