<#
.SYNOPSIS
    Stub definitions of the PnP.PowerShell cmdlets used by SPOExport.
.DESCRIPTION
    PnP.PowerShell is not installed in the test environment and tests never contact
    SharePoint. These global stubs give Pester something to Mock with the same
    parameter names. Every stub throws, so a test that forgets a Mock fails loudly
    instead of silently passing.
.NOTES
    Dot-source this file in BeforeAll before importing the module.
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalFunctions', '', Justification = 'Stubs must be global so the module under test can resolve them.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub parameters exist only so Pester mocks can bind them.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Stubs of external cmdlets; they never change state.')]
[CmdletBinding()]
param()

function global:Connect-PnPOnline {
    [CmdletBinding()]
    param(
        [string]$Url,
        [string]$ClientId,
        [switch]$Interactive,
        [string]$Tenant,
        [string]$Thumbprint,
        [string]$CertificatePath,
        [securestring]$CertificatePassword
    )
    throw 'Stub Connect-PnPOnline called without a Mock.'
}

function global:Disconnect-PnPOnline {
    [CmdletBinding()]
    param()
    throw 'Stub Disconnect-PnPOnline called without a Mock.'
}

function global:Get-PnPWeb {
    [CmdletBinding()]
    param([string[]]$Includes)
    throw 'Stub Get-PnPWeb called without a Mock.'
}

function global:Get-PnPSubWeb {
    [CmdletBinding()]
    param([switch]$Recurse, [string[]]$Includes)
    throw 'Stub Get-PnPSubWeb called without a Mock.'
}

function global:Get-PnPList {
    [CmdletBinding()]
    param([string[]]$Includes)
    throw 'Stub Get-PnPList called without a Mock.'
}

function global:Get-PnPListItem {
    [CmdletBinding()]
    param([object]$List, [int]$PageSize, [string[]]$Fields)
    throw 'Stub Get-PnPListItem called without a Mock.'
}

function global:Get-PnPFile {
    [CmdletBinding()]
    param([string]$Url, [string]$Path, [string]$FileName, [switch]$AsFile, [switch]$Force)
    throw 'Stub Get-PnPFile called without a Mock.'
}

function global:Get-PnPContext {
    [CmdletBinding()]
    param()
    throw 'Stub Get-PnPContext called without a Mock.'
}

function global:Get-PnPTenantSite {
    [CmdletBinding()]
    param()
    throw 'Stub Get-PnPTenantSite called without a Mock.'
}

function global:Set-PnPTenantSite {
    [CmdletBinding()]
    param([string]$Identity, [string[]]$Owners)
    throw 'Stub Set-PnPTenantSite called without a Mock.'
}

function global:Get-PnPSiteCollectionAdmin {
    [CmdletBinding()]
    param()
    throw 'Stub Get-PnPSiteCollectionAdmin called without a Mock.'
}

function global:Remove-PnPSiteCollectionAdmin {
    [CmdletBinding()]
    param([string[]]$Owners)
    throw 'Stub Remove-PnPSiteCollectionAdmin called without a Mock.'
}
