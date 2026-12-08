# Stage 22: App Management Policy - Restrict App Sign-in Audiences

> ⚠️ **Important Warning:** This stage changes the tenant-wide default app management policy (a singleton). It applies to every app registration in the tenant and uses a Microsoft Graph **beta** endpoint. Use a sandbox or development tenant.

## Rationale

Every app registration has a `signInAudience`. It decides whose accounts can sign in to the app:

| `signInAudience` | Who can sign in | Can the policy block it? |
|------------------|-----------------|--------------------------|
| `AzureADMyOrg` | Accounts in your tenant only (single tenant) | No. This is the safe default used by the workshop modules. |
| `AzureADMultipleOrgs` | Accounts in any Microsoft Entra tenant (multitenant) | Yes: `azureAdMultipleOrgs`, portal toggle **Block multitenant applications** |
| `AzureADandPersonalMicrosoftAccount` | Any Entra tenant and personal Microsoft accounts (Outlook.com, Xbox, Skype) | Yes: `personalMicrosoftAccount`, portal toggle **Block consumer account applications** |
| `PersonalMicrosoftAccount` | Personal Microsoft accounts only | Yes: `personalMicrosoftAccount` |

An app that accepts personal Microsoft accounts lets any consumer account outside your organization get tokens for it. A multitenant app that doesn't restrict its tenants lets any tenant do the same, including one an attacker controls. Most line-of-business apps need neither.

[Stage 7](../stage-07/README.md) stopped regular users from creating app registrations. This stage adds a rule that applies to the people and pipelines who still can: app owners, Application Administrators, and your Terraform Service Principal. Microsoft Entra **app management policies** (Entra ID → Enterprise apps → Application policies) control how apps can be configured. The `audiences` restriction blocks:
- creating an app with a blocked `signInAudience`,
- changing ("promoting") an existing app to a blocked `signInAudience`.

> ℹ️ **What it doesn't do:** App management policies don't block sign-in or token issuance for apps that already exist. An existing app that accepts personal accounts keeps working. The policy only blocks create or update operations that break the rule. To find existing apps, see [Find existing apps](#find-existing-apps-that-already-accept-personal-accounts).

This stage blocks personal Microsoft account apps. The multitenant block is wired into the module but stays **off**. See [Optional: block multitenant applications](#optional-block-multitenant-applications).

## ⏱️ Estimated Time: 15 minutes

## Goals
- Configure the tenant-wide default app management policy with Terraform and the `microsoft/msgraph` provider (beta endpoint).
- Block new app registrations, and audience changes, that allow personal Microsoft accounts.
- Understand the option to block multitenant apps and its effect on [Stage 18](../stage-18/README.md).
- Verify the restriction in the Microsoft Entra admin center with a negative test.

## Documentation & References
- [Configure restrictions on how applications can be configured](https://learn.microsoft.com/entra/identity/enterprise-apps/configure-app-management-policies)
- [Microsoft Entra application management policies API overview](https://learn.microsoft.com/graph/api/resources/applicationauthenticationmethodpolicy?view=graph-rest-beta)
- [tenantAppManagementPolicy resource type (beta)](https://learn.microsoft.com/graph/api/resources/tenantappmanagementpolicy?view=graph-rest-beta)
- [Update tenantAppManagementPolicy (beta)](https://learn.microsoft.com/graph/api/tenantappmanagementpolicy-update?view=graph-rest-beta)
- [audiencesConfiguration resource type (beta)](https://learn.microsoft.com/graph/api/resources/audiencesconfiguration?view=graph-rest-beta)
- [audienceRestriction resource type (beta)](https://learn.microsoft.com/graph/api/resources/audiencerestriction?view=graph-rest-beta)
- [Restrict multitenant Microsoft Entra apps](https://learn.microsoft.com/entra/identity/enterprise-apps/restrict-multitenant-apps)
- [Supported account types (signInAudience)](https://learn.microsoft.com/entra/identity-platform/supported-accounts-validation)

## Prerequisites
- Add the Application permission `Policy.ReadWrite.ApplicationConfiguration` to your workshop Service Principal manually in the Entra admin center (App registrations → your SP → API permissions → Add a permission → Grant admin consent), the same way as in Stage 0.
- Required provider `microsoft/msgraph`, also used in Stage 7 and Stage 19.
- No license needed. App management policies are free ([Workload ID FAQ](https://learn.microsoft.com/entra/workload-id/workload-identities-faqs#what-are-workload-id-premium-features,-and-which-are-free)).
- To view or edit the policy in the portal: Security Administrator **and** Cloud Application Administrator (or Application Administrator), or Global Administrator.

## Implementation & Code

### 1. Check the current policy first

The tenant default policy always exists and is **disabled** by default (`isEnabled: false`). The module sets `isEnabled = true`. If the policy already holds other restrictions (password or certificate rules), they become active too. The PATCH also sends a new `applicationRestrictions` object, so restrictions stored there can be removed.

Read the policy before you apply, with [Graph Explorer](https://developer.microsoft.com/graph/graph-explorer) or the Azure CLI:

```powershell
az rest --method GET --url "https://graph.microsoft.com/beta/policies/defaultAppManagementPolicy"
```

In a fresh workshop tenant you should see `"isEnabled": false` and empty restriction collections. If `applicationRestrictions.passwordCredentials` or `keyCredentials` aren't empty, someone already uses app management policies in this tenant. Copy those restrictions into the module body or skip this stage.

### 2. Add the module to `main.tf`

We use the local module `./modules/app_management_policy`. It sends one Microsoft Graph `PATCH` to `beta/policies/defaultAppManagementPolicy` with `msgraph_resource_action`, the same pattern as the Stage 7 `tenant_security` and Stage 19 `auth_methods_tap` modules. It uses `api_version = "beta"` because the `audiences` restriction doesn't exist in Graph v1.0.

```hcl
#########################################################################
# Stage 22: App Management Policy - Restrict app sign-in audiences
#########################################################################
module "Tenant_AppManagementPolicy" {
  source                            = "./modules/app_management_policy"
  block_personal_account_apps_state = "enabled"
  # Decide later: "enabled" blocks new multitenant apps (Stage 18 can't be re-created)
  block_multitenant_apps_state = "disabled"
}
```

The module sends this body:

```json
{
  "displayName": "TF.Workshop.DefaultAppManagementPolicy",
  "isEnabled": true,
  "applicationRestrictions": {
    "audiences": {
      "personalMicrosoftAccount": { "state": "enabled",  "restrictForAppsCreatedAfterDateTime": "2019-01-01T00:00:00Z" },
      "azureAdMultipleOrgs":      { "state": "disabled", "restrictForAppsCreatedAfterDateTime": "2019-01-01T00:00:00Z" }
    }
  }
}
```

| Variable | Default | Meaning |
|----------|---------|---------|
| `block_personal_account_apps_state` | `enabled` | `enabled` = enforced, `audit` = evaluated but not enforced, `disabled` = off |
| `block_multitenant_apps_state` | `disabled` | Same values. See the optional section below. |
| `restrict_for_apps_created_after` | `2019-01-01T00:00:00Z` | The restriction covers apps created after this date. A date in the past also covers updates to existing apps. |

> `audiences` is only available under `applicationRestrictions` (apps registered in your tenant). It doesn't exist under `servicePrincipalRestrictions`.

Then run:

```bash
terraform init -upgrade
terraform plan
terraform apply
```

The plan should show one `msgraph_resource_action.default_app_management_policy` to be created (the PATCH action). No app registration or Service Principal is created in this stage.

### Optional: block multitenant applications

Set `block_multitenant_apps_state = "enabled"` to also block new multitenant apps. Before you do, check the effect on the workshop:

- [Stage 18](../stage-18/README.md) (`modules/multitenant_workload_identity`) creates an app with `sign_in_audience = "AzureADMultipleOrgs"`. The existing app keeps working. If you destroy and re-create it, or a new participant runs Stage 18 in the same tenant, `terraform apply` fails.
- Try `audit` first. The restriction is evaluated, but nothing is blocked.
- Exceptions: an app exception doesn't help here, because the app doesn't exist yet when Terraform creates it. Exempt the **caller** instead, for example your Terraform Service Principal. Caller exemptions use custom security attributes (`excludeActors`) and need the Attribute Definition Administrator and Attribute Assignment Administrator roles. See [Grant an exception to a user or service](https://learn.microsoft.com/entra/identity/enterprise-apps/configure-app-management-policies#grant-an-exception-to-a-user-or-service).
- Alternative: Microsoft 365 admin center → Settings → Org settings → Security and Privacy → Baseline Security Mode → **New apps require assignment of the tenants allowed to access them**. Multitenant apps stay allowed, but each one must list the tenants it accepts ([Restrict multitenant Microsoft Entra apps](https://learn.microsoft.com/entra/identity/enterprise-apps/restrict-multitenant-apps)).

## Verification Steps

### 1. Check the policy

1. Sign in to the [Microsoft Entra admin center](https://entra.microsoft.com).
2. Go to Entra ID → Enterprise apps → Application policies.
3. **Block consumer account applications** shows On. **Block multitenant applications** shows Off (unless you enabled it).
4. Or with Graph:
   ```powershell
   az rest --method GET --url "https://graph.microsoft.com/beta/policies/defaultAppManagementPolicy" --query "{isEnabled:isEnabled, audiences:applicationRestrictions.audiences}"
   ```
   Expect `isEnabled: true` and `personalMicrosoftAccount.state: enabled`.

### 2. Negative test: a new personal-account app is blocked

1. Entra ID → App registrations → New registration.
2. Name: `TF.Workshop.Stage22.ShouldFail`.
3. Supported account types: **Accounts in any organizational directory and personal Microsoft accounts**.
4. Select Register. The registration is rejected with a message that the app management policy doesn't allow this audience.
5. Repeat with **Accounts in this organizational directory only**. The registration succeeds. Delete this test app afterwards.

### 3. Negative test: promoting an existing app is blocked (optional)

1. Open a single-tenant test app (for example the one from the previous step, before you delete it) → Authentication → Supported account types.
2. Switch to personal Microsoft accounts and save. The update is rejected.

> Changing an existing app to personal accounts can also fail for other reasons, such as the access token version (`requestedAccessTokenVersion` must be `2`) or the [validation differences](https://learn.microsoft.com/entra/identity-platform/supported-accounts-validation). The test only counts if the error message names the app management policy.

Run the negative tests for both personal-account options: **Personal Microsoft accounts only** (`PersonalMicrosoftAccount`) and **Accounts in any organizational directory and personal Microsoft accounts** (`AzureADandPersonalMicrosoftAccount`).

### 4. Existing apps keep working

Open an OIDC debugger link from an earlier stage, for example `terraform output -raw app_role_pim_oidc_debugger_link` (Stage 21), and sign in. Sign-in still works. The policy doesn't affect token issuance for existing apps.

### Find existing apps that already accept personal accounts

The policy doesn't fix apps that already exist. List them:

```powershell
az rest --method GET --url "https://graph.microsoft.com/v1.0/applications?`$filter=signInAudience eq 'AzureADandPersonalMicrosoftAccount' or signInAudience eq 'PersonalMicrosoftAccount'&`$select=displayName,appId,signInAudience"
```

Review each app and change it to single tenant where you can.

## Cleanup / Revert

This is a singleton policy. `terraform destroy` removes the action from state, but **the policy stays enforced** in the tenant. To revert:

1. Set `block_personal_account_apps_state = "disabled"` (and `block_multitenant_apps_state = "disabled"`), then run `terraform apply`.
2. Then remove the module block or run `terraform destroy`.

## Troubleshooting

`terraform apply returns 403 Forbidden.`
Add the `Policy.ReadWrite.ApplicationConfiguration` Application permission to the workshop Service Principal and grant admin consent.

`The portal shows "The restriction have been modified outside of this interface. To prevent data loss, editing is disabled until restrictions are synchronized."`
The policy was changed through Graph in a way the portal doesn't expect. Manage it with Terraform only, or follow [Fix your policy state for use in the Microsoft Entra admin center](https://learn.microsoft.com/entra/identity/enterprise-apps/configure-app-management-policies#fix-your-policy-state-for-use-in-the-microsoft-entra-admin-center).

`Stage 18 terraform apply fails after this stage.`
You enabled `block_multitenant_apps_state`. Set it to `disabled` or `audit`, or add the Terraform Service Principal as an excluded caller.

`Other app restrictions (password or certificate rules) disappeared or became active.`
The PATCH sets `isEnabled = true` and replaces `applicationRestrictions`. Copy the restrictions you need into the module body (see step 1 of Implementation).

`The new registration with personal accounts still succeeds.`
Wait a few minutes and try again. Check with the GET in Verification step 1 that `isEnabled` is `true` and the state is `enabled` (not `audit`).

---

## Stage Completion Checklist
- [ ] I understand the four `signInAudience` values and which ones the policy can block.
- [ ] I know the policy blocks app configuration (create or update), not sign-in for existing apps.
- [ ] I have added `Policy.ReadWrite.ApplicationConfiguration` to my Service Principal and granted admin consent.
- [ ] I have checked the current default app management policy before applying.
- [ ] I have added the `Tenant_AppManagementPolicy` module to my `main.tf` and run `terraform apply`.
- [ ] Registering an app with personal Microsoft accounts was blocked.
- [ ] I understand the option to block multitenant apps and its effect on Stage 18.
- [ ] I know how to revert the policy (set `disabled` and apply).
- [ ] I am ready to proceed to the next stage.

> **Tip:** Please mark all boxes above prior to closing out the issue!

> **Report Issues:** Did you encounter a bug or hold a question? [Report your issue here](https://github.com/mjendza/workshop-entra-as-code-interactive/issues).

---
**Navigation:** [← Previous: Stage 21](../stage-21/README.md) | [Next → Stage 23: Resource Policy - App Deletion](../stage-23/README.md)
