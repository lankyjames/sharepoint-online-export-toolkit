function Grant-SPOExportSiteAdmin {
    <#
    .SYNOPSIS
        Adds an account as site collection administrator on every site in scope, with a
        revocation manifest. HIGH-IMPACT, PREVIEW BY DEFAULT.
    .DESCRIPTION
        An interactive export or audit can only read sites the signed-in account can
        access. A SharePoint or Global Administrator does not automatically have
        access to site content. This function adds the account as an additional site
        collection administrator through the tenant admin API (Set-PnPTenantSite -Owners).

        WARNING: this grants full control of every site in scope, including sites with
        confidential content. Prefer certificate-based app-only authentication with
        Sites.Read.All for exports, which needs no per-site grants at all. Use this only
        when delegated access is required, get approval from the data owner, and revoke
        the grants with Revoke-SPOExportSiteAdmin as soon as the export is verified.

        Safety controls:
        - Without -Apply, only reports what would change (no changes, no manifest).
        - With -Apply, every site goes through ShouldProcess (ConfirmImpact High, so you
          are prompted unless you pass -Confirm:$false). -WhatIf is honoured.
        - Before granting, the current admin list of each site is read (before state).
          Sites where the account is already admin are left alone and never revoked later.
        - Every action is appended to ManifestPath (before state, action, error). The
          manifest is the input for Revoke-SPOExportSiteAdmin.
        - OneDrive personal sites are never included.
        - Scope is explicit: pass -SiteUrl, or -AllSites for a tenant-wide grant.
    .PARAMETER ConnectionSetting
        Object from New-SPOConnectionSetting. Needs SharePoint admin rights.
    .PARAMETER TenantAdminUrl
        Tenant admin URL, for example https://contoso-admin.sharepoint.com.
    .PARAMETER UserPrincipalName
        Account to add, for example export.admin@contoso.com.
    .PARAMETER ManifestPath
        CSV manifest of changes (appended, never overwritten).
    .PARAMETER SiteUrl
        Site collections to grant on. Either SiteUrl or -AllSites is required.
    .PARAMETER AllSites
        Grant on every site collection found through TenantAdminUrl (except OneDrive and
        redirect sites). Required when SiteUrl is empty, so a tenant-wide grant is
        always an explicit choice.
    .PARAMETER ExcludeSiteUrlPattern
        Wildcard patterns of site URLs to skip.
    .PARAMETER Apply
        Make the changes. Without it, preview only.
    .PARAMETER SkipPreCheck
        Do not read the current admin list. Rows are recorded as 'NotChecked' and are
        only revoked with Revoke-SPOExportSiteAdmin -IncludeUnchecked.
    .EXAMPLE
        Grant-SPOExportSiteAdmin -ConnectionSetting $conn -TenantAdminUrl 'https://contoso-admin.sharepoint.com' -UserPrincipalName 'export.admin@contoso.com' -ManifestPath 'D:\SPOExport-Logs\site-admin-manifest.csv' -SiteUrl 'https://contoso.sharepoint.com/sites/projects'
        Preview for one site.
    .EXAMPLE
        Grant-SPOExportSiteAdmin -ConnectionSetting $conn -TenantAdminUrl 'https://contoso-admin.sharepoint.com' -UserPrincipalName 'export.admin@contoso.com' -ManifestPath 'D:\SPOExport-Logs\site-admin-manifest.csv' -AllSites -Apply
        Grants on every site collection, prompting per site.
    .NOTES
        Outputs one object per site with SiteUrl, PreState, Action and Error.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('SPOExport.ConnectionSetting')]
        [psobject]$ConnectionSetting,

        [Parameter(Mandatory)]
        [ValidatePattern('^https://[^/]+-admin\.sharepoint\.[a-z.]+/?$')]
        [string]$TenantAdminUrl,

        [Parameter(Mandatory)]
        [ValidatePattern('^[^@\s]+@[^@\s]+\.[^@\s]+$')]
        [string]$UserPrincipalName,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$ManifestPath,

        [Parameter()]
        [string[]]$SiteUrl,

        [Parameter()]
        [string[]]$ExcludeSiteUrlPattern,

        [Parameter()]
        [switch]$AllSites,

        [Parameter()]
        [switch]$Apply,

        [Parameter()]
        [switch]$SkipPreCheck
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    $explicitSites = @($SiteUrl | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($explicitSites.Count -eq 0 -and -not $AllSites) {
        throw 'Specify -SiteUrl, or -AllSites to grant on every site collection in the tenant.'
    }

    if ($explicitSites.Count -gt 0 -and $AllSites) {
        throw 'Use either -SiteUrl or -AllSites, not both.'
    }

    Test-SPOPnPAvailable
    Write-Warning "Grant-SPOExportSiteAdmin gives $UserPrincipalName FULL CONTROL of every site in scope. Revoke with Revoke-SPOExportSiteAdmin -ManifestPath '$ManifestPath' when finished."

    $sites = @(Get-SPOSiteUrlList -ConnectionSetting $ConnectionSetting -SiteUrl $SiteUrl -TenantAdminUrl $TenantAdminUrl -ExcludeSiteUrlPattern $ExcludeSiteUrlPattern |
            Where-Object { $_ -notlike '*-my.sharepoint.com*' -and $_ -notlike '*/personal/*' })

    $plan = foreach ($site in $sites) {
        if ($SkipPreCheck) {
            [pscustomobject]@{ SiteUrl = $site; PreState = 'NotChecked'; PreCheckError = '' }
        }
        else {
            $state = Get-SPOSiteAdminState -SiteUrl $site -UserPrincipalName $UserPrincipalName -ConnectionSetting $ConnectionSetting
            [pscustomobject]@{ SiteUrl = $site; PreState = $state.State; PreCheckError = $state.Error }
        }
    }
    $plan = @($plan)

    if (-not $Apply) {
        Write-Warning "Preview only: $(@($plan | Where-Object PreState -ne 'AlreadyAdmin').Count) of $($plan.Count) site(s) would be changed. Re-run with -Apply to make changes."
        foreach ($entry in $plan) {
            $action = if ($entry.PreState -eq 'AlreadyAdmin') { 'NoChange' } else { 'WouldGrant' }
            [pscustomobject]@{ SiteUrl = $entry.SiteUrl; UserPrincipalName = $UserPrincipalName; PreState = $entry.PreState; Action = $action; Error = $entry.PreCheckError }
        }
        return
    }

    $manifestFolder = Split-Path -Path $ManifestPath -Parent
    if ($manifestFolder -and -not $WhatIfPreference) {
        $null = New-Item -ItemType Directory -Path $manifestFolder -Force -WhatIf:$false -Confirm:$false
    }

    Connect-SPOExportSite -Url $TenantAdminUrl -ConnectionSetting $ConnectionSetting -Force

    foreach ($entry in $plan) {
        $action = 'NoChange'
        $errorText = ''

        if ($entry.PreState -eq 'AlreadyAdmin') {
            $action = 'AlreadyAdmin'
        }
        elseif ($PSCmdlet.ShouldProcess($entry.SiteUrl, "Add $UserPrincipalName as site collection administrator (before: $($entry.PreState))")) {
            try {
                Set-PnPTenantSite -Identity $entry.SiteUrl -Owners $UserPrincipalName -ErrorAction Stop
                $action = 'Granted'
            }
            catch {
                $action = 'Failed'
                $errorText = $_.Exception.Message
                Write-Warning "Grant failed for $($entry.SiteUrl): $errorText"
            }
        }
        else {
            $action = 'Declined'
        }

        $record = [ordered]@{ SiteUrl = $entry.SiteUrl; UserPrincipalName = $UserPrincipalName; PreState = $entry.PreState; Action = $action; Error = $errorText }
        if (-not $WhatIfPreference -and $action -ne 'Declined') {
            Write-SPOCsvRow -Path $ManifestPath -Row $record
        }

        [pscustomobject]$record
    }
}
