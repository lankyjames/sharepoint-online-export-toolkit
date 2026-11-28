[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares variables between BeforeAll/BeforeEach and It blocks; the analyzer cannot follow that.')]
param()

BeforeAll {
    $repoRoot = (Resolve-Path (Join-Path -Path $PSScriptRoot -ChildPath '../..')).Path
    $example = Join-Path $repoRoot 'config/export.example.psd1'
    . (Join-Path $repoRoot 'scripts/EntryCommon.ps1')
}

Describe 'Get-SPOEntryInvocation' {
    It 'merges configuration with command-line overrides (command line wins)' {
        $bound = @{ ConfigPath = $example; OnlyWebUrl = 'https://contoso.sharepoint.com/sites/x'; RedownloadSizeMismatch = [switch]$true }
        $run = Get-SPOEntryInvocation -ConfigPath $example -CommandName 'Invoke-SPOExport' -BoundParameters $bound
        $run.Connection.AuthMode | Should -Be 'Interactive'
        $run.Parameters.OnlyWebUrl | Should -Be 'https://contoso.sharepoint.com/sites/x'
        $run.Parameters.RedownloadSizeMismatch | Should -BeTrue
        $run.Parameters.ExportRoot | Should -Not -BeNullOrEmpty
        $run.Parameters.ContainsKey('ConfigPath') | Should -BeFalse
    }

    It 'passes WhatIf explicitly to the module command' {
        $run = Get-SPOEntryInvocation -ConfigPath $example -CommandName 'Invoke-SPOExportRepair' -BoundParameters @{} -WhatIfPreferenceValue $true
        $run.Parameters.WhatIf | Should -BeTrue
    }

    It 'does not pass WhatIf to commands that do not support it' {
        $run = Get-SPOEntryInvocation -ConfigPath $example -CommandName 'Invoke-SPOExportAudit' -BoundParameters @{} -WhatIfPreferenceValue $true
        $run.Parameters.ContainsKey('WhatIf') | Should -BeFalse
    }

    It 'requires a configuration file when a connection is needed' {
        { Get-SPOEntryInvocation -CommandName 'Invoke-SPOExport' -BoundParameters @{} } | Should -Throw '*ConfigPath*'
    }
}

Describe 'Test-SPOExportZip.ps1 (end to end, no SharePoint needed)' {
    BeforeAll {
        Add-Type -AssemblyName 'System.IO.Compression', 'System.IO.Compression.FileSystem'
        $scan = Join-Path $TestDrive 'export'
        $null = New-Item -ItemType Directory -Path (Join-Path $scan 'Site/Docs') -Force
        $good = Join-Path $scan 'Site/Docs/good.zip'
        $archive = [System.IO.Compression.ZipFile]::Open($good, [System.IO.Compression.ZipArchiveMode]::Create)
        $writer = [System.IO.StreamWriter]::new($archive.CreateEntry('note.txt').Open())
        $writer.Write('synthetic content')
        $writer.Dispose()
        $archive.Dispose()
        [System.IO.File]::WriteAllBytes((Join-Path $scan 'Site/Docs/short.zip'), [System.IO.File]::ReadAllBytes($good)[0..20])
        $logs = Join-Path $TestDrive 'logs'
    }

    It 'validates the folder and returns a summary' {
        $summary = & (Join-Path $repoRoot 'scripts/Test-SPOExportZip.ps1') -Path $scan -LogRoot $logs -Method DotNet
        $summary.Scanned | Should -Be 2
        $summary.Invalid | Should -Be 1
        Test-Path -LiteralPath $summary.InvalidCsv | Should -BeTrue
    }
}
