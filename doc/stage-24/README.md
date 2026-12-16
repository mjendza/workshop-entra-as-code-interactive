# Stage 24: TAP Test User + Playwright E2E Sign-in (tests Stage 4)

## Rationale

So far every stage was checked by hand: open the debugger, sign in, look at the token. That doesn't
scale, and it can't run in a pipeline. A browser test can, but it needs a user that can sign in
**without a human**: no password to keep in a secret store, no MFA prompt on a phone.

A [Temporary Access Pass](../stage-19/README.md) (TAP) solves this. It's a time-limited passcode
that counts as a strong (multifactor) credential. A script issues a fresh TAP right before the test,
the test types it in, and the pass expires on its own.

This stage puts it together:

| Piece | What it does | Where |
|-------|--------------|-------|
| Test user + security group | A cloud-only user (no known password) that is a member of a group | Terraform, `./modules/tap_test_user` |
| TAP policy scope | The user must be in scope of the Stage 19 TAP policy (`all_users` or the new group) | Terraform, Stage 19 |
| User consent | The user's own delegated consent for the Stage 1 OidcDebugger SSO app, so sign-in works even if Stage 7 disabled user consent | Terraform, same module |
| TAP → config file | PowerShell checks the TAP policy scope, issues a TAP and writes `tests/playwright/.auth/workforce-tap.json` | [`scripts/stage-24/New-TapE2EConfig.ps1`](../../scripts/stage-24/New-TapE2EConfig.ps1) |
| Browser test | Playwright (Node.js) signs the user in to the Stage 1 app through https://tenant.factorlabs.pl/oidcdebugger and checks the **Stage 4** Conditional Access result | [`tests/playwright`](../../tests/playwright/README.md) |

The first test covers **Stage 4**: the Conditional Access policy that blocks the OidcDebugger SSO
app outside trusted IP ranges and countries.

## ⏱️ Estimated Time: 30 minutes

## Goals
- Create a test user and a security group with Terraform, and put the user in the group.
- Make sure the user is in scope of the Temporary Access Pass policy.
- Issue a TAP with PowerShell and hand it to a Node.js test through a config file.
- Run a Playwright test that signs the user in to the Stage 1 app and asserts the Stage 4 result.

## Documentation & References
- [Configure Temporary Access Pass](https://learn.microsoft.com/en-us/entra/identity/authentication/howto-authentication-temporary-access-pass)
- [Create a temporaryAccessPassAuthenticationMethod (Graph)](https://learn.microsoft.com/en-us/graph/api/authentication-post-temporaryaccesspassmethods)
- [Conditional Access: block access by location](https://learn.microsoft.com/en-us/entra/identity/conditional-access/policy-block-by-location)
- [Playwright](https://playwright.dev/docs/intro)
- Terraform: [`azuread_user`](https://registry.terraform.io/providers/hashicorp/azuread/latest/docs/resources/user), [`azuread_group_member`](https://registry.terraform.io/providers/hashicorp/azuread/latest/docs/resources/group_member), [`azuread_service_principal_delegated_permission_grant`](https://registry.terraform.io/providers/hashicorp/azuread/latest/docs/resources/service_principal_delegated_permission_grant)

## Prerequisites
- [Stage 1](../stage-01/README.md) applied **with** the SPA redirect URI `https://tenant.factorlabs.pl/oidcdebugger/debug` and the `oidc_debugger_client_id` output.
- [Stage 4](../stage-04/README.md) applied (Entra ID P1).
- [Stage 19](../stage-19/README.md) applied: the TAP policy is `enabled`.
- If the [Stage 23](../stage-23/README.md) resource policy is **enforced**, it blocks the group this stage creates (it has no user owners). Set it back to `doNotEnforce` (or `assignment_enabled = false`) and wait 10 minutes first.
- Add these **Application** permissions to your workshop Service Principal and grant admin consent, the same way as in Stage 0:
  - `User.ReadWrite.All` (create the user)
  - `Group.ReadWrite.All` (create the group, add the member)
  - `DelegatedPermissionGrant.ReadWrite.All` (the user's consent for the Stage 1 app)
  - `Domain.Read.All` (the tenant's initial domain for the UPN)
  - For the TAP script (it signs in as the same SP by default): `UserAuthenticationMethod.ReadWrite.All`, `Policy.Read.All` and `GroupMember.Read.All`
- For the TAP script: PowerShell 7 and the `Microsoft.Graph.Authentication` module. By default it uses the same credentials as Terraform and the [workforce validation tests](../../tests/validation/workforce/README.md) (`ARM_CLIENT_ID` / `ARM_CLIENT_SECRET` / `ARM_TENANT_ID`, `op://` references allowed). Without them, it signs you in interactively; your account then needs the **Authentication Administrator** role (or higher).
- Node.js 20 or later.

## Implementation & Code

### 1. Add the module to `stage-24.tf`

```hcl
module "TapE2E_User" {
  source        = "./modules/tap_test_user"
  business_name = "${var.deployment_unique_name}-TapE2E"
  # The user's own consent for the Stage 1 app, in case Stage 7 disabled user consent.
  consent_clients = {
    oidc_debugger = module.OidcDebugger_SSO.client_id
  }
}

output "tap_e2e_tenant_id" {
  value = module.TapE2E_User.tenant_id
}

output "tap_e2e_user_principal_name" {
  value = module.TapE2E_User.user_principal_name
}

output "tap_e2e_user_object_id" {
  value = module.TapE2E_User.user_object_id
}

output "tap_e2e_group_id" {
  value = module.TapE2E_User.group_id
}
```

The module creates:

| Object | Name |
|--------|------|
| Security group | `TF.Workshop.<name>-TapE2E.Group` |
| User | `TF.Workshop.<name>-TapE2E.User`, UPN `<name>-tape2e@<tenant>.onmicrosoft.com` |
| Group membership | the user in the group |
| Delegated permission grant | `openid profile email offline_access User.Read` on Microsoft Graph, for this user only (`consentType: Principal`), per client in `consent_clients` |

| Variable | Default | Meaning |
|----------|---------|---------|
| `upn_domain` | `""` | UPN domain. Empty = the tenant's initial `onmicrosoft.com` domain |
| `consent_clients` | `{}` | Static key → client ID. The keys are static so `for_each` can plan before the app exists |
| `consent_scopes` | `openid profile email offline_access User.Read` | Delegated Graph scopes in the grant |

> **No usable password.** `azuread_user` requires a password on create, so the module sets a random one (`"Tap!${uuid()}"`) that is never shared and is ignored after creation (`ignore_changes`). The user signs in with a TAP only.

### 2. Put the user in scope of the TAP policy

Stage 19 targets `all_users` by default, so the user is already in scope. To limit TAP to test users,
point the policy at the new group in `stage-19.tf`:

```hcl
module "Tenant_TapPolicy" {
  source                      = "./modules/auth_methods_tap"
  state                       = "enabled"
  default_lifetime_in_minutes = 60
  is_usable_once              = true
  include_target_group_id     = module.TapE2E_User.group_id
}
```

> ⚠️ The TAP policy is a tenant-wide singleton. Targeting the group removes TAP from everyone else.

Then run:

```bash
cd workforce
terraform init
terraform plan
terraform apply
```

### 3. Issue a TAP and write the test config (PowerShell)

```powershell
./scripts/stage-24/New-TapE2EConfig.ps1                               # Auto: Terraform SP if its credentials are found, else interactive
op run --env-file workforce/.env -- pwsh ./scripts/stage-24/New-TapE2EConfig.ps1   # credentials resolved by 1Password, like terraform
./scripts/stage-24/New-TapE2EConfig.ps1 -AuthMode Interactive         # delegated sign-in (Authentication Administrator)
./scripts/stage-24/New-TapE2EConfig.ps1 -AuthMode CertificateSp       # app-only with the Stage 16 certificate SP
```

How the script signs in to Microsoft Graph (`-AuthMode`):

| Mode | Identity | Credentials |
|------|----------|-------------|
| `Auto` (default) | `TerraformSp` when its credentials are found, otherwise `Interactive` | - |
| `TerraformSp` | The workshop Terraform SP, app-only | `ARM_CLIENT_ID` / `ARM_CLIENT_SECRET` / `ARM_TENANT_ID` (fallback `WORKFORCE_SP_CLIENT_ID` / `WORKFORCE_SP_CLIENT_SECRET`) from the environment, else from `workforce/.env`, `tests/validation/workforce/.env`, `tests/peaster/.env`. `op://` values are read with `op read`, the same way as the validation tests |
| `CertificateSp` | The Stage 16 certificate SP, app-only | `cert/cert.pfx` + `terraform output sp_with_certificate_client_id` |
| `Interactive` | You, delegated | Browser / WAM sign-in. Reuses an existing `Connect-MgGraph` session for the tenant |

The two SP modes open a **dedicated, process-scoped** Graph session (`Connect-MgGraph -ContextScope Process`) and disconnect it at the end, so your own `Connect-MgGraph` session and token cache aren't touched. The script fails if `ARM_TENANT_ID` isn't the Stage 24 tenant.

The script:
1. reads `tap_e2e_*` and `oidc_debugger_client_id` from `terraform output` (each value can be passed as a parameter instead),
2. checks the TAP policy is `enabled`, the user is a member of the Stage 24 group, the user is in `includeTargets` (`all_users` or a group the user is a member of) and isn't excluded. It **fails** otherwise,
3. deletes the user's existing TAP and creates a new one (lifetime and one-time use come from the policy; `-LifetimeInMinutes` overrides the lifetime),
4. writes `tests/playwright/.auth/workforce-tap.json`.

> 🔐 The config file holds a live credential. `tests/playwright/.gitignore` excludes `.auth/`. Don't commit or share it.

### 4. Run the Stage 4 browser test (Node.js)

```bash
cd tests/playwright
npm install
npx playwright install chromium
npm run test:stage-04            # or: npm run e2e:stage-04  (runs the TAP script first)
```

The test:
1. builds the debugger link `https://tenant.factorlabs.pl/oidcdebugger?data=<base64>` from the config (the same format as the `oidc_debugger_link` output) and checks the form is pre-filled with the Stage 1 app,
2. adds `prompt=login` and `login_hint=<upn>`, then selects **Authorize**,
3. signs in on `login.microsoftonline.com` with the UPN and the TAP (and answers "Stay signed in?" with No),
4. asserts the Stage 4 result, set with `STAGE04_EXPECT`:

| `STAGE04_EXPECT` | When | Assertion |
|------------------|------|-----------|
| `allowed` (default) | the runner's IP is in `trusted_locations_ip_ranges`, or it's in DE/US | the debugger redeems the code; the ID token has `aud` = Stage 1 client ID, `tid`, `oid` and `preferred_username` of the test user; the debugger's checks table has no `FAIL` |
| `blocked` | the runner is outside the trusted locations | Entra stops the sign-in with `AADSTS53003` |

```bash
npm run test:stage-04:blocked    # STAGE04_EXPECT=blocked
```

> **One TAP, one run.** With `is_usable_once = true` the pass is consumed on submit, even when Conditional Access then blocks. The test marks the pass as used in the config file. The next run skips with "Run: npm run tap" until you issue a new one.

### 5. Optional: the Stage 21 app role PIM test

With [Stage 21](../stage-21/README.md) applied, the same TAP user can test app role PIM end to end:

1. Make the test user eligible: `eligible_member_object_ids = [module.TapE2E_User.user_object_id]` in module `AppRolePim` (gives the standing `reader` role), and add `app_role_pim = module.AppRolePim.client_id` to `consent_clients` of module `TapE2E_User`. Apply.
2. In PIM, create the eligible `admin` assignment for the Eligible group (Stage 21 step 3). Don't require approval.
3. `npm run e2e:stage-21` (the TAP script adds the AppRolePim app to the config when `app_role_pim_client_id` exists).

In one browser session (one TAP), the test checks the ID token has `reader` but not `admin`, finds `admin` under PIM → App Roles (Preview) → My roles → Eligible assignments in the Entra admin center, activates it with a reason, waits for **Activated**, then gets a new token through SSO and checks it has `reader` and `admin`. The role stays active until its end time: the next run fails on "already in the token" until you deactivate it (at least 5 minutes after activation) or it expires.

## Verification Steps
1. Entra ID → Groups → `TF.Workshop.<name>-TapE2E.Group` → Members: the test user is listed.
2. Entra ID → Users → the test user → Authentication methods: a Temporary Access Pass after step 3.
3. Enterprise applications → `TF.Workshop.<name>-OidcDebuggerSSO.Application` → Permissions → User consent: the test user with `openid profile email offline_access User.Read`.
4. `npm run test:stage-04` passes. `npx playwright show-report` shows the debugger link, the sign-in outcome and the ID token claims (never the token or the pass).
5. Entra ID → Sign-in logs → the test user: authentication method **Temporary Access Pass**, Conditional Access `TF.Workshop.<name>-EnableWorkshopForDEAndIP.Policy` **Not applied** (allowed) or **Failure** (blocked).

## Troubleshooting

`The user is not in scope of the TAP policy`
Set Stage 19 `include_target_group_id` to `module.TapE2E_User.group_id` or `all_users` and apply.

`TAP creation was denied (403)`
The SP (Terraform or certificate) needs `UserAuthenticationMethod.ReadWrite.All` with admin consent. With `-AuthMode Interactive`, your account needs the Authentication Administrator role.

`WARNING: Sign in by Web Account Manager (WAM) is enabled by default on Windows`
Only shown for interactive sign-in: the account picker may open behind the terminal. Use the SP credentials (`Auto` / `TerraformSp`), or run `Set-MgGraphOption -DisableLoginByWAM $true` once.

`AADSTS50011` (redirect URI mismatch)
Add `spa_uri = ["https://tenant.factorlabs.pl/oidcdebugger/debug"]` to `module "OidcDebugger_SSO"` (Stage 1) and apply.

`AADSTS53003` while `STAGE04_EXPECT=allowed`
That's Stage 4 working: your runner is outside the trusted locations. Add its IP to `trusted_locations_ip_ranges` or run with `STAGE04_EXPECT=blocked`.

`AADSTS65001` or "Need admin approval"
The consent grant is missing. Keep `consent_clients` in the module, or grant admin consent for the Stage 1 app.

`Entra asked for a password instead of the Temporary Access Pass`
The TAP expired, was used, or the user is out of the policy scope. Run `npm run tap` again.

`Entra requires security info registration`
A registration campaign or a Conditional Access policy with "Register security information" targets the user. Exclude the Stage 24 group from it.

## Cleanup / Revert
- `terraform destroy -target module.TapE2E_User` removes the user (and its TAP), the group and the consent.
- If you scoped Stage 19 to the group, set `include_target_group_id` back to `all_users` first.
- Delete `tests/playwright/.auth/`.

---

## Stage Completion Checklist
- [ ] I have added the `User.ReadWrite.All`, `Group.ReadWrite.All`, `DelegatedPermissionGrant.ReadWrite.All` and `Domain.Read.All` permissions to my Service Principal.
- [ ] I have added the `TapE2E_User` module to `stage-24.tf` and run `terraform apply`.
- [ ] The test user is a member of the Stage 24 group and in scope of the TAP policy.
- [ ] I have generated a TAP and the config file with `New-TapE2EConfig.ps1`.
- [ ] `npm run test:stage-04` signed the user in to the Stage 1 app (or proved the Stage 4 block).
- [ ] I know a one-time TAP is consumed by every run.
- [ ] I am ready to proceed to the next stage.

> **Tip:** Please mark all boxes above prior to closing out the issue!

> **Report Issues:** Did you encounter a bug or hold a question? [Report your issue here](https://github.com/mjendza/workshop-entra-as-code-interactive/issues).

---
**Navigation:** [← Previous: Stage 23](../stage-23/README.md) | [Next → Stage Cleanup](../stage-cleanup/README.md)
