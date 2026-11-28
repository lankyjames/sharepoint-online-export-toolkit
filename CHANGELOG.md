# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and the project uses
[Semantic Versioning](https://semver.org/).

## [0.1.0] - 2026-11-27

### Added

- `SPOExport` module with shared path, size and logging logic for every tool.
- `Invoke-SPOExport`: resumable export of all document libraries, hidden ones included, from
  site collections and subsites; tenant-wide discovery; skip lists; `.partial` downloads with
  size verification; URL-variant and CSOM fallback; re-authentication and backoff; WhatIf plan log.
- `Invoke-SPOExportAudit`: read-only comparison with a fresh SharePoint inventory; repair-ready CSVs.
- `Invoke-SPOExportRepair`: download of missing files and size-mismatch repair from audit CSVs, preview by default,
  refuses targets outside the export root, never deletes a file before a verified replacement exists.
- `Test-SPOZipArchive` and `Invoke-SPOZipValidation`: .NET (with optional deep decompression) and 7-Zip checks.
- `Grant-SPOExportSiteAdmin` and `Revoke-SPOExportSiteAdmin`: temporary site collection admin grants
  with before-state manifest, `-Apply`, ShouldProcess and revocation.
- Certificate-based app-only and interactive authentication (`New-SPOConnectionSetting`); connections
  are refused for URLs that are not https SharePoint Online hosts.
- Export with `-RedownloadSizeMismatch` replaces an existing file only after the new download verifies.
- Site admin grants require an explicit scope (`-SiteUrl` or `-AllSites`).
- ZIP validation does not search PATH for 7-Zip.
- Configuration file support (`Import-SPOExportConfig`, `config/export.example.psd1`) and entry scripts.
- Pester tests with stubbed PnP cmdlets, PSScriptAnalyzer settings, and a CI workflow.
