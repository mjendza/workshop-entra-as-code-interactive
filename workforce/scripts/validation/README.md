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
| `WORKFORCE_SP_CLIENT_ID` / `WORKFORCE_SP_CLIENT_SECRET` | Optional. Sign in app-only with this client (it needs `Application.Read.All` or higher). |

Microsoft Graph sign-in order: the client credentials when both are set, then an existing
`Connect-MgGraph` session for the tenant, then an interactive sign-in with `Application.Read.All`.
The tests skip with a warning when `WORKFORCE_SP_OBJECT_ID` or the
`Microsoft.Graph.Authentication` module is missing.

### Credentials from 1Password

Any value can be a [1Password secret reference](https://developer.1password.com/docs/cli/secret-references/)
(`op://<vault>/<item>/<field>`). The tests resolve it with `op read`, so `.env` holds no secrets
and the client secret is never written to the environment.

1. Install the [1Password CLI](https://developer.1password.com/docs/cli/get-started/)
   (`winget install AgileBits.1Password.CLI`) and turn on the desktop app integration
   (1Password → Settings → Developer → Integrate with 1Password CLI), or run `op signin`.
2. Store the Terraform SP in 1Password, for example an *API Credential* item `Entra Terraform SP`
   in vault `Workshop` with the fields `username` (client id), `credential` (client secret),
   `tenant_id` and `object_id`.
3. Reference the fields in `.env` (see `.env.example`). Check a reference with
   `op read "op://Workshop/Entra Terraform SP/object_id"`.

Set `OP_ACCOUNT` when you have more than one 1Password account.

## Running

```powershell
# All stages
Invoke-Pester ./tests/validation/workforce -Output Detailed

# One stage
Invoke-Pester ./tests/validation/workforce -TagFilter Stage-22 -Output Detailed
```
