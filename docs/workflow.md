# Export workflow

A complete export follows this loop: **export, audit, repair, ZIP check, audit again**, until the audit shows only the gaps you have accepted.

## 0. Pilot

Export one small site with `-SiteUrl`, audit it, and open a few files. This confirms authentication, permissions, disk throughput and the folder layout before you commit to a multi-day run.

## 1. Export

```powershell
./scripts/Export-SPOTenant.ps1 -ConfigPath ./config/export.psd1 -WhatIf   # plan only
./scripts/Export-SPOTenant.ps1 -ConfigPath ./config/export.psd1
```

Local layout:

```
<ExportRoot>\
  <Web title> - <host>[_<path>]\         one folder per site or subsite
    <Library title>\                    every document library, hidden ones included
      <folders and files>               names sanitized; long names shortened with a hash
```

The export is safe to stop at any time. On the next run:

- libraries logged as `Completed` in an earlier `export-libraries-*.csv` are skipped (use `-ReprocessCompletedLibraries` to check them again);
- files already present with a matching size are skipped;
- files present with a different size are logged to `export-mismatches-*.csv` and left alone (use `-RedownloadSizeMismatch`, or the repair step).

Useful options for targeted runs: `-OnlyWebUrl`, `-OnlyLibraryTitle`, `SkipFolderRef` / `SkipFileRef` for known problem paths (they are logged in the error log and handled later in the repair step).

### Export logs (`LogRoot`, prefix `export-`)

| File | Content |
|---|---|
| `export-success-*.csv` | Downloaded files, with expected and actual size and download method |
| `export-errors-*.csv` | Failures and skip-list entries (stage, target, error) |
| `export-webs-*.csv`, `export-libraries-*.csv` | Progress per web and library, with counts and status |
| `export-mismatches-*.csv` | Existing or downloaded files whose size differs |
| `export-planned-*.csv` | Files a `-WhatIf` run would download |
| `export-skipped-*.csv` | Skipped files (only with `-LogSkippedFiles`) |
| `export-activity-*.log` | The single item currently being processed |

## 2. Audit

```powershell
./scripts/Test-SPOExportCompleteness.ps1 -ConfigPath ./config/export.psd1
```

This step is read-only. It takes a new inventory of SharePoint and checks every folder and file against the local copy, using the same path rules as the export. Outputs (prefix `audit-`): `missing-files`, `size-mismatches`, `missing-folders`, `missing-libraries`, `errors`, `webs`, `summary`, and optionally `present-files`.

Read `audit-errors` first. Sites or libraries the account cannot read are listed there, not as missing files, so 100 % coverage of the sites that were readable is not the same as 100 % of the tenant.

## 3. Repair

```powershell
./scripts/Repair-SPOExport.ps1 -ConfigPath ./config/export.psd1 -FromLatestAudit           # work list only
./scripts/Repair-SPOExport.ps1 -ConfigPath ./config/export.psd1 -FromLatestAudit -Apply
```

Review `repair-worklist-*.csv`: each row has `Include` and `Reason`. By default, size-mismatch rows that matched by approximate name and rows pointing outside `ExportRoot` are skipped. Filters such as `-IncludeExtension`, `-ExcludeExtension` and `-MaxFileSizeGB` let you handle very large files separately. For example, run everything except `.zip` first, then the ZIP files on their own with `-KeepPartial` so a failed download can be inspected.

With `-Apply`, each file is downloaded to `<name>.partial`, checked against the expected size, and only then moved over the existing file. When the new download still mismatches, the old file is kept and the failure is logged (`-SizeMismatchAction Keep` changes this).

## 4. ZIP validation

```powershell
./scripts/Test-SPOExportZip.ps1 -ConfigPath ./config/export.psd1 -Method DotNet -Deep
```

A truncated ZIP is unusable even when only a few kilobytes are missing, because the archive's directory sits at the end of the file. The .NET check catches truncation. `-Deep` also decompresses every entry, and `-Method SevenZip` runs `7z t` with CRC checks.

To get a re-download list for invalid ZIPs, run the audit with `-LogPresentFiles` and pass that CSV as `-AuditCsv`. The invalid-ZIP CSV then contains `WebUrl` and `FileRef` and can be passed to `Repair-SPOExport.ps1 -RedownloadCsv`.

## 5. Audit again and close out

Repeat steps 2 to 4 until what remains is understood: files that cannot be downloaded, accepted variances, sites excluded on purpose. Then:

- revoke any temporary grants (`Revoke-SPOExportSiteAdmin.ps1 -Apply`);
- remove the app registration or its certificate;
- archive the final audit summary together with the export as evidence of completeness.
