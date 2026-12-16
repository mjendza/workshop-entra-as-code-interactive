# Stage 23: Resource Policy - Require Two User Owners When a Tagged Group Is Created (Preview)

> ⚠️ **Important Warning:** This stage adds a tenant-wide Microsoft Entra **resource policy** (preview, Microsoft Graph **beta**). Once you switch it to `enforce`, nobody can create a group **tagged `compliant-100`** (in its description) unless the create request assigns at least **two user owners**. Untagged groups are not affected. That includes groups created by Terraform in earlier and later stages (for example [Stage 24](../stage-24/README.md)), in the portal, by Teams or by PowerShell. Use a sandbox or development tenant and read [Cleanup / Revert](#cleanup--revert) before you enforce.

> **Note:** This stage needs a **Microsoft Entra ID Governance** license (Microsoft Entra ID Governance, Microsoft Entra Suite or Microsoft 365 E7) in the tenant. Without it, every resource policy step fails with *"This feature requires your tenant to have a license that includes Microsoft Entra ID Governance"*.

## Rationale

Ownerless groups are a classic governance gap: nobody reviews the members, nobody answers access reviews, and when the only owner leaves, the group is orphaned. Many organizations require every new group to start with at least two accountable people:

1. The requester names two user owners when the group is created.
2. Service principals (automation) can be extra owners, but they don't count.
3. If one owner leaves, the group still has a responsible person.

[Stage 22](../stage-22/README.md) used an **app management policy**, which offers a fixed set of rules (audiences, credentials). Microsoft Entra **resource policy** (Tenant governance) is different: you write your own rule in [Rego](https://www.openpolicyagent.org/docs/policy-language), and the service checks matching Microsoft Graph requests **before** the write happens. If an enforced policy reports a violation, Graph rejects the request, whoever the caller is: a Global Administrator in the portal, a PowerShell script or the Terraform Service Principal.

Resource policy separates two objects:

| Object | What it is | In this stage |
|--------|-----------|---------------|
| **Definition** | Versioned Rego: which requests it targets (`selector`) and when they're noncompliant (`deny`). Creating it enforces nothing. | `tfWorkshopGroupCreateRequiresTwoOwners` version `2.0.0`, targets `microsoft.graph.group` + `create` |
| **Assignment** | Puts one definition version to work: scope, `isEnabled`, `enforcementMode`, parameter values | `tfWorkshopGroupCreateRequiresTwoOwnersTenant`, scope `/`, `min_user_owners = 2`, `required_tag = compliant-100` |

### Why the policy needs a privileged-read app

A `POST /groups` request lists its owners as URLs in `owners@odata.bind`:

```json
"owners@odata.bind": [
  "https://graph.microsoft.com/v1.0/users/11111111-1111-1111-1111-111111111111",
  "https://graph.microsoft.com/v1.0/servicePrincipals/33333333-3333-3333-3333-333333333333"
]
```

The URL alone doesn't prove the object is a user: `.../directoryObjects/{id}` can point to anything, and an ID can be made up. The policy follows the [Microsoft Learn sample "Retain at least two user owners for a group"](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-rego#example-retain-at-least-two-user-owners-for-a-group): it reads the referenced objects with `fetchAsPolicy()`, keeps only users and counts the distinct IDs. One collection read checks all owners at once (resource policy allows only two distinct read paths per evaluation):

```http
GET /v1.0/users?$filter=id in ('<owner-1>','<owner-2>')&$select=id
```

`fetchAsPolicy()` doesn't use the caller's permissions. It uses one tenant-wide **privileged-read app** that you own. The app has a federated identity credential that trusts the resource policy service, so it needs no secret, and it holds the `User.Read.All` application permission. Terraform creates the app in this stage.

### Decision logic

| Request | Result |
|---------|--------|
| `POST /groups` whose description does **not** contain the tag | compliant (out of scope, no read) |
| Tagged `POST /groups` with 2+ distinct `owners@odata.bind` that are existing **users** | compliant |
| Tagged `POST /groups` with fewer than 2 user owners (none, one, or extra owners are service principals) | **deny**: "Groups tagged 'compliant-100' need at least 2 user owners ..." |
| The owner read fails (no privileged-read app, consent missing, throttling) | **deny** (fail closed) |
| Update a group, add or remove owners later, delete a group | not targeted |

## ⏱️ Estimated Time: 30 minutes

## Goals
- Understand resource policy definitions, assignments, versions and enforcement modes.
- Write a custom Rego policy that uses parameters and `fetchAsPolicy()`.
- Deploy the privileged-read app, the definition and the assignment with Terraform and the `microsoft/msgraph` provider (beta).
- Test the policy with `evaluatePolicy` before you enforce it, then prove it blocks a real group creation.

## Documentation & References
- [Microsoft Entra resource policy concepts (preview)](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-concepts)
- [Author resource policies with Rego](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-rego) (the two-user-owners sample)
- [Resource policy parameters](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-parameters)
- [Supported resources and actions](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-supported-resources)
- [Configure a privileged-read app](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-privileged-read-app)
- [How resource policy evaluation works](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-evaluation)
- [Test and troubleshoot a resource policy](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-test-troubleshoot)
- [Service limits](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-service-limits)
- [Licensing](https://learn.microsoft.com/entra/id-governance/tenant-governance/licensing#resource-policy-preview)
- Graph: [Create group](https://learn.microsoft.com/graph/api/group-post-groups?view=graph-rest-1.0), (beta) [Upsert resourcePolicyDefinition](https://learn.microsoft.com/graph/api/resourcepolicydefinition-upsert?view=graph-rest-beta), [Upsert resourcePolicyAssignment](https://learn.microsoft.com/graph/api/resourcepolicyassignment-upsert?view=graph-rest-beta)

## Prerequisites
- **License:** a Microsoft Entra ID Governance service plan (Microsoft Entra ID Governance, Microsoft Entra Suite or Microsoft 365 E7). It's needed for every step of this stage: the privileged-read configuration, definitions, assignments and the `evaluatePolicy` test. Entra ID P1 or P2 alone isn't enough during the preview. Check it in the [Microsoft Entra admin center](https://entra.microsoft.com) → **Billing** → **Licenses** → **All products**.
- Add these **Application** permissions to your workshop Service Principal and grant admin consent, the same way as in Stage 0:
  - `ResourcePolicyDefinition.ReadWrite.All`
  - `ResourcePolicyAssignment.ReadWrite.All`
  - `ResourcePolicyConfiguration.ReadWrite.All`
  - `Application.ReadWrite.All`, already granted in [Stage 0](../stage-00/README.md) (creates the privileged-read app)
- A user with **Privileged Role Administrator** (or Global Administrator) to grant admin consent for the privileged-read app.
- For testing: a user with **Resource Policy Administrator** (or Resource Policy Evaluator) and the `Microsoft.Graph.Authentication` PowerShell module.
- Two test users you can name as owners (for example the workshop users from earlier stages).
- Required providers `microsoft/msgraph` `~> 0.6.0` (the `headers` and `when` arguments) and `hashicorp/azuread`.

## Implementation & Code

### 1. Look at the Rego policy

The policy is in [`workforce/modules/resource_policy_group_owners/policy.rego.tftpl`](../../workforce/modules/resource_policy_group_owners/policy.rego.tftpl). Terraform renders the name and version into it, so the package, the `params` import and the assignment always use the same version.

```rego
package graph.tfWorkshopGroupCreateRequiresTwoOwners["2.0.0"]

import data.graph.tfWorkshopGroupCreateRequiresTwoOwners["2.0.0"].params as params

__metadata__ := {
    "title": "Require at least two user owners when a group is created",
    "category": "identityAndTenant",
    "selector": {
        "resourceName": "microsoft.graph.group",
        "operations": ["create"],
        "includeDerivedTypes": false
    },
    "paramsSchema": {
        "properties": {
            "min_user_owners": { "type": "integer", "default": 2 },
            "required_tag": { "type": "string", "default": "compliant-100" }
        }
    }
}

owner_refs := object.get(object.get(input, "resource", {}), "owners@odata.bind", [])

candidate_owner_ids := {id |                      # last URL segment, GUIDs only
    some ref in owner_refs
    parts := split(trim_right(ref, "/"), "/")
    id := lower(parts[count(parts) - 1])
    uuid.parse(id)
}

users_response := fetchAsPolicy({"relativePathUri": users_read_path})   # GET /v1.0/users?$filter=id in (...)&$select=id

user_owner_ids := {id |                           # same idea as the Learn sample
    users_response.code == 200
    some user in object.get(users_response.data, "value", [])
    id := lower(user.id)
    candidate_owner_ids[id]
}

default deny := {"result": true, "reasons": ["Group creation blocked: ... couldn't verify the group owners ..."]}
deny := {"result": false, "reasons": []} if { users_response.code == 200; count(user_owner_ids) >= params.min_user_owners }
deny := {"result": true, "reasons": [too_few_owners_reason]} if { count(owner_ids_to_check) < params.min_user_owners }
deny := {"result": true, "reasons": [too_few_owners_reason]} if { users_response.code == 200; count(user_owner_ids) < params.min_user_owners }
```

Points worth noticing:
- `operations: ["create"]` targets group creation only. Updates and owner changes after creation aren't affected. A create body always contains the full owner list, so the policy doesn't have to deal with partial update bodies.
- Compared with the Learn sample (owner **removal**, reads `/groups/{id}/owners` and filters on `@odata.type`), a create request has no group to read yet. The policy reads the referenced IDs from `/users` instead: only real users come back, so service principals, devices and made-up IDs don't count.
- Only GUIDs are accepted from the owner URLs (`uuid.parse`), so nothing else can be injected into the `$filter`. Duplicate owners count once.
- If there are fewer than `min_user_owners` candidate IDs, the policy denies without any read. Otherwise it makes **one** read (`id in (...)` takes up to 15 IDs), well inside the limit of two read paths and five calls per assignment.
- The policy **fails closed**: `deny` defaults to true, and only a successful read that finds enough users makes the request compliant.
- A user who creates a group in the portal without choosing owners is added as the only owner by Entra ID. That isn't in the request body, so the request is denied: choose two owners in the **Owners** field.

### 2. Add the module to `main.tf`

The local module `./modules/resource_policy_group_owners` creates, in this order:
1. the privileged-read app `TF.Workshop.ResourcePolicy.PrivilegedRead` (single tenant, `User.Read.All`) and its Service Principal,
2. a federated identity credential whose subject comes from `getFederatedIdentityCredentialSubject`,
3. `PATCH beta/admin/resourcePolicy/configuration` with `privilegedReadSetting.appId`,
4. `PATCH beta/admin/resourcePolicy/definitions/tfWorkshopGroupCreateRequiresTwoOwners` with `Prefer: create-if-missing` (upsert),
5. `PATCH beta/admin/resourcePolicy/assignments/tfWorkshopGroupCreateRequiresTwoOwnersTenant` with `Prefer: create-if-missing`.

```hcl
#########################################################################
# Stage 23: Resource Policy - Require two user owners when a tagged group is created
#########################################################################
module "Tenant_ResourcePolicy_GroupOwners" {
  source          = "./modules/resource_policy_group_owners"
  min_user_owners = 2
  required_tag     = "compliant-100"
  # Start report-only. Switch to "enforce" in step 5 after the tests pass.
  enforcement_mode = "doNotEnforce"
}

output "resource_policy_group_owners_policy_source" {
  value = module.Tenant_ResourcePolicy_GroupOwners.policy_source
}
```

| Variable | Default | Meaning |
|----------|---------|---------|
| `min_user_owners` | `2` | Minimum number of distinct user owners in `owners@odata.bind` (1-15) |
| `enforcement_mode` | `doNotEnforce` | `doNotEnforce` = evaluate and log only, `enforce` = block |
| `assignment_enabled` | `true` | `false` = the assignment isn't evaluated at all |
| `required_tag` | `compliant-100` | Only groups whose **description** contains this text (case-insensitive) must have the owners. Entra groups have no native tags, so the tag is a marker in the description. Empty = every group |
| `policy_version` | `2.0.0` | Bump it whenever you change the Rego |
| `grant_admin_consent` | `false` | `true` = Terraform grants `User.Read.All` to the privileged-read app. Your SP then needs `AppRoleAssignment.ReadWrite.All`. |

Then run:

```bash
terraform init -upgrade
terraform plan
terraform apply
```

### 3. Grant admin consent for the privileged-read app

Skip this step if you set `grant_admin_consent = true`.

1. Entra ID → App registrations → All applications → `TF.Workshop.ResourcePolicy.PrivilegedRead` → API permissions.
2. Confirm the only permission is Microsoft Graph `User.Read.All` of type **Application**.
3. Select **Grant admin consent for &lt;tenant&gt;**. The status shows **Granted**.

Don't add write permissions to this app. Every policy in the tenant that uses `fetchAsPolicy()` reads through it.

### 4. Test with `evaluatePolicy` (still report-only)

The script sends the rendered Rego to `evaluatePolicy` with a **simulated** group-create body and **simulated** read responses. It doesn't create anything, but it still needs the ID Governance license (see [Prerequisites](#prerequisites)):

```powershell
cd workforce
./scripts/stage-23/Test-GroupOwnersPolicy.ps1 -TenantId <tenant-id>
```

The script reads `terraform output -raw resource_policy_group_owners_policy_source` from the `workforce` state itself, so you can run it from any folder. To test a Rego file instead, pass `-PolicySourceFile <path>`.

To run it as the Terraform SP instead of signing in, add `-AuthMode TerraformSp`. It reads `ARM_CLIENT_ID` / `ARM_CLIENT_SECRET` / `ARM_TENANT_ID` from the environment or `workforce/.env` (`op://` references are resolved with `op read`, see [Terraform credentials from 1Password](../notes/README.md#terraform-credentials-from-1password)), and `-TenantId` defaults to `ARM_TENANT_ID`. The SP needs the Microsoft Graph **application** permission `ResourcePolicyEvaluation.Read.All` with admin consent:

```powershell
./scripts/stage-23/Test-GroupOwnersPolicy.ps1 -AuthMode TerraformSp
```

Expected output:

```text
[PASS] two user owners: effect=compliant isBlocked=False (expected compliant)
[PASS] one user + one service principal: effect=deny isBlocked=True (expected deny)
[PASS] no owners: effect=deny isBlocked=True (expected deny)
[PASS] owner read fails (403): effect=deny isBlocked=True (expected deny)
[PASS] untagged group, one owner: effect=compliant isBlocked=False (expected compliant)
```

![Test-GroupOwnersPolicy.ps1 run: all five cases pass](verification-run.png)

The script also prints the full result of the first case. Check the normalized request input: `resource["owners@odata.bind"]` should be the array of owner URLs. If the shape differs, adjust the Rego, bump `policy_version` and apply again.

Then check what the **assigned** policy says about a real request. In Graph Explorer (beta, delegated `ResourcePolicyEvaluation.Read.All`), use the object IDs of two real users:

```http
POST https://graph.microsoft.com/beta/admin/resourcePolicy/evaluateAssignedPolicies
Content-Type: application/json

{
  "resourceUri": "/v1.0/groups",
  "httpMethod": "post",
  "resourceBody": {
    "displayName": "TF.Workshop.Stage23.Test",
    "description": "Stage 23 test compliant-100",
    "mailEnabled": false,
    "mailNickname": "tf-workshop-stage23-test",
    "securityEnabled": true,
    "owners@odata.bind": [
      "https://graph.microsoft.com/v1.0/users/<user-1-object-id>",
      "https://graph.microsoft.com/v1.0/users/<user-2-object-id>"
    ]
  },
  "scope": "/",
  "isResultDetailed": true,
  "includeNormalizedRequestInput": true
}
```

This does a **real** read through the privileged-read app. Expect `appliedPoliciesEffects: "compliant"`. Remove one owner and expect `deny` with the "need at least 2 user owners" reason and `isBlocked: false` (report-only). If the reason says the policy couldn't verify the owners, the consent or the federated credential isn't right yet.

### 5. Enforce

```hcl
  enforcement_mode = "enforce"
```

Run `terraform apply`, then wait **up to 10 minutes**. Assignment changes take that long to reach request-time evaluation.

## Verification Steps

### 1. Check the definition and the assignment
1. Microsoft Entra admin center → **Tenant governance** → resource policy **Definitions** → **Custom** tab: `tfWorkshopGroupCreateRequiresTwoOwners`, version `2.0.0`, resource `microsoft.graph.group`.
2. **Assignments**: `tfWorkshopGroupCreateRequiresTwoOwnersTenant`, enabled, enforcement **Enforce**, parameter `min_user_owners = 2`.

### 2. Negative test: create a group with one owner
1. Entra ID → Groups → New group → Security, name `TF.Workshop.Stage23.OneOwner`, **Description** `compliant-100`, **Owners**: one user → Create. The creation is rejected with the policy reason "Groups tagged 'compliant-100' need at least 2 user owners ...".
2. The same request from the Azure CLI is rejected too:
   ```powershell
   az rest --method post --url https://graph.microsoft.com/v1.0/groups --body '{\"displayName\":\"TF.Workshop.Stage23.OneOwner\",\"description\":\"compliant-100\",\"mailEnabled\":false,\"mailNickname\":\"tf-workshop-stage23-oneowner\",\"securityEnabled\":true,\"owners@odata.bind\":[\"https://graph.microsoft.com/v1.0/users/<user-1-object-id>\"]}'
   ```

### 3. Positive test: create a group with two user owners
1. Repeat the portal steps with name `TF.Workshop.Stage23.TwoOwners`, description `compliant-100` and **two** users as owners. The creation succeeds.
2. Or with Terraform (owners are sent in the create request):
   ```hcl
   resource "azuread_group" "stage23_two_owners" {
     display_name     = "TF.Workshop.Stage23.TwoOwners"
     description      = "compliant-100"
     security_enabled = true
     owners           = ["<user-1-object-id>", "<user-2-object-id>"]
   }
   ```
3. Delete the test group afterwards. Deletion isn't targeted by the policy.

### 4. Check the evaluation audit events (optional)
In Graph Explorer (beta, active **Reports Reader** role, delegated `AuditLog.Read.All`), list the events for the assignment. Adjust the time window:

```http
GET https://graph.microsoft.com/beta/auditLogs/resourcePolicy?$select=id,appId,evaluatedDateTime,policyDecision,policyDetails&$filter=policyDetails/any(c:c/assignmentUniqueName eq 'tfWorkshopGroupCreateRequiresTwoOwnersTenant') and evaluatedDateTime ge 2026-12-08T00:00:00Z
```

The blocked creation shows `policyDecision: deny`. In report-only mode a violation shows `none`, so don't filter on `deny`. See [Analyze evaluation audit logs](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-logs).

## Cleanup / Revert

The policy only targets group **creation**, so `terraform destroy` of earlier stages still works. But while the assignment is enforced, every `terraform apply` that **creates** a group without two user owners fails (for example [Stage 24](../stage-24/README.md), or re-creating groups from Stages 5, 6, 20 and 21). Assignment changes take up to 10 minutes to propagate. To revert:

1. Set `assignment_enabled = false` (or `enforcement_mode = "doNotEnforce"`) and run `terraform apply`.
2. Wait 10 minutes.
3. Remove the module block or run `terraform destroy`. Terraform deletes the assignment first, then the definition (both soft-deleted for 30 days), then the privileged-read app.

> ℹ️ The tenant setting `privilegedReadSetting.appId` isn't cleared on destroy, because clearing it while a `fetchAsPolicy()` policy is live would block every group creation. After the assignment is gone, you can clear it with `PATCH https://graph.microsoft.com/beta/admin/resourcePolicy/configuration` and the body `{"privilegedReadSetting": {"appId": null}}`.

## Troubleshooting

`"This feature requires your tenant to have a license that includes Microsoft Entra ID Governance"` (403, `licenseMissing`)
The tenant has no ID Governance service plan. `terraform apply` (already at the privileged-read configuration `PATCH`) and `Test-GroupOwnersPolicy.ps1` (`evaluatePolicy`) both need it. Assign a Microsoft Entra ID Governance, Microsoft Entra Suite or Microsoft 365 E7 license (a trial works), wait for it to show under **Billing** → **Licenses**, then run the step again. Entra ID P1 or P2 doesn't include it.

![terraform apply fails with 403 licenseMissing on the resource policy configuration](governance-licence-needed.png)

`terraform apply returns 403 Forbidden on admin/resourcePolicy/...`
Add the three `ResourcePolicy*.ReadWrite.All` Application permissions to the workshop Service Principal and grant admin consent. Also check the ID Governance license. P1 or P2 alone returns an error for creating definitions and assignments.

`The definition upsert fails after I changed the Rego.`
A changed policy needs a higher version. Bump `policy_version` (for example `1.1.0`, or `2.0.0` when the parameter schema changes). The assignment moves to the new version in the same apply.

`The configuration PATCH returns 412 Precondition Failed or asks for If-Match.`
The configuration already has an ETag. Read it (`GET beta/admin/resourcePolicy/configuration`) and set the app ID with an `If-Match` header in Graph Explorer, then run `terraform apply` again.

`Every group creation is blocked with "couldn't verify the group owners".`
The read through the privileged-read app fails. Check admin consent for `User.Read.All`, the federated credential (issuer `https://login.microsoftonline.com/<tenant-id>/v2.0`, audience `api://AzureADTokenExchange`, subject exactly as returned) and that `privilegedReadSetting.appId` is the app's client ID. See [Validate a live privileged read](https://learn.microsoft.com/entra/id-governance/tenant-governance/resource-policy-privileged-read-app#validate-a-live-privileged-read). If you ran the earlier version of this stage, the read app may still have only `Application.Read.All`: grant consent again.

`A group with two owners in the portal is still blocked.`
Check that both owners are **users** (not service principals) and different people. Check the normalized input from step 4: if the portal adds owners in a second request after the group is created, `owners@odata.bind` is missing from the create body. In that case create the group with Graph, PowerShell or Terraform.

`A group with fewer than two owners was created anyway.`
Check that `enforcement_mode` is `enforce` and wait 10 minutes after the change. Groups created by other paths that don't go through `POST /groups` (for example some Microsoft 365 or Teams provisioning flows) may not be evaluated as a `microsoft.graph.group` create, so don't rely on this policy for them.

`terraform apply of another stage fails with the policy reason.`
That's the policy working. Add two user owners to the `azuread_group` (`owners = [...]`), or follow [Cleanup / Revert](#cleanup--revert).

`Re-creating the definition or assignment after destroy fails because the name exists.`
The definition `tfWorkshopGroupCreateRequiresTwoOwners` and the assignment `tfWorkshopGroupCreateRequiresTwoOwnersTenant` are soft-deleted for 30 days. Restore them (definition first), or permanently delete them (assignment first), then apply again.

---

## Stage Completion Checklist
- [ ] I understand the difference between a resource policy definition and an assignment.
- [ ] I know why the policy checks the owners with `fetchAsPolicy()` and a privileged-read app.
- [ ] I have added the `ResourcePolicy*` permissions to my Service Principal and granted admin consent.
- [ ] I have added the `Tenant_ResourcePolicy_GroupOwners` module to my `main.tf` and run `terraform apply`.
- [ ] I have granted admin consent for the privileged-read app.
- [ ] `evaluatePolicy` returned compliant for two user owners and deny for one user + service principal, no owners and a failed read.
- [ ] After switching to `enforce`, creating a `compliant-100` group with one owner was blocked, a `compliant-100` group with two user owners succeeded, and an untagged group with one owner succeeded.
- [ ] I know how to revert (disable, wait 10 minutes, destroy).
- [ ] I am ready to proceed to the next stage.

> **Tip:** Please mark all boxes above prior to closing out the issue!

> **Report Issues:** Did you encounter a bug or hold a question? [Report your issue here](https://github.com/mjendza/workshop-entra-as-code-interactive/issues).

---
**Navigation:** [← Previous: Stage 22](../stage-22/README.md) | [Next → Stage 24: TAP Test User + Playwright E2E](../stage-24/README.md)