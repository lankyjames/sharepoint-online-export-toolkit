function Revoke-SPOExportSiteAdmin {
    <#
    .SYNOPSIS
        Removes site collection admin grants recorded by Grant-SPOExportSiteAdmin.
        PREVIEW BY DEFAULT.
    .DESCRIPTION
        Reads the grant manifest and removes the account from the site collection
        administrators of every site where the manifest records Action 'Granted'.
        Sites where the account was already an administrator before the grant
        (PreState 'AlreadyAdmin') are never touched. Rows recorded with PreState
        'NotChecked' (grant ran with -SkipPreCheck) are only processed with
        -IncludeUnchecked, because the account may have been an administrator before.

        Without -Apply, only reports what would change. With -Apply, every site goes
        through ShouldProcess (ConfirmImpact High). Results are appended to LogPath.
    .PARAMETER ConnectionSetting
        Object from New-SPOConnectionSetting. Must be able to manage site admins.
    .PARAMETER ManifestPath
        Manifest written by Grant-SPOExportSiteAdmin.
    .PARAMETER RevokeLogPath
        CSV log of revocations. Default: '<manifest>.revoke.csv'.
    .PARAMETER Apply
        Make the changes. Without it, preview only.
    .PARAMETER IncludeUnchecked
        Also revoke grants whose before-state was not checked.
    .EXAMPLE
        Revoke-SPOExportSiteAdmin -ConnectionSetting $conn -ManifestPath 'D:\SPOExport-Logs\site-admin-manifest.csv'
    .EXAMPLE
        Revoke-SPOExportSiteAdmin -ConnectionSetting $conn -ManifestPath 'D:\SPOExport-Logs\site-admin-manifest.csv' -Apply -Confirm:$false
    .NOTES
        Removing the account you are signed in with ends its access to those sites.
    #>
    [CmdletBinding(SupportsShouldProcess, ConfirmImpact = 'High')]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('SPOExport.ConnectionSetting')]
        [psobject]$ConnectionSetting,

        [Parameter(Mandatory)]
        [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
        [string]$ManifestPath,

        [Parameter()]
        [string]$RevokeLogPath,

        [Parameter()]
        [switch]$Apply,

        [Parameter()]
        [switch]$IncludeUnchecked
    )

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'

    if (-not $RevokeLogPath) {
        $RevokeLogPath = "$ManifestPath.revoke.csv"
    }

    $rows = @(Import-Csv -LiteralPath $ManifestPath)
    $targets = @{}
    foreach ($row in $rows) {
        $action = Get-SPORowValue -Row $row -Name 'Action'
        $preState = Get-SPORowValue -Row $row -Name 'PreState'
        $site = Get-SPORowValue -Row $row -Name 'SiteUrl'
        $upn = Get-SPORowValue -Row $row -Name 'UserPrincipalName'

        if ($action -ne 'Granted' -or -not $site -or -not $upn -or $preState -eq 'AlreadyAdmin') {
            continue
        }

        if (-not (Test-SPOSharePointUrl -Url $site)) {
            Write-Warning "Skipping manifest row with a non-SharePoint URL: $site"
            continue
        }

        if ($preState -eq 'NotChecked' -and -not $IncludeUnchecked) {
            Write-Warning "Skipping $site for ${upn}: before-state was not checked. Use -IncludeUnchecked to revoke it."
            continue
        }

        $targets["$($site.ToUpperInvariant())|$($upn.ToUpperInvariant())"] = [pscustomobject]@{ SiteUrl = $site; UserPrincipalName = $upn; PreState = $preState }
    }

    $list = @($targets.Values | Sort-Object -Property SiteUrl)

    if (-not $Apply) {
        Write-Warning "Preview only: $($list.Count) grant(s) would be revoked. Re-run with -Apply to make changes."
        foreach ($entry in $list) {
            [pscustomobject]@{ SiteUrl = $entry.SiteUrl; UserPrincipalName = $entry.UserPrincipalName; PreState = $entry.PreState; Action = 'WouldRevoke'; Error = '' }
        }
        return
    }

    Test-SPOPnPAvailable

    foreach ($entry in $list) {
        $action = 'Declined'
        $errorText = ''

        if ($PSCmdlet.ShouldProcess($entry.SiteUrl, "Remove $($entry.UserPrincipalName) from site collection administrators")) {
            try {
                Connect-SPOExportSite -Url $entry.SiteUrl -ConnectionSetting $ConnectionSetting
                Remove-PnPSiteCollectionAdmin -Owners $entry.UserPrincipalName -ErrorAction Stop
                $action = 'Revoked'
            }
            catch {
                $action = 'Failed'
                $errorText = $_.Exception.Message
                Write-Warning "Revoke failed for $($entry.SiteUrl): $errorText"
            }
        }

        $record = [ordered]@{ SiteUrl = $entry.SiteUrl; UserPrincipalName = $entry.UserPrincipalName; PreState = $entry.PreState; Action = $action; Error = $errorText }
        if (-not $WhatIfPreference -and $action -ne 'Declined') {
            Write-SPOCsvRow -Path $RevokeLogPath -Row $record
        }

        [pscustomobject]$record
    }
}
