[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares variables between BeforeAll/BeforeEach and It blocks; the analyzer cannot follow that.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'InModuleScope parameters are used inside nested script blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers only create fixtures in TestDrive.')]
param()

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath '../Stubs/PnP.Stubs.ps1')
    Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../src/SPOExport/SPOExport.psd1') -Force
    $conn = New-SPOConnectionSetting -ClientId '00000000-0000-0000-0000-000000000000' -ConnectRetryDelaySeconds 0
}

Describe 'Invoke-SPOFileDownload' {
    BeforeEach {
        $folder = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $target = Join-Path $folder 'report.pdf'
        $state = @{ Size = 100; Calls = [System.Collections.Generic.List[string]]::new(); FailFirst = 0; Message = '' }

        Mock -ModuleName SPOExport Get-PnPFile {
            $state.Calls.Add($Url)
            if ($state.FailFirst -gt 0) {
                $state.FailFirst--
                throw $state.Message
            }
            [System.IO.File]::WriteAllBytes((Join-Path $Path $FileName), [byte[]]::new($state.Size))
        }
        Mock -ModuleName SPOExport Save-SPOFileViaCsom { throw 'CSOM unavailable' }
        Mock -ModuleName SPOExport Connect-SPOExportSite { }
        Mock -ModuleName SPOExport Start-Sleep { }
    }

    It 'downloads, verifies the size and moves the file into place' {
        InModuleScope SPOExport -Parameters @{ Target = $target } {
            param($Target)
            $r = Invoke-SPOFileDownload -FileRef '/s/Docs/report.pdf' -TargetPath $Target -ExpectedSize 100 -RetryDelaySeconds 0
            $r.Success | Should -BeTrue
            $r.SizeVerified | Should -BeTrue
            $r.Method | Should -Be 'Get-PnPFile'
            (Get-Item -LiteralPath $Target).Length | Should -Be 100
            Test-Path -LiteralPath "$Target.partial" | Should -BeFalse
        }
    }

    It 'downloads to a .partial name, never directly to the target' {
        InModuleScope SPOExport -Parameters @{ Target = $target } {
            param($Target)
            $null = Invoke-SPOFileDownload -FileRef '/s/Docs/report.pdf' -TargetPath $Target -ExpectedSize 100 -RetryDelaySeconds 0
        }
        Should -Invoke -ModuleName SPOExport Get-PnPFile -ParameterFilter { $FileName -eq 'report.pdf.partial' } -Times 1 -Exactly
    }

    It 'keeps the existing target when the new download still mismatches (Discard)' {
        $null = New-Item -ItemType Directory -Path $folder -Force
        [System.IO.File]::WriteAllBytes($target, [byte[]]::new(3MB - 5))
        $state.Size = 2MB
        InModuleScope SPOExport -Parameters @{ Target = $target } {
            param($Target)
            $r = Invoke-SPOFileDownload -FileRef '/s/Docs/report.pdf' -TargetPath $Target -ExpectedSize (3MB) -MaxAttempts 2 -RetryDelaySeconds 0 -WarningAction SilentlyContinue
            $r.Success | Should -BeFalse
            $r.Error | Should -Match 'Size mismatch'
            $r.Attempts | Should -Be 2
            (Get-Item -LiteralPath $Target).Length | Should -Be (3MB - 5)
            Test-Path -LiteralPath "$Target.partial" | Should -BeFalse
        }
    }

    It 'keeps the last partial file with -KeepPartial' {
        $state.Size = 10
        InModuleScope SPOExport -Parameters @{ Target = $target } {
            param($Target)
            $r = Invoke-SPOFileDownload -FileRef '/s/Docs/report.pdf' -TargetPath $Target -ExpectedSize (5MB) -MaxAttempts 1 -RetryDelaySeconds 0 -KeepPartial
            $r.Success | Should -BeFalse
            Test-Path -LiteralPath "$Target.partial" | Should -BeTrue
            Test-Path -LiteralPath $Target | Should -BeFalse
        }
    }

    It 'moves a mismatched download into place with SizeMismatchAction Keep' {
        $state.Size = 2MB
        InModuleScope SPOExport -Parameters @{ Target = $target } {
            param($Target)
            $r = Invoke-SPOFileDownload -FileRef '/s/Docs/report.pdf' -TargetPath $Target -ExpectedSize (3MB) -SizeMismatchAction Keep -RetryDelaySeconds 0
            $r.Success | Should -BeTrue
            $r.SizeVerified | Should -BeFalse
            (Get-Item -LiteralPath $Target).Length | Should -Be (2MB)
        }
    }

    It 'tries encoded URL variants when the plain URL fails' {
        $state.FailFirst = 1
        $state.Message = 'File Not Found'
        InModuleScope SPOExport -Parameters @{ Target = $target } {
            param($Target)
            $r = Invoke-SPOFileDownload -FileRef '/s/Docs/100%.pdf' -TargetPath $Target -ExpectedSize 100 -RetryDelaySeconds 0
            $r.Success | Should -BeTrue
            $r.Attempts | Should -Be 1
        }
        $state.Calls[0] | Should -BeExactly '/s/Docs/100%.pdf'
        $state.Calls[1] | Should -BeExactly '/s/Docs/100%25.pdf'
    }

    It 'falls back to CSOM when every Get-PnPFile variant fails' {
        Mock -ModuleName SPOExport Get-PnPFile { throw 'File Not Found' }
        Mock -ModuleName SPOExport Save-SPOFileViaCsom { [System.IO.File]::WriteAllBytes($Path, [byte[]]::new(100)) }
        InModuleScope SPOExport -Parameters @{ Target = $target } {
            param($Target)
            $r = Invoke-SPOFileDownload -FileRef '/s/Docs/report.pdf' -TargetPath $Target -ExpectedSize 100 -RetryDelaySeconds 0
            $r.Success | Should -BeTrue
            $r.Method | Should -Be 'CSOM'
        }
    }

    It 're-authenticates after a transient error and then succeeds' {
        Mock -ModuleName SPOExport Get-PnPFile {
            $state.Calls.Add($Url)
            if ($state.Calls.Count -le 1) { throw 'The operation has timed out' }
            [System.IO.File]::WriteAllBytes((Join-Path $Path $FileName), [byte[]]::new(100))
        }
        InModuleScope SPOExport -Parameters @{ Target = $target; Conn = $conn } {
            param($Target, $Conn)
            $r = Invoke-SPOFileDownload -FileRef '/s/Docs/report.pdf' -TargetPath $Target -ExpectedSize 100 -MaxAttempts 3 -RetryDelaySeconds 1 -ReconnectUrl 'https://contoso.sharepoint.com/s' -ConnectionSetting $Conn -WarningAction SilentlyContinue
            $r.Success | Should -BeTrue
            $r.Attempts | Should -Be 2
        }
        Should -Invoke -ModuleName SPOExport Connect-SPOExportSite -Times 1 -Exactly -ParameterFilter { $Force -and $Url -eq 'https://contoso.sharepoint.com/s' }
        Should -Invoke -ModuleName SPOExport Start-Sleep -Times 1 -Exactly -ParameterFilter { $Seconds -eq 1 }
    }

    It 'does not re-authenticate for a non-transient error' {
        Mock -ModuleName SPOExport Get-PnPFile { throw 'File Not Found' }
        InModuleScope SPOExport -Parameters @{ Target = $target; Conn = $conn } {
            param($Target, $Conn)
            $r = Invoke-SPOFileDownload -FileRef '/s/Docs/report.pdf' -TargetPath $Target -ExpectedSize 100 -MaxAttempts 2 -RetryDelaySeconds 0 -ReconnectUrl 'https://contoso.sharepoint.com/s' -ConnectionSetting $Conn -WarningAction SilentlyContinue
            $r.Success | Should -BeFalse
            $r.Error | Should -Match 'File Not Found'
        }
        Should -Invoke -ModuleName SPOExport Connect-SPOExportSite -Times 0 -Exactly
    }

    It 'does nothing with -WhatIf' {
        InModuleScope SPOExport -Parameters @{ Target = $target } {
            param($Target)
            $r = Invoke-SPOFileDownload -FileRef '/s/Docs/report.pdf' -TargetPath $Target -ExpectedSize 100 -WhatIf
            $r.Success | Should -BeFalse
            $r.Error | Should -Be 'Skipped (WhatIf)'
        }
        Should -Invoke -ModuleName SPOExport Get-PnPFile -Times 0 -Exactly
        Test-Path -LiteralPath $folder | Should -BeFalse
    }
}

Describe 'Test-SPOTransientError' {
    It 'classifies "<Message>" as <Out>' -TestCases @(
        @{ Message = 'The remote server returned an error: (401) Unauthorized.'; Out = $true }
        @{ Message = 'The operation has timed out'; Out = $true }
        @{ Message = 'An existing connection was forcibly closed by the remote host'; Out = $true }
        @{ Message = 'Response status code 429 (Too Many Requests)'; Out = $true }
        @{ Message = 'File Not Found.'; Out = $false }
        @{ Message = ''; Out = $false }
    ) {
        InModuleScope SPOExport -Parameters @{ Message = $Message; Out = $Out } {
            param($Message, $Out)
            Test-SPOTransientError -Message $Message | Should -Be $Out
        }
    }
}

Describe 'Connect-SPOExportSite' {
    BeforeEach {
        Mock -ModuleName SPOExport Disconnect-PnPOnline { }
        Mock -ModuleName SPOExport Get-PnPWeb { [pscustomobject]@{ Title = 'x' } }
        Mock -ModuleName SPOExport Start-Sleep { }
    }

    It 'connects interactively with the configured client ID' {
        Mock -ModuleName SPOExport Connect-PnPOnline { }
        InModuleScope SPOExport -Parameters @{ Conn = $conn } {
            param($Conn)
            Connect-SPOExportSite -Url 'https://contoso.sharepoint.com' -ConnectionSetting $Conn
        }
        Should -Invoke -ModuleName SPOExport Connect-PnPOnline -Times 1 -Exactly -ParameterFilter { $Interactive -and $ClientId -eq '00000000-0000-0000-0000-000000000000' }
        Should -Invoke -ModuleName SPOExport Disconnect-PnPOnline -Times 0 -Exactly
    }

    It 'uses the certificate thumbprint for app-only authentication' {
        Mock -ModuleName SPOExport Connect-PnPOnline { }
        $cert = New-SPOConnectionSetting -ClientId '00000000-0000-0000-0000-000000000000' -AuthMode Certificate -Tenant 'contoso.onmicrosoft.com' -CertificateThumbprint 'ABCDEF0123456789ABCDEF0123456789ABCDEF01'
        InModuleScope SPOExport -Parameters @{ Conn = $cert } {
            param($Conn)
            Connect-SPOExportSite -Url 'https://contoso.sharepoint.com' -ConnectionSetting $Conn
        }
        Should -Invoke -ModuleName SPOExport Connect-PnPOnline -Times 1 -Exactly -ParameterFilter { -not $Interactive -and $Thumbprint -and $Tenant -eq 'contoso.onmicrosoft.com' }
    }

    It 'refuses URLs that are not SharePoint Online' {
        Mock -ModuleName SPOExport Connect-PnPOnline { }
        InModuleScope SPOExport -Parameters @{ Conn = $conn } {
            param($Conn)
            { Connect-SPOExportSite -Url 'https://contoso.example.com/sites/a' -ConnectionSetting $Conn } | Should -Throw '*Refusing to connect*'
            { Connect-SPOExportSite -Url 'http://contoso.sharepoint.com' -ConnectionSetting $Conn } | Should -Throw '*Refusing to connect*'
        }
        Should -Invoke -ModuleName SPOExport Connect-PnPOnline -Times 0 -Exactly
    }

    It 'accepts SharePoint Online hosts in <Url>' -TestCases @(
        @{ Url = 'https://contoso.sharepoint.com' }
        @{ Url = 'https://contoso-admin.sharepoint.com/' }
        @{ Url = 'https://contoso-my.sharepoint.com/personal/a' }
    ) {
        InModuleScope SPOExport -Parameters @{ Url = $Url } {
            param($Url)
            Test-SPOSharePointUrl -Url $Url | Should -BeTrue
        }
    }

    It 'retries and then throws after MaxConnectAttempts' {
        Mock -ModuleName SPOExport Connect-PnPOnline { throw 'AADSTS error' }
        InModuleScope SPOExport -Parameters @{ Conn = $conn } {
            param($Conn)
            { Connect-SPOExportSite -Url 'https://contoso.sharepoint.com' -ConnectionSetting $Conn -WarningAction SilentlyContinue } | Should -Throw '*after 3 attempt*'
        }
        Should -Invoke -ModuleName SPOExport Connect-PnPOnline -Times 3 -Exactly
    }
}
