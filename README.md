# SharePoint Online Export Toolkit

A PowerShell 7 module and entry scripts for exporting SharePoint Online document libraries to local disk and checking that the export is complete. You can export a whole tenant or chosen sites, compare the result with a fresh SharePoint inventory, and download whatever is missing or damaged, all built on [PnP.PowerShell](https://pnp.github.io/powershell/).

## Overview

| Step | Tool | What it does |
|---|---|---|
| 1. Export | `Export-SPOTenant.ps1` / `Invoke-SPOExport` | Downloads every document library, including hidden and system libraries such as the Preservation Hold Library, from site collections and their subsites. The export can be resumed. |
| 2. Verify | `Test-SPOExportCompleteness.ps1` / `Invoke-SPOExportAudit` | Takes a new inventory of SharePoint and compares every folder and file with the local copy. Writes CSV files listing missing and size-mismatched items, plus a coverage summary. |
| 3. Repair | `Repair-SPOExport.ps1` / `Invoke-SPOExportRepair` | Uses the audit CSVs to download missing files and replace size-mismatched files. It is a preview unless you pass `-Apply`. |
| 4. ZIP check | `Test-SPOExportZip.ps1` / `Invoke-SPOZipValidation` | Checks every ZIP in the export (.NET or 7-Zip), since large archives are the files most often truncated during download. |
| Optional | `Grant-` / `Revoke-SPOExportSiteAdmin.ps1` | Temporarily makes the export account site collection admin, with a manifest so every grant can be revoked. A high-impact step, previewed by default. |

## Why

SharePoint Online has no built-in bulk export of all libraries in a tenant. The "sync" and "download" buttons in the browser fail on large libraries, and they skip hidden libraries, long paths and names containing special characters. When content is migrated, archived or kept for compliance, you often also have to show that the export is complete, not just hope it is. This toolkit handles both parts: a resumable export and an independent audit with a repair loop.

Problems it handles that a naive `Get-PnPFile` loop does not:

- **Characters that are invalid on Windows** (`: * ? " < > |`) and names that break URLs or wildcards (`# % [ ] { } ~`). These characters are replaced. File names that collide after sanitizing get a stable hash suffix.
- **Long paths.** Each path segment is shortened to a configurable length, with a hash of the original name added, so names stay unique and identical between runs. Short file extensions are kept.
- **Names that `Get-PnPFile` cannot address.** The tool tries several URL encodings and then falls back to CSOM `OpenBinaryStream`.
- **Interrupted downloads.** Each file downloads to a `.partial` name, its size is checked against SharePoint, and only then is it moved into place. A file already on disk is never deleted until a verified replacement exists.
- **Expired sessions, throttling and network errors.** The tool re-authenticates and retries with increasing delays.
- **Runs that take days.** Libraries already completed and files already present are skipped, and an activity file shows the exact item being processed when a run seems stuck.

## Audience

Microsoft 365 and SharePoint administrators who need an offline copy of document libraries (for migrations, archiving, retention or decommissioning) and who are comfortable with PowerShell and Entra ID app registrations.

## Contents

| Path | Purpose | Testing status |
|---|---|---|
| `src/SPOExport/` | PowerShell module containing all logic | see below |
| `Invoke-SPOExport` | Resumable export of libraries in sites and subsites | **Tested** with mocked PnP cmdlets (folder layout, resume, skip lists, size mismatch, WhatIf, failures) |
| `Invoke-SPOExportAudit` | Read-only comparison of SharePoint with the local export | **Tested** with mocked PnP cmdlets |
| `Invoke-SPOExportRepair` | Repair from audit CSVs (missing files, size mismatches, re-download lists) | **Tested** with mocked PnP cmdlets (preview, apply, filters, path-escape refusal, WhatIf) |
| `Test-SPOZipArchive`, `Invoke-SPOZipValidation` | ZIP integrity checks (.NET, optional deep decompression, 7-Zip) | **Tested** against real synthetic ZIP files (valid, truncated, corrupt, not a ZIP); 7-Zip path tested with a fake executable |
| `Grant-SPOExportSiteAdmin`, `Revoke-SPOExportSiteAdmin` | Temporary site collection admin grants, with a manifest and revocation | **Tested** with mocked PnP cmdlets (preview, before-state, WhatIf, revoke only what was granted) |
| `New-SPOConnectionSetting`, `Import-SPOExportConfig` | Authentication settings and configuration loading | **Tested** |
| CSOM download fallback (`Save-SPOFileViaCsom`, private) | Last-resort download for names `Get-PnPFile` cannot address | **Statically validated** only (needs CSOM and a live tenant) |
| `scripts/*.ps1` | Thin entry scripts that read `config/*.psd1` | Parse and help checks. The shared helper is **Tested**. `Test-SPOExportZip.ps1` runs end to end in the tests. The others are **Statically validated**. |
| `config/export.example.psd1` | Example configuration with fictional values | Loaded by tests |
| `docs/` | App registration, workflow, troubleshooting | |

No part of this toolkit has been run against a live tenant in its current form. Nothing here is labelled production-ready. See [Testing](#testing).

## Requirements

- PowerShell 7.2 or later (PnP.PowerShell 2.x and 3.x require PowerShell 7).
- [PnP.PowerShell](https://pnp.github.io/powershell/) for every command except ZIP validation.
- Your own Entra ID app registration. PnP.PowerShell no longer ships a shared multi-tenant app. See [docs/app-registration.md](docs/app-registration.md).
- Read access to every site you export. Tenant-wide discovery needs SharePoint admin rights or the app-only permissions listed in the app registration guide.
- Optional: 7-Zip for full ZIP integrity tests. It is used automatically only from its standard Windows install location. Elsewhere, pass `-SevenZipPath`, because PATH is deliberately not searched.
- Disk space larger than the tenant's storage figure. The admin center figure includes version history and the recycle bin, so the export is usually smaller, but plan with headroom.

## Installation

```powershell
Install-Module PnP.PowerShell -Scope CurrentUser
git clone <this repository>
cd sharepoint-online-export-toolkit
Copy-Item ./config/export.example.psd1 ./config/export.psd1   # ignored by git
```

You can call the module directly instead of using the scripts:

```powershell
Import-Module ./src/SPOExport/SPOExport.psd1
Get-Command -Module SPOExport
```

## Configuration

Edit `config/export.psd1`. Sections:

- `Connection`: `AuthMode` (`Certificate` or `Interactive`), `ClientId`, `Tenant`, and either `CertificateThumbprint` or `CertificatePath`. No secrets are stored. A PFX password is prompted for at run time.
- `Common`: `TenantAdminUrl`, optional `SiteUrl` list (leave it empty to discover all sites), `IncludeSubWebs`, `ExportRoot`, `LogRoot` (keep it outside `ExportRoot`), `MaxPathPartLength`.
- `Export`, `Audit`, `Repair`, `Zip`, `SiteAdmin`: per-command options. A key that does not match a parameter of that command is reported as an error, so typos are caught.

Values given on the command line override the file. `MaxPathPartLength` must stay the same across export, audit and repair, because it determines the local paths.

## Usage

The examples below use the fictional tenant `contoso`.

```powershell
# 1. Preview the export: nothing is downloaded, the plan goes to export-planned-*.csv
./scripts/Export-SPOTenant.ps1 -ConfigPath ./config/export.psd1 -WhatIf

# 2. Export (safe to stop and re-run)
./scripts/Export-SPOTenant.ps1 -ConfigPath ./config/export.psd1 -Verbose

# 3. Audit
./scripts/Test-SPOExportCompleteness.ps1 -ConfigPath ./config/export.psd1

# 4. Review, then apply the repair from the latest audit
./scripts/Repair-SPOExport.ps1 -ConfigPath ./config/export.psd1 -FromLatestAudit
./scripts/Repair-SPOExport.ps1 -ConfigPath ./config/export.psd1 -FromLatestAudit -Apply

# 5. Check ZIP files, then audit again
./scripts/Test-SPOExportZip.ps1 -ConfigPath ./config/export.psd1 -Method DotNet -Deep
./scripts/Test-SPOExportCompleteness.ps1 -ConfigPath ./config/export.psd1
```

Using the module directly:

```powershell
Import-Module ./src/SPOExport/SPOExport.psd1
$conn = New-SPOConnectionSetting -ClientId '00000000-0000-0000-0000-000000000000' -AuthMode Certificate `
    -Tenant 'contoso.onmicrosoft.com' -CertificateThumbprint '<thumbprint>'
$audit = Invoke-SPOExportAudit -ConnectionSetting $conn -SiteUrl 'https://contoso.sharepoint.com/sites/projects' `
    -IncludeSubWebs -ExportRoot 'D:\SPOExport' -LogRoot 'D:\SPOExport-Logs'
$audit | Format-List SourceFiles, PresentFiles, MissingFiles, SizeMismatches, FileCoveragePercent
```

[docs/workflow.md](docs/workflow.md) walks through the full process, including the layout of logs and CSV files.

## Safety

- **SharePoint is never modified by export, audit, repair or ZIP validation.** They only read from SharePoint and write to the local disk.
- **Repair is a preview by default.** Without `-Apply` it only writes the work list. Targets outside `ExportRoot` and URLs that are not SharePoint Online are refused, even when a CSV lists them.
- **Existing local files are replaced only after a verified download**, in both repair and export (`-RedownloadSizeMismatch`). If the new copy fails size verification, the existing file is left untouched and the failure is logged.
- **`-WhatIf`** works on export, repair and the grant/revoke commands. Log files are still written in WhatIf mode, so you can review the plan.
- **Granting site collection admin is high-impact.** `Grant-SPOExportSiteAdmin` gives the account full control of every site in scope. It is a preview without `-Apply`, needs an explicit scope (`-SiteUrl`, or `-AllSites` for the whole tenant), prompts for each site (ConfirmImpact High), records the before-state, never touches OneDrive, and `Revoke-SPOExportSiteAdmin` removes only the grants it made. Prefer app-only certificate authentication with `Sites.Read.All`, which needs no grants at all. Get approval from the data owner before using it.
- **Treat the export as sensitive data.** It is a full copy of the organization's documents. Store it encrypted, limit who can access it, and delete it according to your retention requirements. The logs contain file names and URLs.
- **Permissions:** see [docs/app-registration.md](docs/app-registration.md). Use the least privilege that works for you.

## Limitations

- Only document libraries are exported: current file versions and folders. Version history, list items, pages as rendered content, permissions, metadata columns and recycle bin contents are not exported.
- OneDrive personal sites are excluded unless `-IncludePersonalSites` is used, and the site-admin grant never includes them.
- Folders whose names collide after sanitizing (for example `A#` and `A%`) share one local folder. Colliding file names are made unique.
- A site renamed between export and audit gets a new local folder name, because the title is part of the folder name.
- Size verification compares byte counts with SharePoint's `File_x0020_Size`. It does not compare content hashes. Small files may differ by up to 4 KB (configurable), because SharePoint can report slightly different sizes for small Office and system files.
- `Get-PnPFile` can occasionally hang on a single file. The activity file shows which one. Add it to `SkipFileRef` and fetch it in the repair pass. See [docs/troubleshooting.md](docs/troubleshooting.md).
- Paths longer than 260 characters need Windows long path support enabled.

## Testing

All tests run in a disposable container with no network access, using stub functions in place of the PnP.PowerShell cmdlets plus Pester mocks. Nothing contacts SharePoint.

```bash
podman run --rm --network=none -v "$PWD:/src:Z" <pwsh image with Pester 5+ and PSScriptAnalyzer> \
  pwsh -NoProfile -Command "Invoke-ScriptAnalyzer -Path /src -Recurse -Settings /src/PSScriptAnalyzerSettings.psd1; Invoke-Pester -Path /src/tests -Output Detailed"
```

Current result: **205 tests passed, 0 failed**. PSScriptAnalyzer reports **0 errors and 0 warnings**. The suppressions are justified in code: Pester variable scoping in tests, PnP stubs, and one delegated `ShouldProcess`.

What the tests cover: filename sanitization and truncation, local path building, collision handling, URL variants, size tolerance, resume decisions, approximate matching, audit classification, repair work-list filters, download retry/re-authentication/fallback/partial-file handling, WhatIf behaviour, the ZIP checks on real synthetic archives, grant and revoke behaviour, and configuration loading.

What they do not cover: real PnP.PowerShell behaviour, authentication, throttling, CSOM, and very large libraries. Before relying on the toolkit, run a pilot against one small site and audit it.

## AI-assisted development

These tools were developed with AI assistance. The initial implementations were generated step by step with an AI assistant from the maintainer's requirements. The maintainer then consolidated, refactored, sanitized and tested them. Review every script before using it in your environment.

## License

[MIT](LICENSE)
