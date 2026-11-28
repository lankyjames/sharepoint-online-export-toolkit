function Import-SPOExportConfig {
    <#
    .SYNOPSIS
        Loads a toolkit configuration file (.psd1) and builds parameters from it.
    .DESCRIPTION
        The configuration file has these top-level sections (all optional except
        Connection): Connection, Common, Export, Audit, Repair, Zip, SiteAdmin.
        See config/export.example.psd1.

        Without -CommandName, returns the whole configuration as a hashtable.

        With -CommandName, returns a parameter hashtable for that command, built
        from the Common section (keys the command does not accept are ignored)
        overlaid with the command's own section (unknown keys there are an error,
        to catch typos):

          Invoke-SPOExport           Export
          Invoke-SPOExportAudit      Audit
          Invoke-SPOExportRepair     Repair
          Invoke-SPOZipValidation    Zip
          Grant-SPOExportSiteAdmin   SiteAdmin
          Revoke-SPOExportSiteAdmin  SiteAdmin
    .PARAMETER Path
        Path to the .psd1 configuration file.
    .PARAMETER CommandName
        Build parameters for this command.
    .EXAMPLE
        $config = Import-SPOExportConfig -Path .\config\export.psd1
    .EXAMPLE
        $params = Import-SPOExportConfig -Path .\config\export.psd1 -CommandName Invoke-SPOExport
        Invoke-SPOExport -ConnectionSetting $conn @params
    .NOTES
        The file is parsed with Import-PowerShellDataFile, which does not run code.
    #>
    [CmdletBinding(DefaultParameterSetName = 'All')]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({ Test-Path -LiteralPath $_ -PathType Leaf })]
        [string]$Path,

        [Parameter(Mandatory, ParameterSetName = 'Command')]
        [ValidateSet('Invoke-SPOExport', 'Invoke-SPOExportAudit', 'Invoke-SPOExportRepair', 'Invoke-SPOZipValidation', 'Grant-SPOExportSiteAdmin', 'Revoke-SPOExportSiteAdmin')]
        [string]$CommandName
    )

    $knownSections = @('Connection', 'Common', 'Export', 'Audit', 'Repair', 'Zip', 'SiteAdmin')
    $config = Import-PowerShellDataFile -LiteralPath $Path

    foreach ($key in $config.Keys) {
        if ($knownSections -notcontains $key) {
            throw "Unknown section '$key' in $Path. Known sections: $($knownSections -join ', ')."
        }
    }

    if ($PSCmdlet.ParameterSetName -eq 'All') {
        return $config
    }

    $sectionMap = @{
        'Invoke-SPOExport'          = 'Export'
        'Invoke-SPOExportAudit'     = 'Audit'
        'Invoke-SPOExportRepair'    = 'Repair'
        'Invoke-SPOZipValidation'   = 'Zip'
        'Grant-SPOExportSiteAdmin'  = 'SiteAdmin'
        'Revoke-SPOExportSiteAdmin' = 'SiteAdmin'
    }

    $command = Get-Command -Name $CommandName -Module 'SPOExport'
    $parameters = @{}

    if ($config.ContainsKey('Common')) {
        foreach ($key in $config['Common'].Keys) {
            if ($command.Parameters.ContainsKey($key)) {
                $parameters[$key] = $config['Common'][$key]
            }
        }
    }

    $section = $sectionMap[$CommandName]
    if ($config.ContainsKey($section)) {
        foreach ($key in $config[$section].Keys) {
            if ($command.Parameters.ContainsKey($key)) {
                $parameters[$key] = $config[$section][$key]
            }
            elseif ($section -ne 'SiteAdmin') {
                throw "Section '$section' contains '$key', which is not a parameter of $CommandName."
            }
        }
    }

    return $parameters
}
