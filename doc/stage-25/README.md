# Stage 25: SCIM to App Provisioning

> ⚠️ **Important Warning:** This stage creates real users in an external system. Entra ID sends `POST /Users` requests to `https://saml.factorlabs.pl/scim` for every user assigned to the app. Only the test user the module creates, plus any extra principals you list, are provisioned. The SCIM bearer token ends up in the Terraform state, so keep the state private.

## Rationale

Single sign-on lets a user sign in to an app. It doesn't create the user's account inside the app. Without provisioning, someone creates the account by hand, and nobody deletes it when the employee leaves.

**SCIM 2.0** (System for Cross-domain Identity Management) is the standard REST API for this. Entra ID's provisioning service is the SCIM *client*: it reads users from the tenant and calls the app's SCIM *server*:

| Entra ID event | SCIM call to the app |
|----------------|----------------------|
| User assigned to the app | `POST /Users` |
| Attribute changed (name, job title) | `PATCH /Users/{id}` |
| User unassigned, disabled or deleted | `PATCH /Users/{id}` with `active = false`, or `DELETE` |
| Lookup before create | `GET /Users?filter=userName eq "..."` |

The setup has four parts, and all four go through Microsoft Graph, so Terraform can own them:

1. An enterprise application from the **non-gallery** template.
2. A `synchronization job` built from the `scim` template.
3. Two **secrets** on the Service Principal: `BaseAddress` (the tenant URL) and `SecretToken` (the bearer token).
4. A **group** with a test user in it, assigned to the app. Assigned users and groups are the default provisioning scope, and group assignment expands to the group's members.

> ℹ️ **Group objects:** the default mappings also provision the group itself to `/Groups`, not only its members to `/Users`. If the endpoint has no `/Groups` route, disable **Provision Microsoft Entra ID Groups** under Provisioning → Mappings. The users are provisioned either way.

> ℹ️ **Tenant URL:** the endpoint for this stage is `https://saml.factorlabs.pl/scim/Users`. Give Entra the **base** URL `https://saml.factorlabs.pl/scim`. Entra adds `/Users` (and `/Groups`) itself. If you put `/Users` in the base address, Entra calls `/scim/Users/Users`. The module's variable validation rejects a base URL that ends in `/Users` or `/Groups`.

## ⏱️ Estimated Time: 20 minutes

## Goals
- Create a custom SCIM provisioning app from the non-gallery template with Terraform.
- Create the synchronization job and store the tenant URL and secret token with the Microsoft Graph provisioning API.
- Provision the test user on demand and review the SCIM calls in the sandbox portal.

## Documentation & References
- [Tutorial: Develop and plan provisioning for a SCIM endpoint](https://learn.microsoft.com/entra/identity/app-provisioning/use-scim-to-provision-users-and-groups)
- [Build a SCIM endpoint and configure provisioning](https://learn.microsoft.com/entra/identity/app-provisioning/use-scim-to-build-users-and-groups-endpoints)
- [Configure provisioning using Microsoft Graph APIs](https://learn.microsoft.com/entra/identity/app-provisioning/application-provisioning-configuration-api)
- [Create synchronizationJob](https://learn.microsoft.com/graph/api/synchronization-synchronizationjob-post?view=graph-rest-1.0)
- [synchronization: secrets (PUT)](https://learn.microsoft.com/graph/api/synchronization-synchronization-secrets?view=graph-rest-1.0)
- [synchronizationJob: validateCredentials](https://learn.microsoft.com/graph/api/synchronization-synchronizationjob-validatecredentials?view=graph-rest-1.0)
- [synchronizationJob: start](https://learn.microsoft.com/graph/api/synchronization-synchronizationjob-start?view=graph-rest-1.0)
- [applicationTemplate: instantiate](https://learn.microsoft.com/graph/api/applicationtemplate-instantiate?view=graph-rest-1.0)
- [RFC 7644: SCIM Protocol](https://www.rfc-editor.org/rfc/rfc7644)

## Prerequisites
- Entra ID **P1 or P2**. Automatic provisioning to a non-gallery app isn't available in the free tier.
- Add these Application permissions to your workshop Service Principal manually (App registrations → your SP → API permissions → Grant admin consent), like in Stage 0:
  - `Application.ReadWrite.All` (instantiate the template, create the app)
  - `Synchronization.ReadWrite.All` (job, secrets, start)
  - `AppRoleAssignment.ReadWrite.All` (assign the group)
  - `User.ReadWrite.All`, `Group.ReadWrite.All` and `GroupMember.ReadWrite.All` (create the test user and group; the earlier stages usually grant these already)
- A bearer token for `https://saml.factorlabs.pl/scim`. Get it from the endpoint owner and keep it out of Git.
- No existing user or group needed: the module creates a test user and a group.
- Providers `hashicorp/azuread` and `microsoft/msgraph` (the same as in the other stages).

## Implementation & Code

### 1. Add the module and the variable

Create `workforce/stage-25.tf`. The module is `./modules/scim_provisioning`.

```hcl
#########################################################################
# Stage 25: SCIM to App Provisioning - Entra ID provisions users to a SCIM endpoint
#########################################################################
variable "scim_secret_token" {
  description = "Bearer token for the SCIM endpoint."
  type        = string
  sensitive   = true
}

module "ScimProvisioning" {
  source            = "./modules/scim_provisioning"
  business_name     = "${var.deployment_unique_name}-Scim"
  scim_base_url     = "https://saml.factorlabs.pl/scim"
  scim_secret_token = var.scim_secret_token
  create_test_user = true
  # false = review attribute mappings in the portal before the first cycle
  start_provisioning = true
}

output "scim_users_endpoint" {
  value = module.ScimProvisioning.scim_users_endpoint
}
```

The complete solution, with all outputs, is in `doc/result/workforce/stage-25.tf`.

Pass the token with an environment variable, not `terraform.tfvars`:

```powershell
$env:TF_VAR_scim_secret_token = Read-Host "SCIM token"
```

### 2. What the module does

| Resource | Graph call | Purpose |
|----------|-----------|---------|
| `azuread_application` with `template_id = 8adf8e6e-67b2-4cf2-a259-e3dc5476c621` | `POST /applicationTemplates/{id}/instantiate` | App and Service Principal from the non-gallery template |
| `azuread_service_principal` (`use_existing = true`) | | Adopts the Service Principal the template created. `app_role_assignment_required = true` |
| `azuread_group`, `azuread_user`, `azuread_group_member` | `POST /groups`, `POST /users` | Test group with one cloud-only test user (`create_test_user = false` skips the user) |
| `azuread_app_role_assignment` (group) | `POST /servicePrincipals/{id}/appRoleAssignedTo` | Assigns the **group** to the app: puts its members in provisioning scope (group assignment needs P1) |
| `msgraph_resource.job` | `POST /servicePrincipals/{id}/synchronization/jobs` with `{"templateId":"scim"}` | The provisioning job |
| `msgraph_resource_action.secrets` | `PUT /servicePrincipals/{id}/synchronization/secrets` | `BaseAddress` and `SecretToken` |
| `msgraph_resource_action.start` | `POST .../jobs/{jobId}/start` | Starts the job |

> `PUT .../secrets` replaces **all** secrets of the Service Principal. This module is the only writer, so that is fine here.

### 3. Apply

```bash
terraform init -upgrade
terraform plan
terraform apply
```

## Verification Steps

### 1. Validate the credentials

Entra sends a test request to the endpoint, the same as **Test Connection** in the portal. Get the values from the outputs.

```powershell
$sp  = terraform output -raw scim_service_principal_object_id
$job = terraform output -raw scim_synchronization_job_id
$body = @{ credentials = @(
  @{ key = "BaseAddress"; value = "https://saml.factorlabs.pl/scim" },
  @{ key = "SecretToken"; value = $env:TF_VAR_scim_secret_token }
) } | ConvertTo-Json -Depth 4 -Compress
az rest --method POST --url "https://graph.microsoft.com/v1.0/servicePrincipals/$sp/synchronization/jobs/$job/validateCredentials" --headers "Content-Type=application/json" --body $body
```

A `204 No Content` means Entra reached the endpoint and the token was accepted. A `400` returns the error from the endpoint (`401` for a bad token, `404` for a wrong path).

### 2. Check the job

```powershell
az rest --method GET --url "https://graph.microsoft.com/v1.0/servicePrincipals/$sp/synchronization/jobs/$job" --query "{state:status.code, lastRun:status.lastExecution.state, quarantine:status.quarantine}"
```

Expect `state: Active`. If you set `start_provisioning = false`, the state is `NotRun`.

### 3. Provision on demand

Don't wait for the first cycle (up to 40 minutes). Run provisioning for one user or group right now:

1. Microsoft Entra admin center → Entra ID → Enterprise apps → `TF.Workshop.<name>-Scim.ScimApp` → **Provision on demand**.
2. In **Select a user or group**, search for the test user (or the `ScimGroup` group; for a group you can pick 5 members at a time).
3. Select **Provision**. Entra runs the steps (import, match, action) and shows the result for each.

![Provision on demand in the Entra admin center](on-demand.png)

> On demand only provisions users and groups that the regular cycle would also provision. A user who isn't in the assigned group is rejected.

### 4. Review the result in the sandbox SCIM portal

The workshop SCIM endpoint is a sandbox: the **SAML Tester Portal** at [saml.factorlabs.pl/ScimProvisioning](https://saml.factorlabs.pl/ScimProvisioning). It receives the SCIM calls from Entra and shows them as a live event log (auto-refresh every 5 seconds). It keeps events for **1 hour**.

![SCIM sandbox event monitor](scim-sandbox.png)

After the on-demand run you should see:

| Operation | Method | What it means |
|-----------|--------|---------------|
| `QUERY` | `GET` | Entra looks for the user first (`GET /Users?filter=userName eq "..."`). `200` with no match means the user doesn't exist yet. |
| `CREATE` | `POST` | Entra creates the user. Status `201`, and the username is the test user's UPN. |
| `UPDATE` | `PATCH` | An attribute changed, or the user was disabled (`active = false`). |
| `DELETE` | `DELETE` | The user was removed. |

Expand a row (▶) to see the request body. Run **Provision on demand** a second time: the portal now shows the `QUERY` that finds the user and no new `CREATE`, because Entra matches the existing user instead of creating a duplicate.

### 5. Negative test: user not in scope

Create or pick a user who is **not** in the group. The logs show no entry for that user: the scope is *Sync only assigned users and groups*.

## Cleanup / Revert

`terraform destroy` deletes the app, the Service Principal and the job. Provisioned accounts at the endpoint are **not** removed by deleting the app. To deprovision them, remove the users from the group (set `create_test_user = false`), apply, and wait for one provisioning cycle before you destroy.

If [Stage 23](../stage-23/README.md) is enforced, set `assignment_enabled = false` first, like in the [cleanup stage](../stage-cleanup/README.md).

## Troubleshooting

`403 Forbidden` on the synchronization calls.
The Service Principal lacks `Synchronization.ReadWrite.All`, or admin consent is missing.

`terraform apply` fails with 404 or `ResourceNotFound` on the job right after the app is created.
The new Service Principal isn't replicated yet. Run `terraform apply` again.

`validateCredentials` returns 400 `Invalid tenant URL`.
The base address is wrong. Use `https://saml.factorlabs.pl/scim`, not `.../scim/Users`.

`401` in the validation error, or the job goes into **quarantine** with `SystemForCrossDomainIdentityManagementCredentialsExpired`.
The token is wrong or expired. Update the variable, run `terraform apply -replace='module.ScimProvisioning.msgraph_resource_action.secrets'`, then restart the job in the portal.

Nothing is provisioned.
Check that the user is assigned, the provisioning status is **On**, and read the provisioning logs. Provisioning to a non-gallery app needs a P1 or P2 license on the users in scope.

---

## Stage Completion Checklist
- [ ] I understand that Entra ID is the SCIM client and the app endpoint is the SCIM server.
- [ ] I know the tenant URL is the base `https://saml.factorlabs.pl/scim`, and Entra adds `/Users`.
- [ ] I have added the three Graph permissions to my Service Principal and granted admin consent.
- [ ] I passed the token with `TF_VAR_scim_secret_token`, not in a file.
- [ ] I created `workforce/stage-25.tf` and ran `terraform apply`.
- [ ] `validateCredentials` returned `204`.
- [ ] I ran **Provision on demand** and saw `CREATE` / `POST` with status `201` in the sandbox portal.
- [ ] The test user from the group shows a successful **Create** in the provisioning logs.
- [ ] I know how to deprovision users (remove them from the group) before destroying the app.
- [ ] I am ready to proceed to the next stage.

> **Tip:** Please mark all boxes above prior to closing out the issue!

> **Report Issues:** Did you encounter a bug or hold a question? [Report your issue here](https://github.com/mjendza/workshop-entra-as-code-interactive/issues).

---
**Navigation:** [← Previous: Stage 23](../stage-23/README.md) | [Next → Stage Cleanup](../stage-cleanup/README.md)
