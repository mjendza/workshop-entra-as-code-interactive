# Workforce validation (Pester) tests

`Workforce.SP-Permissions.Tests.ps1` checks, per workshop stage, that the Terraform Service
Principal (the identity in `workforce/provider.tf`) has every Microsoft Graph **application**
permission that stage needs, with admin consent. A missing permission fails only its stage.
For example, Stage 22 fails until `Policy.ReadWrite.ApplicationConfiguration` is granted.

The stage-to-permission map is in [`StagePermissions.psd1`](StagePermissions.psd1). It follows the
Prerequisites section of each `doc/stage-XX/README.md`.

## Configuration

Copy `.env.example` to `.env` in this folder (gitignored) and set `WORKFORCE_SP_OBJECT_ID`.
`tests/peaster/.env` is read as a fallback. Variables already set in the shell take precedence.

| Variable | Purpose |
|----------|---------|
| `WORKFORCE_SP_OBJECT_ID` | Required. Object ID of the SP (Enterprise applications), not the App registration Object ID. |
| `ARM_TENANT_ID` | Tenant to sign in to. |
| `WORKFORCE_SP_CLIENT_ID` / `WORKFORCE_SP_CLIENT_SECRET` | Optional. Sign in app-only with this client. |

Microsoft Graph sign-in order: an existing `Connect-MgGraph` session for the tenant, then the
optional client secret, then an interactive sign-in with `Application.Read.All`.
The tests skip with a warning when `WORKFORCE_SP_OBJECT_ID` or the
`Microsoft.Graph.Authentication` module is missing.

## Running

```powershell
# All stages
Invoke-Pester ./tests/validation/workforce -Output Detailed

# One stage
Invoke-Pester ./tests/validation/workforce -TagFilter Stage-22 -Output Detailed
```
