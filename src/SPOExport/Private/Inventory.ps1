# Source inventory: sites, webs, libraries, items, and the local path plan.

function Select-SPOTenantSite {
    <#
    .SYNOPSIS
        Filters tenant site objects down to the sites to process.
    .DESCRIPTION
        Removes redirect sites (REDIRECTSITE#0), OneDrive personal sites unless
        IncludePersonalSites is set, and URLs matching any ExcludeUrlPattern
        (wildcards, case-insensitive). Returns sorted unique URLs.
    .PARAMETER Site
        Objects with Url and Template properties (Get-PnPTenantSite output).
    .PARAMETER IncludePersonalSites
        Keep OneDrive personal sites.
    .PARAMETER ExcludeUrlPattern
        Wildcard patterns of site URLs to skip.
    .EXAMPLE
        Get-PnPTenantSite | Select-SPOTenantSite -ExcludeUrlPattern '*/sites/archive*'
    .NOTES
        Pure function.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Site,

        [Parameter()]
        [switch]$IncludePersonalSites,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [string[]]$ExcludeUrlPattern
    )

    $selected = foreach ($item in $Site) {
        if ($null -eq $item -or [string]::IsNullOrWhiteSpace([string]$item.Url)) {
            continue
        }

        $url = ([string]$item.Url).TrimEnd('/')
        $template = if ($item.PSObject.Properties['Template']) { [string]$item.Template } else { '' }

        if ($template -eq 'REDIRECTSITE#0') {
            continue
        }

        if (-not $IncludePersonalSites -and ($url -like '*-my.sharepoint.com*' -or $url -like '*/personal/*')) {
            continue
        }

        $excluded = $false
        foreach ($pattern in @($ExcludeUrlPattern)) {
            if ($pattern -and $url -like $pattern) {
                $excluded = $true
                break
            }
        }

        if (-not $excluded) {
            $url
        }
    }

    return [string[]]@($selected | Sort-Object -Unique)
}

function Get-SPOSiteUrlList {
    <#
    .SYNOPSIS
        Returns the site collection URLs to process.
    .DESCRIPTION
        When SiteUrl is given, returns those URLs (trimmed, unique). Otherwise
        connects to the tenant admin site, lists all site collections with
        Get-PnPTenantSite and filters them with Select-SPOTenantSite.
    .PARAMETER ConnectionSetting
        Object from New-SPOConnectionSetting.
    .PARAMETER SiteUrl
        Explicit site collection URLs.
    .PARAMETER TenantAdminUrl
        Tenant admin URL, for example https://contoso-admin.sharepoint.com.
    .PARAMETER IncludePersonalSites
        Include OneDrive personal sites during discovery.
    .PARAMETER ExcludeSiteUrlPattern
        Wildcard patterns of site URLs to skip.
    .EXAMPLE
        Get-SPOSiteUrlList -ConnectionSetting $conn -TenantAdminUrl 'https://contoso-admin.sharepoint.com'
    .NOTES
        Discovery requires SharePoint admin rights (or Sites.FullControl.All app-only).
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('SPOExport.ConnectionSetting')]
        [psobject]$ConnectionSetting,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [string[]]$SiteUrl,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$TenantAdminUrl,

        [Parameter()]
        [switch]$IncludePersonalSites,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [string[]]$ExcludeSiteUrlPattern
    )

    $explicit = @($SiteUrl | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    if ($explicit.Count -gt 0) {
        $sites = $explicit | ForEach-Object { [pscustomobject]@{ Url = $_.Trim(); Template = '' } }
        return Select-SPOTenantSite -Site @($sites) -IncludePersonalSites -ExcludeUrlPattern $ExcludeSiteUrlPattern
    }

    if ([string]::IsNullOrWhiteSpace($TenantAdminUrl)) {
        throw 'Specify SiteUrl, or TenantAdminUrl for tenant-wide discovery.'
    }

    Connect-SPOExportSite -Url $TenantAdminUrl -ConnectionSetting $ConnectionSetting
    $tenantSites = @(Get-PnPTenantSite -ErrorAction Stop)
    return Select-SPOTenantSite -Site $tenantSites -IncludePersonalSites:$IncludePersonalSites -ExcludeUrlPattern $ExcludeSiteUrlPattern
}

function Get-SPOWebScope {
    <#
    .SYNOPSIS
        Returns the webs (root web and optionally all subsites) of each site collection.
    .DESCRIPTION
        Connects to each site collection and returns objects with SiteUrl, Title, Url
        and ServerRelativeUrl. Connection or enumeration failures are written to
        ErrorLogPath and the site is skipped.
    .PARAMETER ConnectionSetting
        Object from New-SPOConnectionSetting.
    .PARAMETER SiteUrl
        Site collection URLs.
    .PARAMETER IncludeSubWebs
        Include subsites recursively.
    .PARAMETER ErrorLogPath
        CSV error log.
    .EXAMPLE
        Get-SPOWebScope -ConnectionSetting $conn -SiteUrl $sites -IncludeSubWebs -ErrorLogPath $logs.errors
    .NOTES
        Internal helper shared by export and audit.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [PSTypeName('SPOExport.ConnectionSetting')]
        [psobject]$ConnectionSetting,

        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [string[]]$SiteUrl,

        [Parameter()]
        [switch]$IncludeSubWebs,

        [Parameter(Mandatory)]
        [string]$ErrorLogPath
    )

    foreach ($site in $SiteUrl) {
        try {
            Connect-SPOExportSite -Url $site -ConnectionSetting $ConnectionSetting
            $webs = [System.Collections.Generic.List[object]]::new()
            $webs.Add((Get-PnPWeb -Includes 'ServerRelativeUrl' -ErrorAction Stop))
            if ($IncludeSubWebs) {
                foreach ($subWeb in @(Get-PnPSubWeb -Recurse -Includes 'ServerRelativeUrl' -ErrorAction Stop)) {
                    if ($null -ne $subWeb) {
                        $webs.Add($subWeb)
                    }
                }
            }

            foreach ($web in $webs) {
                [pscustomobject]@{
                    SiteUrl           = $site
                    Title             = [string]$web.Title
                    Url               = ([string]$web.Url).TrimEnd('/')
                    ServerRelativeUrl = [string]$web.ServerRelativeUrl
                }
            }
        }
        catch {
            Write-Warning "Skipping site $site - $($_.Exception.Message)"
            Write-SPOCsvRow -Path $ErrorLogPath -Row ([ordered]@{ Stage = 'EnumerateWebs'; WebUrl = $site; Library = ''; Target = $site; Error = $_.Exception.Message })
        }
    }
}

function Select-SPODocumentLibrary {
    <#
    .SYNOPSIS
        Filters lists down to the document libraries to process.
    .DESCRIPTION
        Keeps lists with BaseTemplate 101 (document library), including hidden and
        system libraries such as the Preservation Hold Library unless ExcludeHidden
        is set. Applies title exclusions and the optional single-title filter.
        Returns objects with Title, Id, Hidden, ItemCount and RootFolderUrl.
    .PARAMETER List
        Get-PnPList output (RootFolder loaded).
    .PARAMETER ExcludeHidden
        Skip hidden libraries.
    .PARAMETER ExcludeTitle
        Library titles to skip (case-insensitive).
    .PARAMETER OnlyTitle
        Process only this library title.
    .EXAMPLE
        Get-PnPList -Includes RootFolder | Select-SPODocumentLibrary -ExcludeTitle 'Form Templates'
    .NOTES
        Pure function.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$List,

        [Parameter()]
        [switch]$ExcludeHidden,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [string[]]$ExcludeTitle,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$OnlyTitle
    )

    foreach ($item in $List) {
        if ($null -eq $item -or [int]$item.BaseTemplate -ne 101) {
            continue
        }

        if ($ExcludeHidden -and [bool]$item.Hidden) {
            continue
        }

        if (@($ExcludeTitle) -contains $item.Title) {
            continue
        }

        if ($OnlyTitle -and $item.Title -ne $OnlyTitle) {
            continue
        }

        [pscustomobject]@{
            Title         = [string]$item.Title
            Id            = $item.Id
            Hidden        = [bool]$item.Hidden
            ItemCount     = $item.ItemCount
            RootFolderUrl = [string]$item.RootFolder.ServerRelativeUrl
        }
    }
}

function ConvertTo-SPOSourceItem {
    <#
    .SYNOPSIS
        Converts a PnP list item into a plain record.
    .DESCRIPTION
        Returns FileRef, LeafName, IsFolder and Size (File_x0020_Size, or -1 when the
        value is missing). SMTotalSize is intentionally not used as a fallback: it
        includes version history and would cause false size mismatches.
    .PARAMETER Item
        A list item with a FieldValues dictionary.
    .EXAMPLE
        Get-PnPListItem -List $id | ConvertTo-SPOSourceItem
    .NOTES
        Pure function.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory, ValueFromPipeline)]
        [AllowNull()]
        [object]$Item
    )

    process {
        if ($null -eq $Item) {
            return
        }

        $values = $Item.FieldValues
        $fileRef = [string]$values['FileRef']
        if ([string]::IsNullOrWhiteSpace($fileRef)) {
            return
        }

        $fsObjType = [string]$values['FSObjType']
        $leaf = [string]$values['FileLeafRef']
        if ([string]::IsNullOrWhiteSpace($leaf)) {
            $leaf = $fileRef.TrimEnd('/').Split('/')[-1]
        }

        [pscustomobject]@{
            FileRef  = $fileRef
            LeafName = $leaf
            IsFolder = ($fsObjType -eq '1' -or $fsObjType -eq 'Folder')
            Size     = ConvertTo-SPOSize -Value ([string]$values['File_x0020_Size'])
        }
    }
}

function Get-SPOLibraryItem {
    <#
    .SYNOPSIS
        Returns all folders and files of a library as source records.
    .PARAMETER Library
        Library record from Select-SPODocumentLibrary.
    .PARAMETER PageSize
        Paging size for Get-PnPListItem (handles libraries above the list view threshold).
    .EXAMPLE
        Get-SPOLibraryItem -Library $lib -PageSize 1000
    .NOTES
        Requires an active PnP connection to the library's web.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [pscustomobject]$Library,

        [Parameter()]
        [ValidateRange(100, 5000)]
        [int]$PageSize = 1000
    )

    $fields = @('FileRef', 'FileLeafRef', 'FSObjType', 'File_x0020_Size')
    Get-PnPListItem -List $Library.Id -PageSize $PageSize -Fields $fields -ErrorAction Stop | ConvertTo-SPOSourceItem
}

function Get-SPOLibraryItemPlan {
    <#
    .SYNOPSIS
        Maps every source item of a library to its canonical local path.
    .DESCRIPTION
        For each item, computes RelativePath (relative to the library root) and
        TargetPath under LibraryLocalRoot. Files whose sanitized paths collide in
        the same folder (for example 'a#b.txt' and 'a%b.txt') are disambiguated
        deterministically: every colliding file whose name was changed by
        sanitization gets a hash suffix of its original name. The result does not
        depend on item order, so export and audit always agree.
    .PARAMETER Item
        Source records from ConvertTo-SPOSourceItem.
    .PARAMETER LibraryRootUrl
        Server-relative URL of the library root folder.
    .PARAMETER LibraryLocalRoot
        Local folder for the library.
    .PARAMETER MaxPathPartLength
        Maximum length of each path segment.
    .EXAMPLE
        $plan = Get-SPOLibraryItemPlan -Item $items -LibraryRootUrl '/sites/a/Docs' -LibraryLocalRoot 'D:\Export\A\Docs'
    .NOTES
        Folder name collisions are not disambiguated; their contents share one
        local folder. See docs/troubleshooting.md.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Item,

        [Parameter(Mandatory)]
        [string]$LibraryRootUrl,

        [Parameter(Mandatory)]
        [string]$LibraryLocalRoot,

        [Parameter()]
        [ValidateRange(32, 255)]
        [int]$MaxPathPartLength = 80
    )

    $plan = [System.Collections.Generic.List[object]]::new()

    foreach ($source in $Item) {
        if ($null -eq $source) {
            continue
        }

        $relative = Get-SPORelativeLibraryPath -FileRef $source.FileRef -LibraryRootUrl $LibraryRootUrl
        if ([string]::IsNullOrWhiteSpace($relative)) {
            continue
        }

        if ($source.IsFolder) {
            $target = Get-SPOLocalItemPath -LibraryLocalRoot $LibraryLocalRoot -RelativePath $relative -MaxPathPartLength $MaxPathPartLength
            $leafName = $relative.Split('/')[-1]
            $safeLeaf = [System.IO.Path]::GetFileName($target)
        }
        else {
            $slash = $relative.LastIndexOf('/')
            $parentRelative = if ($slash -ge 0) { $relative.Substring(0, $slash) } else { '' }
            $leafName = if ($slash -ge 0) { $relative.Substring($slash + 1) } else { $relative }
            $parent = Get-SPOLocalItemPath -LibraryLocalRoot $LibraryLocalRoot -RelativePath $parentRelative -MaxPathPartLength $MaxPathPartLength
            $safeLeaf = ConvertTo-SPOSafePathPart -Name $leafName -MaxLength $MaxPathPartLength
            $target = [System.IO.Path]::Combine($parent, $safeLeaf)
        }

        $plan.Add([pscustomobject]@{
                FileRef      = $source.FileRef
                IsFolder     = [bool]$source.IsFolder
                Size         = [long]$source.Size
                RelativePath = $relative
                LeafName     = $leafName
                SafeLeafName = $safeLeaf
                TargetPath   = $target
                Collision    = $false
            })
    }

    $fileGroups = $plan | Where-Object { -not $_.IsFolder } | Group-Object -Property { $_.TargetPath.ToUpperInvariant() }
    foreach ($group in $fileGroups) {
        if ($group.Count -lt 2) {
            continue
        }

        foreach ($entry in $group.Group) {
            $entry.Collision = $true
            if (-not $entry.SafeLeafName.Equals($entry.LeafName, [System.StringComparison]::Ordinal)) {
                $newLeaf = Add-SPOHashSuffix -SafeName $entry.SafeLeafName -OriginalName $entry.LeafName -MaxLength $MaxPathPartLength
                $entry.TargetPath = [System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($entry.TargetPath), $newLeaf)
                $entry.SafeLeafName = $newLeaf
            }
        }
    }

    return $plan.ToArray()
}
