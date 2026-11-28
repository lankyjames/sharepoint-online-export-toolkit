# Security policy

## Reporting a vulnerability

Please report security issues privately through GitHub's "Report a vulnerability" feature
(Security tab of this repository) rather than in a public issue. Include steps to reproduce
and the affected version. You can expect an initial response within a reasonable time; this
is a volunteer-maintained project.

## Scope and handling guidance

- The toolkit reads SharePoint Online content and writes a full local copy. Treat exports and
  logs as confidential data: encrypt the storage, restrict access, and delete them according
  to your retention requirements.
- Never commit configuration files, certificates, PFX passwords, or logs. `.gitignore` excludes
  them by default.
- `Grant-SPOExportSiteAdmin` grants full control on many sites. Use it only with approval,
  keep the manifest, and revoke the grants as soon as the export is verified.
- Prefer certificate-based app-only authentication with the least privilege that works, and
  remove the app registration after the project.
