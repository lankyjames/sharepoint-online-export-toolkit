# Helpers for granting and revoking site collection admin rights.

function Test-SPOUserInAdminList {
    <#
    .SYNOPSIS
        Tests whether a user principal name appears in a list of site collection admins.
    .DESCRIPTION
        Matches the UPN against each admin's Email, UserPrincipalName, or the claim
        suffix of LoginName (for example 'i:0#.f|membership|user@contoso.com'),
        case-insensitively.
    .PARAMETER Admin
        Get-PnPSiteCollectionAdmin output.
    .PARAMETER UserPrincipalName
        UPN to look for.
    .EXAMPLE
        Test-SPOUserInAdminList -Admin (Get-PnPSiteCollectionAdmin) -UserPrincipalName 'export.admin@contoso.com'
    .NOTES
        Pure function.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Admin,

        [Parameter(Mandatory)]
        [string]$UserPrincipalName
    )

    foreach ($entry in $Admin) {
        if ($null -eq $entry) {
            continue
        }

        foreach ($property in @('Email', 'UserPrincipalName', 'LoginName')) {
            $member = $entry.PSObject.Properties[$property]
            if (-not $member -or [string]::IsNullOrWhiteSpace([string]$member.Value)) {
                continue
            }

            $value = ([string]$member.Value).Split('|')[-1]
            if ($value.Equals($UserPrincipalName, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $true
            }
        }
    }

    return $false
}

function Get-SPOSiteAdminState {
    <#
    .SYNOPSIS
        Returns whether a user is already a site collection admin of a site.
    .DESCRIPTION
        Connects to the site and reads Get-PnPSiteCollectionAdmin. Returns
        'AlreadyAdmin', 'NotAdmin', or 'Unknown' when the site cannot be read
        (typically because the account has no access yet).
    .PARAMETER SiteUrl
        Site collection URL.
    .PARAMETER UserPrincipalName
        UPN to check.
    .PARAMETER ConnectionSetting
        Object from New-SPOConnectionSetting.
    .EXAMPLE
        Get-SPOSiteAdminState -SiteUrl $url -UserPrincipalName $upn -ConnectionSetting $conn
    .NOTES
        Read-only.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [string]$SiteUrl,

        [Parameter(Mandatory)]
        [string]$UserPrincipalName,

        [Parameter(Mandatory)]
        [PSTypeName('SPOExport.ConnectionSetting')]
        [psobject]$ConnectionSetting
    )

    try {
        Connect-SPOExportSite -Url $SiteUrl -ConnectionSetting $ConnectionSetting
        $admins = @(Get-PnPSiteCollectionAdmin -ErrorAction Stop)
        $state = if (Test-SPOUserInAdminList -Admin $admins -UserPrincipalName $UserPrincipalName) { 'AlreadyAdmin' } else { 'NotAdmin' }
        return [pscustomobject]@{ State = $state; Error = '' }
    }
    catch {
        return [pscustomobject]@{ State = 'Unknown'; Error = $_.Exception.Message }
    }
}
