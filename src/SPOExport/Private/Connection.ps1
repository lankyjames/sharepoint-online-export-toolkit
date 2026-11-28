# Connection handling for PnP.PowerShell.

function Test-SPOPnPAvailable {
    <#
    .SYNOPSIS
        Throws a clear error when PnP.PowerShell commands are not available.
    .EXAMPLE
        Test-SPOPnPAvailable
    .NOTES
        Called by public functions that talk to SharePoint Online.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param()

    if (-not (Get-Command -Name 'Connect-PnPOnline' -ErrorAction SilentlyContinue)) {
        throw 'PnP.PowerShell is not available. Install it with: Install-Module PnP.PowerShell -Scope CurrentUser'
    }
}

function Test-SPOSharePointUrl {
    <#
    .SYNOPSIS
        Tests whether a URL is an https SharePoint Online URL.
    .DESCRIPTION
        Accepts https URLs whose host is '<name>.sharepoint.com' (including
        '-admin' and '-my' hosts) or the equivalent sovereign cloud SharePoint
        domains (see the regular expression below). Used so
        that URLs read from CSV files cannot point a connection at another host.
    .PARAMETER Url
        URL to test.
    .EXAMPLE
        Test-SPOSharePointUrl -Url 'https://contoso.sharepoint.com/sites/hr'
    .NOTES
        Pure function.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Url
    )

    if ([string]::IsNullOrWhiteSpace($Url)) {
        return $false
    }

    return ($Url -match '^https://[a-z0-9-]+\.sharepoint(-mil)?\.(com|us|de|cn)(:443)?(/|$)')
}

function Get-SPOConnectParameter {
    <#
    .SYNOPSIS
        Builds the Connect-PnPOnline parameters for a connection setting and URL.
    .PARAMETER ConnectionSetting
        Object from New-SPOConnectionSetting.
    .PARAMETER Url
        Site URL to connect to.
    .EXAMPLE
        $params = Get-SPOConnectParameter -ConnectionSetting $conn -Url 'https://contoso.sharepoint.com'
    .NOTES
        Kept separate so the authentication mapping can be unit tested.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('SPOExport.ConnectionSetting')]
        [psobject]$ConnectionSetting,

        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Url
    )

    $params = @{
        Url         = $Url
        ClientId    = $ConnectionSetting.ClientId
        ErrorAction = 'Stop'
    }

    switch ($ConnectionSetting.AuthMode) {
        'Interactive' {
            $params['Interactive'] = $true
            if ($ConnectionSetting.Tenant) {
                $params['Tenant'] = $ConnectionSetting.Tenant
            }
        }
        'CertificateThumbprint' {
            $params['Tenant'] = $ConnectionSetting.Tenant
            $params['Thumbprint'] = $ConnectionSetting.CertificateThumbprint
        }
        'CertificateFile' {
            $params['Tenant'] = $ConnectionSetting.Tenant
            $params['CertificatePath'] = $ConnectionSetting.CertificatePath
            if ($ConnectionSetting.CertificatePassword) {
                $params['CertificatePassword'] = $ConnectionSetting.CertificatePassword
            }
        }
        default {
            throw "Unsupported AuthMode '$($ConnectionSetting.AuthMode)'."
        }
    }

    return $params
}

function Connect-SPOExportSite {
    <#
    .SYNOPSIS
        Connects PnP.PowerShell to a site, with retries and a read check.
    .DESCRIPTION
        Calls Connect-PnPOnline with the configured authentication, then Get-PnPWeb
        to confirm the connection can read the site. Retries up to
        ConnectionSetting.MaxConnectAttempts times. With -Force, disconnects first
        (used to re-authenticate after session or token errors).
    .PARAMETER Url
        Site or web URL.
    .PARAMETER ConnectionSetting
        Object from New-SPOConnectionSetting.
    .PARAMETER Force
        Disconnect any existing connection before connecting.
    .EXAMPLE
        Connect-SPOExportSite -Url 'https://contoso.sharepoint.com/sites/hr' -ConnectionSetting $conn
    .NOTES
        Throws after the last failed attempt.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [ValidateNotNullOrEmpty()]
        [string]$Url,

        [Parameter(Mandatory)]
        [PSTypeName('SPOExport.ConnectionSetting')]
        [psobject]$ConnectionSetting,

        [Parameter()]
        [switch]$Force
    )

    if (-not (Test-SPOSharePointUrl -Url $Url)) {
        throw "Refusing to connect: '$Url' is not an https SharePoint Online URL."
    }

    $params = Get-SPOConnectParameter -ConnectionSetting $ConnectionSetting -Url $Url
    $maxAttempts = [int]$ConnectionSetting.MaxConnectAttempts
    $lastError = $null

    for ($attempt = 1; $attempt -le $maxAttempts; $attempt++) {
        try {
            if ($Force -or $attempt -gt 1) {
                try {
                    Disconnect-PnPOnline -ErrorAction Stop
                }
                catch {
                    Write-Verbose "Disconnect before reconnect: $($_.Exception.Message)"
                }
            }

            Write-Verbose "Connecting to $Url (attempt $attempt/$maxAttempts, $($ConnectionSetting.AuthMode))"
            Connect-PnPOnline @params
            $null = Get-PnPWeb -ErrorAction Stop
            return
        }
        catch {
            $lastError = $_.Exception.Message
            Write-Warning "Connect to $Url failed (attempt $attempt/$maxAttempts): $lastError"
            if ($attempt -lt $maxAttempts -and $ConnectionSetting.ConnectRetryDelaySeconds -gt 0) {
                Start-Sleep -Seconds $ConnectionSetting.ConnectRetryDelaySeconds
            }
        }
    }

    throw "Could not connect to $Url after $maxAttempts attempt(s): $lastError"
}

function Test-SPOTransientError {
    <#
    .SYNOPSIS
        Tests whether an error message looks like a session, throttling or network error.
    .DESCRIPTION
        Such errors are worth a reconnect and retry. Messages about missing files are
        not, and neither are most permission errors, but expired sessions sometimes
        surface as 401/403, so those are included.
    .PARAMETER Message
        Error message text.
    .EXAMPLE
        Test-SPOTransientError -Message 'The operation has timed out.'
    .NOTES
        Patterns for common session, throttling and network errors.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Message
    )

    if ([string]::IsNullOrWhiteSpace($Message)) {
        return $false
    }

    $patterns = @(
        '\b401\b', '\b403\b', '\b429\b', '\b503\b', '\b504\b',
        'unauthori[sz]ed', 'forbidden', 'access (is )?denied',
        'sign.?in', 'token', 'authenticat', 'authori[sz]ation',
        'too many requests', 'throttl',
        'forcibly closed', 'closed by the remote host', 'transport connection',
        'underlying connection', 'connection (was )?(reset|closed|aborted)',
        'timeout', 'timed out', 'temporarily unavailable', 'server unavailable', 'service unavailable'
    )

    foreach ($pattern in $patterns) {
        if ($Message -match $pattern) {
            return $true
        }
    }

    return $false
}
