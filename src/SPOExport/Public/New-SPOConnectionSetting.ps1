function New-SPOConnectionSetting {
    <#
    .SYNOPSIS
        Creates the connection settings used by every SPOExport function.
    .DESCRIPTION
        Describes how to authenticate to SharePoint Online with PnP.PowerShell:

        Interactive  Delegated sign-in through your own Entra ID app registration
                     (PnP.PowerShell no longer ships a shared multi-tenant app, so a
                     ClientId is always required). Permissions are those of the
                     signed-in account.
        Certificate  App-only authentication with a certificate, either from the
                     certificate store (CertificateThumbprint) or a PFX file
                     (CertificatePath plus optional CertificatePassword). Requires
                     Tenant. Recommended for long unattended exports.

        No secret is stored in the returned object other than the optional PFX
        password as a SecureString.
    .PARAMETER ClientId
        Application (client) ID of your Entra ID app registration.
    .PARAMETER AuthMode
        Interactive or Certificate.
    .PARAMETER Tenant
        Tenant name or ID, for example contoso.onmicrosoft.com. Required for Certificate.
    .PARAMETER CertificateThumbprint
        Thumbprint of a certificate in the current user's or local machine's store.
    .PARAMETER CertificatePath
        Path to a PFX file.
    .PARAMETER CertificatePassword
        Password of the PFX file.
    .PARAMETER MaxConnectAttempts
        Connection attempts per site before giving up.
    .PARAMETER ConnectRetryDelaySeconds
        Wait between connection attempts.
    .EXAMPLE
        $conn = New-SPOConnectionSetting -ClientId '00000000-0000-0000-0000-000000000000' -AuthMode Interactive
    .EXAMPLE
        $conn = New-SPOConnectionSetting -ClientId $appId -AuthMode Certificate -Tenant 'contoso.onmicrosoft.com' -CertificateThumbprint $thumb
    .NOTES
        See docs/app-registration.md for the required API permissions.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Creates an in-memory settings object only; no system state changes.')]
    [CmdletBinding()]
    [OutputType('SPOExport.ConnectionSetting')]
    param(
        [Parameter(Mandatory)]
        [ValidatePattern('^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$')]
        [string]$ClientId,

        [Parameter()]
        [ValidateSet('Interactive', 'Certificate')]
        [string]$AuthMode = 'Interactive',

        [Parameter()]
        [AllowEmptyString()]
        [string]$Tenant,

        [Parameter()]
        [AllowEmptyString()]
        [string]$CertificateThumbprint,

        [Parameter()]
        [AllowEmptyString()]
        [string]$CertificatePath,

        [Parameter()]
        [securestring]$CertificatePassword,

        [Parameter()]
        [ValidateRange(1, 10)]
        [int]$MaxConnectAttempts = 3,

        [Parameter()]
        [ValidateRange(0, 300)]
        [int]$ConnectRetryDelaySeconds = 5
    )

    $resolvedMode = 'Interactive'

    if ($AuthMode -eq 'Certificate') {
        if ([string]::IsNullOrWhiteSpace($Tenant)) {
            throw 'Certificate authentication requires -Tenant (for example contoso.onmicrosoft.com).'
        }

        $hasThumbprint = -not [string]::IsNullOrWhiteSpace($CertificateThumbprint)
        $hasPath = -not [string]::IsNullOrWhiteSpace($CertificatePath)

        if ($hasThumbprint -eq $hasPath) {
            throw 'Certificate authentication requires exactly one of -CertificateThumbprint or -CertificatePath.'
        }

        if ($hasPath -and -not (Test-Path -LiteralPath $CertificatePath -PathType Leaf)) {
            throw "Certificate file not found: $CertificatePath"
        }

        $resolvedMode = if ($hasThumbprint) { 'CertificateThumbprint' } else { 'CertificateFile' }
    }

    [pscustomobject]@{
        PSTypeName               = 'SPOExport.ConnectionSetting'
        AuthMode                 = $resolvedMode
        ClientId                 = $ClientId
        Tenant                   = $Tenant
        CertificateThumbprint    = $CertificateThumbprint
        CertificatePath          = $CertificatePath
        CertificatePassword      = $CertificatePassword
        MaxConnectAttempts       = $MaxConnectAttempts
        ConnectRetryDelaySeconds = $ConnectRetryDelaySeconds
    }
}
