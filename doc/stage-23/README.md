# Stage 23: Resource Policy - Require a Deprecation Tag Before App Deletion (Preview)

> ⚠️ **Important Warning:** This stage adds a tenant-wide Microsoft Entra **resource policy** (preview, Microsoft Graph **beta**). Once you switch it to `enforce`, nobody can delete an app registration that lacks the `deprecated` tag. That includes `terraform destroy` of the apps from earlier stages. Use a sandbox or development tenant and read [Cleanup / Revert](#cleanup--revert) before you enforce.

## Rationale

Deleting an app registration is easy and the damage is immediate: every sign-in, token and API call for that app stops. The app goes to the recycle bin for 30 days, but the outage has already happened. Many organizations want a deliberate "retire first, delete later" step:

1. The owner marks the app as retired, here with the tag `deprecated`.
2. Monitoring, owners and consumers get time to react.
3. Only then can someone delete the app.

[Stage 22](../stage-22/README.md) used an **app management policy**, which offers a fixed set of rules (audiences, credentials). Microsoft Entra **resource policy** (Tenant governance) is different: you write your own rule in [Rego](https://www.openpolicyagent.org/docs/policy-language), and the service checks matching Microsoft Graph requests **before** the write happens. If an enforced policy reports a violation, Graph rejects the request, whoever the caller is: a Global Administrator in the portal, a PowerShell script or the Terraform Service Principal.

Resource policy separates two objects:

| Object | What it is | In this stage |
|--------|-----------|---------------|
| **Definition** | Versioned Rego: which requests it targets (`selector`) and when they're noncompliant (`deny`). Creating it enforces nothing. | `tfWorkshopAppDeleteRequiresTag` version `1.0.0`, targets `microsoft.graph.application` + `delete` |
| **Assignment** | Puts one definition version to work: scope, `isEnabled`, `enforcementMode`, parameter values | `tfWorkshopAppDeleteRequiresTagTenant`, scope `/`, `required_tag = "deprecated"` |

### Why the policy needs a privileged-read app

A `DELETE /applications/{id}` request has **no body**, so the policy input doesn't contain the app's tags. The policy reads them itself with `fetchAsPolicy()`:

```http
GET /v1.0/applications/{id}?$select=id,tags
```

`fetchAsPolicy()` doesn't use the caller's permissions. It uses one tenant-wide **privileged-read app** that you own. The app has a federated identity credential that trusts the resource policy service, so it needs no secret, and it holds the `Application.Read.All` application permission. Terraform creates the app in this stage.

### Decision logic

| Request | Result |
|---------|--------|
| `DELETE /applications/{id}`, the app has the tag `deprecated` (any case) | compliant |
| `DELETE /applications/{id}`, the tag is missing | **deny**: "Add the tag 'deprecated' to the application ... before you delete it." |
| The tag read fails (no privileged-read app, consent missing, throttling) | **deny** (fail closed) |
| `DELETE /applications/{id}/owners/{id}/$ref` (remove an owner) | expected: not applicable (confirm with the normalized input in step 4) |
| Create or update an app, delete a service principal | not targeted |

## ⏱️ Estimated Time: 30 minutes

## Goals
- Understand resource policy definitions, assignments, versions and enforcement modes.
- Write a custom Rego policy that uses parameters and `fetchAsPolicy()`.
- Deploy the privileged-read app, the definition and the assignment with Terraform and the `microsoft/msgraph` provider (beta).
- Test the policy with `evaluatePolicy` before you enforce it, then prove it blocks a real delete.

## Documentation & References
- [Microsoft Entra resource policy concepts (preview)](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-concepts)
- [Author resource policies with Rego](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-rego)
- [Resource policy parameters](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-parameters)
- [Supported resources and actions](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-supported-resources)
- [Configure a privileged-read app](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-privileged-read-app)
- [How resource policy evaluation works](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-evaluation)
- [Test and troubleshoot a resource policy](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-test-troubleshoot)
- [Service limits](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-service-limits)
- [Licensing](https://learn.microsoft.com/entra/id-governance/tenant-governance/licensing#resource-policy-preview)
- Graph (beta): [Upsert resourcePolicyDefinition](https://learn.microsoft.com/graph/api/resourcepolicydefinition-upsert?view=graph-rest-beta), [Upsert resourcePolicyAssignment](https://learn.microsoft.com/graph/api/resourcepolicyassignment-upsert?view=graph-rest-beta)

## Prerequisites
- **License:** a Microsoft Entra ID Governance service plan (Microsoft Entra ID Governance, Microsoft Entra Suite or Microsoft 365 E7). Entra ID P1 or P2 alone isn't enough to create definitions or assignments during the preview.
- Add these **Application** permissions to your workshop Service Principal and grant admin consent, the same way as in Stage 0:
  - `ResourcePolicyDefinition.ReadWrite.All`
  - `ResourcePolicyAssignment.ReadWrite.All`
  - `ResourcePolicyConfiguration.ReadWrite.All`
  - `Application.ReadWrite.All`, already granted in [Stage 0](../stage-00/README.md)
- A user with **Privileged Role Administrator** (or Global Administrator) to grant admin consent for the privileged-read app.
- For testing: a user with **Resource Policy Administrator** (or Resource Policy Evaluator) and the `Microsoft.Graph.Authentication` PowerShell module.
- Required providers `microsoft/msgraph` `~> 0.6.0` (the `headers` and `when` arguments) and `hashicorp/azuread`.

## Implementation & Code

### 1. Look at the Rego policy

The policy is in [`workforce/modules/resource_policy_app_delete/policy.rego.tftpl`](../../workforce/modules/resource_policy_app_delete/policy.rego.tftpl). Terraform renders the name and version into it, so the package, the `params` import and the assignment always use the same version.

```rego
package graph.tfWorkshopAppDeleteRequiresTag["1.0.0"]

import data.graph.tfWorkshopAppDeleteRequiresTag["1.0.0"].params as params

__metadata__ := {
    "title": "Require a deprecation tag before an app registration is deleted",
    "category": "workloadIdentity",
    "selector": {
        "resourceName": "microsoft.graph.application",
        "operations": ["delete"],
        "includeDerivedTypes": false
    },
    "paramsSchema": {
        "properties": {
            "required_tag": { "type": "string", "default": "deprecated" }
        }
    }
}

app_response := fetchAsPolicy({"relativePathUri": app_read_path})   # GET /v1.0/applications/{id}?$select=id,tags

has_required_tag if {
    app_response.code == 200
    some tag in object.get(app_response.data, "tags", [])
    lower(trim_space(tag)) == lower(trim_space(params.required_tag))
}

default deny := {"result": true, "reasons": ["Deletion blocked: ... couldn't read the application's tags ..."]}
deny := {"result": false, "reasons": []} if { has_required_tag }
deny := {"result": true, "reasons": ["Add the tag 'deprecated' ..."]} if { app_response.code == 200; not has_required_tag }
```

Points worth noticing:
- `operations: ["delete"]` targets deletion only. Create and update aren't affected.
- `includeDerivedTypes: false` leaves out types derived from `application`, such as the agent identity blueprints from [Stage 8](../stage-08/README.md).
- An `applicable` rule skips requests whose last URI segment isn't the application itself, such as owner removal (`.../owners/{id}/$ref`).
- The policy **fails closed**: `deny` defaults to true, and only a successful read that finds the tag makes the request compliant.
- The policy is written to handle delete by object ID, `applications(appId='...')` and `applications(uniqueName='...')`. Only the object-ID form is covered by the test script, so check the other forms yourself if you use them.

### 2. Add the module to `main.tf`

The local module `./modules/resource_policy_app_delete` creates, in this order:
1. the privileged-read app `TF.Workshop.ResourcePolicy.PrivilegedRead` (single tenant, `Application.Read.All`) and its Service Principal,
2. a federated identity credential whose subject comes from `getFederatedIdentityCredentialSubject`,
3. `PATCH beta/admin/resourcePolicy/configuration` with `privilegedReadSetting.appId`,
4. `PATCH beta/admin/resourcePolicy/definitions/tfWorkshopAppDeleteRequiresTag` with `Prefer: create-if-missing` (upsert),
5. `PATCH beta/admin/resourcePolicy/assignments/tfWorkshopAppDeleteRequiresTagTenant` with `Prefer: create-if-missing`.

```hcl
#########################################################################
# Stage 23: Resource Policy - Require a deprecation tag before app deletion
#########################################################################
module "Tenant_ResourcePolicy_AppDelete" {
  source       = "./modules/resource_policy_app_delete"
  required_tag = "deprecated"
  # Start report-only. Switch to "enforce" in step 5 after the tests pass.
  enforcement_mode = "doNotEnforce"
}

output "resource_policy_app_delete_policy_source" {
  value = module.Tenant_ResourcePolicy_AppDelete.policy_source
}
```

| Variable | Default | Meaning |
|----------|---------|---------|
| `required_tag` | `deprecated` | Tag the app must carry before it can be deleted (case-insensitive) |
| `enforcement_mode` | `doNotEnforce` | `doNotEnforce` = evaluate and log only, `enforce` = block |
| `assignment_enabled` | `true` | `false` = the assignment isn't evaluated at all |
| `policy_version` | `1.0.0` | Bump it whenever you change the Rego |
| `grant_admin_consent` | `false` | `true` = Terraform grants `Application.Read.All` to the privileged-read app. Your SP then needs `AppRoleAssignment.ReadWrite.All`. |

Then run:

```bash
terraform init -upgrade
terraform plan
terraform apply
```

### 3. Grant admin consent for the privileged-read app

Skip this step if you set `grant_admin_consent = true`.

1. Entra ID → App registrations → All applications → `TF.Workshop.ResourcePolicy.PrivilegedRead` → API permissions.
2. Confirm the only permission is Microsoft Graph `Application.Read.All` of type **Application**.
3. Select **Grant admin consent for &lt;tenant&gt;**. The status shows **Granted**.

Don't add write permissions to this app. Every policy in the tenant that uses `fetchAsPolicy()` reads through it.

### 4. Test with `evaluatePolicy` (still report-only)

The script sends the rendered Rego to `evaluatePolicy` with **simulated** read responses. It doesn't delete anything:

```powershell
cd workforce
terraform output -raw resource_policy_app_delete_policy_source > $env:TEMP\stage23.rego
../scripts/stage-23/Test-AppDeletePolicy.ps1 -TenantId <tenant-id> -PolicySourceFile $env:TEMP\stage23.rego
```

Expected output:

```text
[PASS] tagged app: effect=compliant isBlocked=False (expected compliant)
[PASS] untagged app: effect=deny isBlocked=True (expected deny)
[PASS] tag read fails (403): effect=deny isBlocked=True (expected deny)
```

The script also prints the full result of the first case. Check the normalized request input: `uriSegments` should end with an entry of type `microsoft.graph.application` that has `keys.id`. If the shape differs, adjust the Rego, bump `policy_version` and apply again.

Then check what the **assigned** policy says about a real app. In Graph Explorer (beta, delegated `ResourcePolicyEvaluation.Read.All`):

```http
POST https://graph.microsoft.com/beta/admin/resourcePolicy/evaluateAssignedPolicies
Content-Type: application/json

{
  "resourceUri": "/v1.0/applications/<object-id-of-a-workshop-app>",
  "httpMethod": "delete",
  "scope": "/",
  "isResultDetailed": true,
  "includeNormalizedRequestInput": true
}
```

This does a **real** read through the privileged-read app. Expect `appliedPoliciesEffects: "deny"` with the "Add the tag 'deprecated'" reason and `isBlocked: false` (report-only). If the reason says the policy couldn't read the tags, the consent or the federated credential isn't right yet.

### 5. Enforce

```hcl
  enforcement_mode = "enforce"
```

Run `terraform apply`, then wait **up to 10 minutes**. Assignment changes take that long to reach request-time evaluation.

## Verification Steps

### 1. Check the definition and the assignment
1. Microsoft Entra admin center → **Tenant governance** → resource policy **Definitions** → **Custom** tab: `tfWorkshopAppDeleteRequiresTag`, version `1.0.0`, resource `microsoft.graph.application`.
2. **Assignments**: `tfWorkshopAppDeleteRequiresTagTenant`, enabled, enforcement **Enforce**, parameter `required_tag = deprecated`.

### 2. Negative test: delete an untagged app
1. Entra ID → App registrations → New registration → `TF.Workshop.Stage23.DeleteMe` (single tenant) → Register.
2. Select **Delete**. The deletion is rejected with the policy reason "Add the tag 'deprecated' to the application ...".
3. The same delete from PowerShell is rejected too:
   ```powershell
   az ad app delete --id <client-id-of-TF.Workshop.Stage23.DeleteMe>
   ```

### 3. Positive test: tag, then delete
1. Open `TF.Workshop.Stage23.DeleteMe` → **Manifest**, add `"deprecated"` to `"tags": []` and save. You can also use the Azure CLI:
   ```powershell
   az ad app update --id <client-id> --set tags='["deprecated"]'
   ```
2. Delete the app again. The deletion succeeds.

### 4. Check the evaluation audit events (optional)
In Graph Explorer (beta, active **Reports Reader** role, delegated `AuditLog.Read.All`), list the events for the assignment. Adjust the time window:

```http
GET https://graph.microsoft.com/beta/auditLogs/resourcePolicy?$select=id,appId,evaluatedDateTime,policyDecision,policyDetails&$filter=policyDetails/any(c:c/assignmentUniqueName eq 'tfWorkshopAppDeleteRequiresTagTenant') and evaluatedDateTime ge 2026-12-08T00:00:00Z
```

The blocked delete shows `policyDecision: deny`. In report-only mode a violation shows `none`, so don't filter on `deny`. See [Analyze evaluation audit logs](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-logs).

## Cleanup / Revert

While the assignment is enforced, `terraform destroy` **fails** for every untagged app registration from earlier stages. Assignment changes take up to 10 minutes to propagate, so destroying the module and everything else in one run isn't enough. Revert in two phases:

1. Set `assignment_enabled = false` (or `enforcement_mode = "doNotEnforce"`) and run `terraform apply`.
2. Wait 10 minutes.
3. Remove the module block or run `terraform destroy`. Terraform deletes the assignment first, then the definition (both soft-deleted for 30 days), then the privileged-read app. If the read app's own deletion is blocked, the assignment change hasn't propagated yet: wait and run `terraform destroy` again.

Alternatively, tag the apps you want to delete with `deprecated`. That's what the policy is for.

> ℹ️ The tenant setting `privilegedReadSetting.appId` isn't cleared on destroy, because clearing it while a `fetchAsPolicy()` policy is live would block every app deletion. After the assignment is gone, you can clear it with `PATCH https://graph.microsoft.com/beta/admin/resourcePolicy/configuration` and the body `{"privilegedReadSetting": {"appId": null}}`.

## Troubleshooting

`terraform apply returns 403 Forbidden on admin/resourcePolicy/...`
Add the three `ResourcePolicy*.ReadWrite.All` Application permissions to the workshop Service Principal and grant admin consent. Also check the ID Governance license. P1 or P2 alone returns an error for creating definitions and assignments.

`The definition upsert fails after I changed the Rego.`
A changed policy needs a higher version. Bump `policy_version` (for example `1.1.0`, or `2.0.0` when the parameter schema changes). The assignment moves to the new version in the same apply.

`The configuration PATCH returns 412 Precondition Failed or asks for If-Match.`
The configuration already has an ETag. Read it (`GET beta/admin/resourcePolicy/configuration`) and set the app ID with an `If-Match` header in Graph Explorer, then run `terraform apply` again.

`Every delete is blocked with "couldn't read the application's tags".`
The read through the privileged-read app fails. Check admin consent for `Application.Read.All`, the federated credential (issuer `https://login.microsoftonline.com/<tenant-id>/v2.0`, audience `api://AzureADTokenExchange`, subject exactly as returned) and that `privilegedReadSetting.appId` is the app's client ID. See [Validate a live privileged read](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-privileged-read-app#validate-a-live-privileged-read).

`An untagged app was deleted anyway.`
Check that `enforcement_mode` is `enforce`, wait 10 minutes after the change, and check the normalized input from step 4: if `applicable` returned false, the URI shape differs from what the policy expects. Permanent deletion from **Deleted applications** (`/directory/deletedItems`) probably isn't evaluated as an `application` delete, so don't rely on this policy for it.

`terraform destroy of an earlier stage fails with the policy reason.`
That's the policy working. Follow [Cleanup / Revert](#cleanup--revert).

`Re-creating the definition or assignment after destroy fails because the name exists.`
The definition `tfWorkshopAppDeleteRequiresTag` and the assignment `tfWorkshopAppDeleteRequiresTagTenant` are soft-deleted for 30 days. Restore them (definition first), or permanently delete them (assignment first), then apply again.

---

## Stage Completion Checklist
- [ ] I understand the difference between a resource policy definition and an assignment.
- [ ] I know why a delete policy needs `fetchAsPolicy()` and a privileged-read app.
- [ ] I have added the `ResourcePolicy*` permissions to my Service Principal and granted admin consent.
- [ ] I have added the `Tenant_ResourcePolicy_AppDelete` module to my `main.tf` and run `terraform apply`.
- [ ] I have granted admin consent for the privileged-read app.
- [ ] `evaluatePolicy` returned compliant for a tagged app and deny for an untagged app and a failed read.
- [ ] After switching to `enforce`, deleting an untagged app was blocked and deleting a tagged app succeeded.
- [ ] I know the two-phase revert (disable, wait 10 minutes, destroy).
- [ ] I am ready to proceed to the next stage.

> **Tip:** Please mark all boxes above prior to closing out the issue!

> **Report Issues:** Did you encounter a bug or hold a question? [Report your issue here](https://github.com/mjendza/workshop-entra-as-code-interactive/issues).

---
**Navigation:** [← Previous: Stage 22](../stage-22/README.md) | [Next → Stage 24: TAP Test User + Playwright E2E](../stage-24/README.md)
