[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares variables between BeforeAll/BeforeEach and It blocks; the analyzer cannot follow that.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'InModuleScope parameters are used inside nested script blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers only create fixtures in TestDrive.')]
param()

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath '../Stubs/PnP.Stubs.ps1')
    $repoRoot = (Resolve-Path (Join-Path -Path $PSScriptRoot -ChildPath '../..')).Path
    Import-Module (Join-Path $repoRoot 'src/SPOExport/SPOExport.psd1') -Force
    $example = Join-Path $repoRoot 'config/export.example.psd1'
}

Describe 'New-SPOConnectionSetting' {
    It 'creates an interactive setting' {
        $c = New-SPOConnectionSetting -ClientId '00000000-0000-0000-0000-000000000000'
        $c.AuthMode | Should -Be 'Interactive'
        $c.PSObject.TypeNames | Should -Contain 'SPOExport.ConnectionSetting'
    }

    It 'resolves certificate thumbprint and file modes' {
        (New-SPOConnectionSetting -ClientId '00000000-0000-0000-0000-000000000000' -AuthMode Certificate -Tenant 'contoso.onmicrosoft.com' -CertificateThumbprint 'AB').AuthMode | Should -Be 'CertificateThumbprint'
        $pfx = Join-Path $TestDrive 'app.pfx'
        Set-Content -LiteralPath $pfx -Value 'placeholder'
        (New-SPOConnectionSetting -ClientId '00000000-0000-0000-0000-000000000000' -AuthMode Certificate -Tenant 'contoso.onmicrosoft.com' -CertificatePath $pfx).AuthMode | Should -Be 'CertificateFile'
    }

    It 'rejects <Case>' -TestCases @(
        @{ Case = 'an invalid client ID'; Params = @{ ClientId = 'not-a-guid' } }
        @{ Case = 'certificate mode without tenant'; Params = @{ ClientId = '00000000-0000-0000-0000-000000000000'; AuthMode = 'Certificate'; CertificateThumbprint = 'AB' } }
        @{ Case = 'certificate mode without certificate'; Params = @{ ClientId = '00000000-0000-0000-0000-000000000000'; AuthMode = 'Certificate'; Tenant = 'contoso.onmicrosoft.com' } }
        @{ Case = 'both thumbprint and file'; Params = @{ ClientId = '00000000-0000-0000-0000-000000000000'; AuthMode = 'Certificate'; Tenant = 'contoso.onmicrosoft.com'; CertificateThumbprint = 'AB'; CertificatePath = '/x.pfx' } }
        @{ Case = 'a missing certificate file'; Params = @{ ClientId = '00000000-0000-0000-0000-000000000000'; AuthMode = 'Certificate'; Tenant = 'contoso.onmicrosoft.com'; CertificatePath = '/does/not/exist.pfx' } }
    ) {
        { New-SPOConnectionSetting @Params } | Should -Throw
    }
}

Describe 'Import-SPOExportConfig' {
    It 'loads the example configuration' {
        $config = Import-SPOExportConfig -Path $example
        $config.Keys | Should -Contain 'Connection'
        $connection = $config.Connection
        { New-SPOConnectionSetting @connection } | Should -Not -Throw
    }

    It 'builds parameters for <Command> that bind to the command' -TestCases @(
        @{ Command = 'Invoke-SPOExport' }
        @{ Command = 'Invoke-SPOExportAudit' }
        @{ Command = 'Invoke-SPOExportRepair' }
        @{ Command = 'Invoke-SPOZipValidation' }
        @{ Command = 'Grant-SPOExportSiteAdmin' }
        @{ Command = 'Revoke-SPOExportSiteAdmin' }
    ) {
        $params = Import-SPOExportConfig -Path $example -CommandName $Command
        $known = (Get-Command $Command).Parameters.Keys
        foreach ($key in $params.Keys) {
            $known | Should -Contain $key
        }
    }

    It 'takes ExportRoot and LogRoot from Common for the export' {
        $params = Import-SPOExportConfig -Path $example -CommandName Invoke-SPOExport
        $params.ExportRoot | Should -Not -BeNullOrEmpty
        $params.LogRoot | Should -Not -BeNullOrEmpty
    }

    It 'rejects unknown sections and unknown keys' {
        $bad = Join-Path $TestDrive 'bad.psd1'
        Set-Content -LiteralPath $bad -Value "@{ Connection = @{ ClientId = '00000000-0000-0000-0000-000000000000' }; Exprot = @{} }"
        { Import-SPOExportConfig -Path $bad } | Should -Throw '*Unknown section*'

        $typo = Join-Path $TestDrive 'typo.psd1'
        Set-Content -LiteralPath $typo -Value "@{ Connection = @{}; Export = @{ IncludeSubwebz = `$true } }"
        { Import-SPOExportConfig -Path $typo -CommandName Invoke-SPOExport } | Should -Throw '*not a parameter*'
    }

    It 'does not execute code in the configuration file' {
        $evil = Join-Path $TestDrive 'evil.psd1'
        Set-Content -LiteralPath $evil -Value "@{ Connection = @{ ClientId = (Get-Date) } }"
        { Import-SPOExportConfig -Path $evil } | Should -Throw
    }
}
