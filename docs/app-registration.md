# Authentication and permissions

PnP.PowerShell no longer provides a shared multi-tenant Entra ID app. Every tenant needs its own app registration, and its Application (client) ID goes in `Connection.ClientId`.

The toolkit supports two modes. Choose one per run.

## Option A: certificate-based app-only (recommended for exports)

The app reads SharePoint as itself, without a signed-in user. Advantages:

- No per-site access grants are needed. The app's permission applies to every site.
- No interactive prompts or expiring user sessions during exports that run for several days.
- Access ends cleanly when you delete the app or its certificate after the project.

Steps (check the current Microsoft and PnP documentation, because the portal changes over time):

1. Create a certificate. For example, PnP.PowerShell's `New-PnPAzureCertificate` creates a self-signed certificate. Keep the private key (PFX) protected. Never commit it.
2. Register an app in Entra ID (or use `Register-PnPEntraIDApp`, which can do steps 1 to 3).
3. Upload the public certificate (`.cer`) to the app.
4. Add **SharePoint** API application permissions (not Microsoft Graph):
   - `Sites.Read.All` is enough for export, audit and repair of an explicit `SiteUrl` list.
   - `Sites.FullControl.All` is needed for tenant-wide discovery through the admin site (`Get-PnPTenantSite`) and for the grant/revoke commands.
5. Grant admin consent.
6. Configure:

   ```powershell
   Connection = @{
       AuthMode              = 'Certificate'
       ClientId              = '<application id>'
       Tenant                = 'contoso.onmicrosoft.com'
       CertificateThumbprint = '<thumbprint in CurrentUser\My or LocalMachine\My>'
       # or CertificatePath = 'C:\secure\spoexport.pfx'  (the password is prompted at run time)
   }
   ```

If you only want to grant `Sites.Read.All`, list the sites explicitly in `Common.SiteUrl` (for example, export the site list once from the admin center) instead of relying on discovery.

## Option B: interactive (delegated)

The signed-in user's own permissions apply.

1. Register an app for interactive sign-in (for example with `Register-PnPEntraIDAppForInteractiveLogin`), with a public client redirect URI of `http://localhost`.
2. Add delegated SharePoint permissions as needed (for example `AllSites.Read`; `AllSites.FullControl` for admin-site discovery) and grant consent.
3. Configure `AuthMode = 'Interactive'` and `ClientId`.

The account must be able to read every site it exports. Being a SharePoint or Global Administrator **does not** give access to site content. Sites the account cannot read show up as errors in the audit log. In that case either:

- switch to app-only authentication (Option A), or
- grant temporary access with `Grant-SPOExportSiteAdmin` (high impact, see the README Safety section) and remove it afterwards with `Revoke-SPOExportSiteAdmin`.

## Secrets

- The repository never stores a secret. The configuration holds only IDs and a certificate thumbprint or path.
- A PFX password is passed as a `SecureString` (`-CertificatePassword`) or prompted for.
- `config/*.psd1` (except the example), certificates and logs are excluded in `.gitignore`.
- After the project, delete the app registration or remove its certificate and consent.

## Least-privilege alternative: Sites.Selected

If your organization does not allow tenant-wide `Sites.Read.All` or `Sites.FullControl.All`,
grant the app the SharePoint `Sites.Selected` application permission instead, then grant it
access to each site you will export (for example with `Grant-PnPAzureADAppSitePermission -Permissions Read`).
With `Sites.Selected` you cannot use tenant-wide discovery. List the sites explicitly in `Common.SiteUrl`.

## References

- SharePoint admin APIs authentication and authorization (Microsoft Learn): https://learn.microsoft.com/sharepoint/dev/sp-add-ins/sharepoint-admin-apis-authentication-and-authorization
- Granting access via Microsoft Entra ID app-only (Microsoft Learn): https://learn.microsoft.com/sharepoint/dev/solution-guidance/security-apponly-azuread
- PnP PowerShell documentation: https://pnp.github.io/powershell/

Verify permissions against current Microsoft documentation before deployment. Permission models change.
