[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares variables between BeforeAll/BeforeEach and It blocks; the analyzer cannot follow that.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'InModuleScope parameters are used inside nested script blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers only create fixtures in TestDrive.')]
param()

BeforeAll {
    $repoRoot = (Resolve-Path (Join-Path -Path $PSScriptRoot -ChildPath '../..')).Path
    $manifestPath = Join-Path $repoRoot 'src/SPOExport/SPOExport.psd1'
    Import-Module $manifestPath -Force
}

Describe 'Module manifest and help' {
    It 'has a valid manifest' {
        $m = Test-ModuleManifest -Path $manifestPath
        $m.Version | Should -Be '0.1.0'
    }

    It 'exports exactly the functions listed in the manifest' {
        $listed = (Import-PowerShellDataFile -Path $manifestPath).FunctionsToExport | Sort-Object
        (Get-Command -Module SPOExport).Name | Sort-Object | Should -BeExactly $listed
    }

    It '<Name> has synopsis, description, examples and documented parameters' -TestCases @(
        (Get-Command -Module SPOExport | ForEach-Object { @{ Name = $_.Name } })
    ) {
        $help = Get-Help -Name $Name -Full
        $help.Synopsis | Should -Not -BeNullOrEmpty
        $help.Description | Should -Not -BeNullOrEmpty
        @($help.Examples.Example).Count | Should -BeGreaterThan 0
        $common = [System.Management.Automation.PSCmdlet]::CommonParameters + [System.Management.Automation.PSCmdlet]::OptionalCommonParameters
        foreach ($parameter in (Get-Command $Name).Parameters.Keys | Where-Object { $_ -notin $common }) {
            ($help.Parameters.Parameter | Where-Object Name -EQ $parameter).Description | Should -Not -BeNullOrEmpty -Because "$Name -$parameter needs help"
        }
    }
}

Describe 'Entry scripts' {
    It '<Name> parses without errors and has comment-based help' -TestCases @(
        (Get-ChildItem -Path (Join-Path (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path 'scripts') -Filter '*.ps1' | ForEach-Object { @{ Name = $_.Name; Path = $_.FullName } })
    ) {
        $tokens = $null
        $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        (Get-Help -Name $Path).Synopsis | Should -Not -BeNullOrEmpty
        $ast.ScriptRequirements.RequiredPSVersion | Should -Not -BeNullOrEmpty
    }
}

Describe 'Repository hygiene' {
    It 'contains no Write-Host in module or scripts' {
        $files = Get-ChildItem -Path (Join-Path $repoRoot 'src'), (Join-Path $repoRoot 'scripts') -Recurse -Filter '*.ps1'
        @($files | Select-String -Pattern 'Write-Host' -SimpleMatch) | Should -BeNullOrEmpty
    }
}
