[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester shares variables between BeforeAll/BeforeEach and It blocks; the analyzer cannot follow that.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'InModuleScope parameters are used inside nested script blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers only create fixtures in TestDrive.')]
param()

BeforeAll {
    . (Join-Path -Path $PSScriptRoot -ChildPath '../Stubs/PnP.Stubs.ps1')
    Import-Module (Join-Path -Path $PSScriptRoot -ChildPath '../../src/SPOExport/SPOExport.psd1') -Force
}

Describe 'ConvertTo-SPOSafePathPart' {
    It 'replaces <Case>' -TestCases @(
        @{ Case = 'Windows-invalid characters'; In = 'Budget: Q1/Q2 <draft>|v2?.xlsx'; Out = 'Budget_ Q1_Q2 _draft__v2_.xlsx' }
        @{ Case = 'export problem characters'; In = 'Spec #4 [rev] {a} ~100%.pdf'; Out = 'Spec _4 _rev_ _a_ _100_.pdf' }
        @{ Case = 'double quotes and backslash'; In = 'a"b\c.txt'; Out = 'a_b_c.txt' }
        @{ Case = 'control characters'; In = "tab`there.txt"; Out = 'tab_here.txt' }
    ) {
        InModuleScope SPOExport -Parameters @{ In = $In; Out = $Out } {
            param($In, $Out)
            ConvertTo-SPOSafePathPart -Name $In | Should -BeExactly $Out
        }
    }

    It 'collapses whitespace and trims trailing dots and spaces' {
        InModuleScope SPOExport {
            ConvertTo-SPOSafePathPart -Name '  Annual   report .  ' | Should -BeExactly 'Annual report'
        }
    }

    It 'returns _blank for empty, whitespace or dot-only names' -TestCases @(
        @{ In = '' }, @{ In = '   ' }, @{ In = '...' }, @{ In = $null }
    ) {
        InModuleScope SPOExport -Parameters @{ In = $In } {
            param($In)
            ConvertTo-SPOSafePathPart -Name $In | Should -BeExactly '_blank'
        }
    }

    It 'prefixes reserved device name <In>' -TestCases @(
        @{ In = 'CON'; Out = '_CON' }
        @{ In = 'nul.txt'; Out = '_nul.txt' }
        @{ In = 'COM1.log'; Out = '_COM1.log' }
        @{ In = 'CONSOLE.txt'; Out = 'CONSOLE.txt' }
    ) {
        InModuleScope SPOExport -Parameters @{ In = $In; Out = $Out } {
            param($In, $Out)
            ConvertTo-SPOSafePathPart -Name $In | Should -BeExactly $Out
        }
    }

    It 'does not URL-decode names (a literal %20 stays distinct from a space)' {
        InModuleScope SPOExport {
            ConvertTo-SPOSafePathPart -Name 'Product%20Warranty.pdf' | Should -BeExactly 'Product_20Warranty.pdf'
            ConvertTo-SPOSafePathPart -Name 'A+B.pdf' | Should -BeExactly 'A+B.pdf'
        }
    }

    Context 'truncation' {
        It 'keeps names at or below MaxLength unchanged' {
            InModuleScope SPOExport {
                $name = ('x' * 76) + '.pdf'
                ConvertTo-SPOSafePathPart -Name $name -MaxLength 80 | Should -BeExactly $name
            }
        }

        It 'truncates long names to MaxLength, keeps the extension and adds a hash' {
            InModuleScope SPOExport {
                $name = ('Very long project document name ' * 5) + '.docx'
                $safe = ConvertTo-SPOSafePathPart -Name $name -MaxLength 80
                $safe.Length | Should -BeLessOrEqual 80
                $safe | Should -Match '_[0-9a-f]{8}\.docx$'
            }
        }

        It 'is deterministic and gives different names to different originals' {
            InModuleScope SPOExport {
                $a = ('A' * 100) + '-one.txt'
                $b = ('A' * 100) + '-two.txt'
                ConvertTo-SPOSafePathPart -Name $a | Should -BeExactly (ConvertTo-SPOSafePathPart -Name $a)
                ConvertTo-SPOSafePathPart -Name $a | Should -Not -Be (ConvertTo-SPOSafePathPart -Name $b)
            }
        }

        It 'drops overly long extensions instead of keeping them' {
            InModuleScope SPOExport {
                $safe = ConvertTo-SPOSafePathPart -Name (('n' * 90) + '.averyveryverylongextension') -MaxLength 40
                $safe.Length | Should -BeLessOrEqual 40
                $safe | Should -Match '_[0-9a-f]{8}$'
            }
        }
    }
}

Describe 'Get-SPORelativeLibraryPath' {
    It 'returns <Out> for <FileRef>' -TestCases @(
        @{ FileRef = '/sites/hr/Shared Documents/A/b.txt'; Root = '/sites/hr/Shared Documents'; Out = 'A/b.txt' }
        @{ FileRef = '/sites/hr/shared documents/b.txt'; Root = '/sites/hr/Shared Documents/'; Out = 'b.txt' }
        @{ FileRef = '/sites/hr/Shared Documents'; Root = '/sites/hr/Shared Documents'; Out = '' }
        @{ FileRef = '/sites/hr/Shared Documents2/x.txt'; Root = '/sites/hr/Shared Documents'; Out = 'sites/hr/Shared Documents2/x.txt' }
        @{ FileRef = '/sites//hr\Docs/x.txt'; Root = '/sites/hr/Docs'; Out = 'x.txt' }
    ) {
        InModuleScope SPOExport -Parameters @{ FileRef = $FileRef; Root = $Root; Out = $Out } {
            param($FileRef, $Root, $Out)
            Get-SPORelativeLibraryPath -FileRef $FileRef -LibraryRootUrl $Root | Should -BeExactly $Out
        }
    }
}

Describe 'Get-SPOLocalItemPath' {
    It 'sanitizes every segment and combines them under the library root' {
        InModuleScope SPOExport -Parameters @{ Root = $TestDrive } {
            param($Root)
            $expected = [System.IO.Path]::Combine($Root, 'Finance', 'Q1_ plan', 'a_b.xlsx')
            Get-SPOLocalItemPath -LibraryLocalRoot $Root -RelativePath 'Finance/Q1: plan/a#b.xlsx' | Should -BeExactly $expected
        }
    }

    It 'returns the root for an empty relative path' {
        InModuleScope SPOExport -Parameters @{ Root = $TestDrive } {
            param($Root)
            Get-SPOLocalItemPath -LibraryLocalRoot $Root -RelativePath '' | Should -BeExactly $Root
        }
    }
}

Describe 'Get-SPOWebFolderName' {
    It 'uses title and host for the root web' {
        InModuleScope SPOExport {
            Get-SPOWebFolderName -Title 'Team Site' -Url 'https://contoso.sharepoint.com/' | Should -BeExactly 'Team Site - contoso.sharepoint.com'
        }
    }

    It 'includes the server-relative path for subsites' {
        InModuleScope SPOExport {
            Get-SPOWebFolderName -Title 'HR' -Url 'https://contoso.sharepoint.com/sites/hr/policies' | Should -BeExactly 'HR - contoso.sharepoint.com_sites_hr_policies'
        }
    }

    It 'falls back to the host when the title is empty' {
        InModuleScope SPOExport {
            Get-SPOWebFolderName -Title '' -Url 'https://contoso.sharepoint.com/sites/a' | Should -BeExactly 'contoso.sharepoint.com - contoso.sharepoint.com_sites_a'
        }
    }
}

Describe 'Get-SPODownloadUrlCandidate' {
    It 'returns only the original for a plain name' {
        InModuleScope SPOExport {
            @(Get-SPODownloadUrlCandidate -FileRef '/sites/a/Docs/plain.pdf') | Should -BeExactly @('/sites/a/Docs/plain.pdf')
        }
    }

    It 'adds encoded variants for % and # in the documented order' {
        InModuleScope SPOExport {
            $c = @(Get-SPODownloadUrlCandidate -FileRef '/s/Docs/100% #1.pdf')
            $c[0] | Should -BeExactly '/s/Docs/100% #1.pdf'
            $c[1] | Should -BeExactly '/s/Docs/100%25 %231.pdf'
            $c[2] | Should -BeExactly '/s/Docs/100% %231.pdf'
            $c | Should -HaveCount 3
        }
    }

    It 'adds a decoded variant when the name contains an escape sequence' {
        InModuleScope SPOExport {
            $c = @(Get-SPODownloadUrlCandidate -FileRef '/s/Docs/Product%20Warranty.pdf')
            $c | Should -Contain '/s/Docs/Product Warranty.pdf'
            $c | Should -Contain '/s/Docs/Product%2520Warranty.pdf'
        }
    }
}

Describe 'Test-SPOPathUnderPrefix' {
    It 'returns <Out> for <Path>' -TestCases @(
        @{ Path = '/s/Docs/Old/x.pst'; Out = $true }
        @{ Path = '/s/docs/old'; Out = $true }
        @{ Path = '/s/Docs/Older/x.pst'; Out = $false }
        @{ Path = '/s/Docs/x.pst'; Out = $false }
    ) {
        InModuleScope SPOExport -Parameters @{ Path = $Path; Out = $Out } {
            param($Path, $Out)
            Test-SPOPathUnderPrefix -Path $Path -Prefix @('', '/s/Docs/Old/') | Should -Be $Out
        }
    }

    It 'returns false without prefixes' {
        InModuleScope SPOExport {
            Test-SPOPathUnderPrefix -Path '/s/Docs/x' -Prefix @() | Should -BeFalse
        }
    }
}

Describe 'Test-SPOPathWithinRoot' {
    It 'accepts paths inside the root and rejects escapes' {
        InModuleScope SPOExport -Parameters @{ Root = $TestDrive } {
            param($Root)
            Test-SPOPathWithinRoot -Path (Join-Path $Root 'a/b.txt') -Root $Root | Should -BeTrue
            Test-SPOPathWithinRoot -Path (Join-Path $Root '../outside.txt') -Root $Root | Should -BeFalse
            Test-SPOPathWithinRoot -Path $Root -Root $Root | Should -BeFalse
            Test-SPOPathWithinRoot -Path "$Root-sibling/x.txt" -Root $Root | Should -BeFalse
            Test-SPOPathWithinRoot -Path '' -Root $Root | Should -BeFalse
        }
    }
}

Describe 'Get-SPOLibraryKey' {
    It 'normalizes case and trailing slashes' {
        InModuleScope SPOExport {
            Get-SPOLibraryKey -WebUrl 'https://Contoso.sharepoint.com/sites/A/' -LibraryTitle ' Documents ' |
                Should -BeExactly 'https://contoso.sharepoint.com/sites/a|documents'
        }
    }
}
