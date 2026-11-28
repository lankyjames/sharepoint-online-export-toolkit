#Requires -Version 7.2
<#
.SYNOPSIS
    Shared helper for the entry scripts. Not meant to be run directly.
.DESCRIPTION
    Dot-sourced by the scripts in this folder. Imports the SPOExport module from
    ../src, reads the configuration file, builds the connection settings, and merges
    configuration values with parameters given on the command line (command line wins).
.NOTES
    Preference variables such as WhatIf do not flow from a script into a module, so
    WhatIf, Confirm and Verbose are passed on explicitly.
#>
[CmdletBinding()]
param()

Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../src/SPOExport/SPOExport.psd1') -Force

function Get-SPOEntryInvocation {
    <#
    .SYNOPSIS
        Builds the connection setting and parameter set for one module command.
    .PARAMETER ConfigPath
        Configuration file (.psd1).
    .PARAMETER CommandName
        Module command to run.
    .PARAMETER BoundParameters
        The calling script's $PSBoundParameters.
    .PARAMETER CertificatePassword
        PFX password, if certificate file authentication is used.
    .PARAMETER NoConnection
        The command does not need a connection (ZIP validation).
    .PARAMETER WhatIfPreferenceValue
        The calling script's $WhatIfPreference.
    .EXAMPLE
        $run = Get-SPOEntryInvocation -ConfigPath $ConfigPath -CommandName Invoke-SPOExport -BoundParameters $PSBoundParameters
    .NOTES
        Returns a hashtable with Connection and Parameters.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter()]
        [string]$ConfigPath,

        [Parameter(Mandatory)]
        [string]$CommandName,

        [Parameter(Mandatory)]
        [hashtable]$BoundParameters,

        [Parameter()]
        [securestring]$CertificatePassword,

        [Parameter()]
        [switch]$NoConnection,

        [Parameter()]
        [bool]$WhatIfPreferenceValue = $false
    )

    $parameters = @{}
    $connection = $null

    if ($ConfigPath) {
        $parameters = Import-SPOExportConfig -Path $ConfigPath -CommandName $CommandName
    }

    if (-not $NoConnection) {
        if (-not $ConfigPath) {
            throw '-ConfigPath is required for this command.'
        }

        $config = Import-SPOExportConfig -Path $ConfigPath
        if (-not $config.ContainsKey('Connection')) {
            throw "The configuration file has no Connection section: $ConfigPath"
        }

        $connectionParams = @{} + $config['Connection']
        if ($CertificatePassword) {
            $connectionParams['CertificatePassword'] = $CertificatePassword
        }
        elseif ($connectionParams['AuthMode'] -eq 'Certificate' -and $connectionParams['CertificatePath']) {
            $connectionParams['CertificatePassword'] = Read-Host -AsSecureString -Prompt 'PFX certificate password'
        }

        $connection = New-SPOConnectionSetting @connectionParams
    }

    $command = Get-Command -Name $CommandName -Module 'SPOExport'
    $skip = @('ConfigPath', 'CertificatePassword', 'WhatIf', 'Confirm') + [System.Management.Automation.PSCmdlet]::CommonParameters

    foreach ($key in $BoundParameters.Keys) {
        if ($skip -notcontains $key -and $command.Parameters.ContainsKey($key)) {
            $parameters[$key] = $BoundParameters[$key]
        }
    }

    foreach ($key in @('Verbose', 'Confirm')) {
        if ($BoundParameters.ContainsKey($key)) {
            $parameters[$key] = $BoundParameters[$key]
        }
    }

    if ($command.Parameters.ContainsKey('WhatIf') -and $WhatIfPreferenceValue) {
        $parameters['WhatIf'] = $true
    }

    return @{ Connection = $connection; Parameters = $parameters }
}
