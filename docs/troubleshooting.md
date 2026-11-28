# Troubleshooting

## "Please specify a valid client id for an Entra ID App Registration"

PnP.PowerShell requires your own app registration. See [app-registration.md](app-registration.md).

## The export is much smaller than the storage shown in the admin center

The admin center figure includes version history, the recycle bins, and sometimes the Preservation Hold Library. The export contains current versions only. Compare against the audit's `SourceBytes` total, not the admin center figure. A large gap in file **counts**, however, means something was missed. Run the audit.

## The run seems stuck

Open `export-activity-*.log` (or the repair or audit equivalent). It always shows the item currently being processed.

- **A large file is downloading.** Check whether `<name>.partial` in the target folder is growing.
- **The partial file stays at a few KB.** The download is hanging inside `Get-PnPFile`. Stop the run, add the file's server-relative path to `SkipFileRef`, re-run, and fetch it later in the repair step or by hand.
- **Slow "Checking" entries across many files.** Antivirus real-time scanning of the export folder can slow down file system checks considerably. If your security policy allows it, consider an exclusion for the export folder during the run.

## Errors for names with `#`, `%` or `[ ]`

The download tries several URL encodings and then the CSOM fallback. If every method fails, the file is listed in the error log. Download it by hand from the browser and place it at the `TargetLocalPath` shown in the audit CSV.

## A file always shows a size mismatch

- **Small Office or system files** may differ by a few bytes or KB. Files up to 1 MB are allowed a 4 KB difference (`SmallFileToleranceBytes`, `SmallFileToleranceMaxSizeBytes`).
- **Larger files:** run the repair with `-KeepPartial` and inspect the result. For a ZIP, run `Test-SPOZipArchive -Deep`. If the archive validates, you can accept the variance and document it.

## Files saved with different name truncation

If the export folder already contains files whose long names were shortened differently (for example by another tool), use `-ApproximateMatch`. A file in the same folder with the same first 60 characters, the same extension **and** a matching size is then treated as present. It is off by default, because it can hide real gaps.

## Access denied on some sites

The audit lists these under `audit-errors`. See the interactive section of [app-registration.md](app-registration.md).

## Duplicate local folders after a site was renamed

Local web folder names include the site title. Run export and audit without renaming sites in between. If a rename happened, move the old folder to the new name before auditing.

## Long path errors on Windows

Enable long path support (the `LongPathsEnabled` policy) and use PowerShell 7, or choose a short `ExportRoot` such as `D:\E` and a smaller `MaxPathPartLength`. Keep the same value for every later run.
