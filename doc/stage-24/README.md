# Stage 24: PIM with the Microsoft Graph REST API

## Rationale

In [Stage 6](../stage-06/README.md) Terraform made the members of the `EntraDeveloper` group **eligible** for membership in the `ApplicationAdministrators` group, and you activated it in the portal. Clicking through My Access works for one person. A self-service tool, a ChatOps bot or a deployment pipeline step needs the same thing through an API: "which access can I activate?", "activate it for one hour with this justification", "drop it again".

PIM exposes all of this in Microsoft Graph. In this stage you run a tiny C# API in a single file that wraps the four calls you need for **PIM for Groups**. It forwards your own delegated token to Graph and prints every request and response to the console, so you see exactly what PIM sends back.

| You call | The API calls (Graph v1.0) | Action |
|----------|----------------------------|--------|
| `GET /api/eligible` | `GET /identityGovernance/privilegedAccess/group/eligibilityScheduleInstances/filterByCurrentUser(on='principal')` | list what I can activate |
| `GET /api/active` | `GET /identityGovernance/privilegedAccess/group/assignmentScheduleInstances/filterByCurrentUser(on='principal')` | list what is active now |
| `POST /api/activate` | `POST /identityGovernance/privilegedAccess/group/assignmentScheduleRequests` | `selfActivate` |
| `POST /api/deactivate` | `POST /identityGovernance/privilegedAccess/group/assignmentScheduleRequests` | `selfDeactivate` |
| `GET /api/me` | (none) | shows the `oid`, `upn` and `scp` claims of your token |

### Key ideas

- **Requests, schedules, instances.** You never write an assignment directly. You create an `assignmentScheduleRequest` (`selfActivate`, `selfDeactivate`, `adminAssign` and so on). PIM checks it against the role settings (maximum duration, MFA, justification, approval) and then creates the read-only *schedule* and *instance* objects. **Instances** show what is in effect right now, which is why the API reads those.
- **Eligible through a group.** In Stage 6 the principal of the eligibility is the `EntraDeveloper` **group**, not you. `filterByCurrentUser(on='principal')` should return it for you (look at `memberType`, expected `Group` instead of `Direct`), and the activation request uses **your** object ID as `principalId`, the same as the portal does. The API takes it from the `oid` claim of your token.
- **Self-service needs a delegated token.** `selfActivate` and `selfDeactivate` act for the signed-in user. A token of the workshop Service Principal can't activate *your* eligibility, so the API forwards the caller's token instead of signing in on its own.

> **Out of scope:** PIM for Microsoft Entra roles uses the same pattern under `/roleManagement/directory/roleEligibilityScheduleInstances` and `/roleAssignmentScheduleRequests` (with `roleDefinitionId` and `directoryScopeId` instead of `groupId` and `accessId`). PIM for Azure resources uses Azure Resource Manager. Both are homework below.

## ⏱️ Estimated Time: 20 minutes

## Goals
- Understand the PIM API building blocks: schedule requests, schedules, instances.
- List eligible and active PIM for Groups assignments for the signed-in user.
- Activate and deactivate the Stage 6 eligibility with plain REST calls.
- Read the PIM error codes for MFA, justification and timing rules.

## Documentation & References
- [Privileged Identity Management APIs](https://learn.microsoft.com/entra/id-governance/privileged-identity-management/pim-apis)
- [PIM for Groups APIs overview](https://learn.microsoft.com/graph/api/resources/privilegedidentitymanagement-for-groups-api-overview)
- [List eligibility schedule instances for the current user](https://learn.microsoft.com/graph/api/privilegedaccessgroupeligibilityscheduleinstance-filterbycurrentuser)
- [List assignment schedule instances for the current user](https://learn.microsoft.com/graph/api/privilegedaccessgroupassignmentscheduleinstance-filterbycurrentuser)
- [Create assignmentScheduleRequest](https://learn.microsoft.com/graph/api/privilegedaccessgroup-post-assignmentschedulerequests) (Example 2: `selfActivate`)
- [PIM for Microsoft Entra roles API (homework)](https://learn.microsoft.com/graph/api/resources/privilegedidentitymanagementv3-overview)

## Prerequisites
- [Stage 6](../stage-06/README.md) applied: your test user is a member of the `EntraDeveloper` group (Stage 5 Access Package) and so eligible for the `...ApplicationAdministrators` group.
- **License:** Entra ID P2 or ID Governance, the same as Stage 6.
- The [.NET 10 SDK](https://dotnet.microsoft.com/download/dotnet/10.0) (`dotnet run` of a single `.cs` file).
- VS Code with the [REST Client](https://marketplace.visualstudio.com/items?itemName=humao.rest-client) extension, Visual Studio or Rider, to run [`PimApi.http`](pim-api/PimApi.http).
- **Delegated** Microsoft Graph permissions for the token (admin consent is required for both):
  - `PrivilegedEligibilitySchedule.Read.AzureADGroup`: list eligible assignments
  - `PrivilegedAssignmentSchedule.ReadWrite.AzureADGroup`: list active assignments, activate, deactivate

No Terraform this stage and no app registration: the API has no identity of its own.

## Implementation & Code

### 1. Start the API

[`pim-api/PimApi.cs`](pim-api/PimApi.cs) is the whole API, about 110 lines, with no NuGet packages.

```powershell
cd doc/stage-24/pim-api
dotnet run PimApi.cs          # listens on http://localhost:5088
```

The core is one function that sends a Graph call with your token and returns Graph's answer unchanged (status code and body):

```csharp
app.MapPost("/api/activate", (HttpRequest req, PimRequest body) =>
    Request(req, body, "selfActivate", new JsonObject
    {
        ["startDateTime"] = DateTimeOffset.UtcNow.ToString("o"),
        ["expiration"] = new JsonObject { ["type"] = "afterDuration", ["duration"] = body.Duration ?? "PT1H" },
    }));
```

The request it sends to Graph:

```json
{
  "accessId": "member",
  "principalId": "<oid from your token>",
  "groupId": "<ApplicationAdministrators group id>",
  "action": "selfActivate",
  "justification": "Stage 24: first test from the PIM API",
  "scheduleInfo": {
    "startDateTime": "2026-12-11T15:00:00.0000000+00:00",
    "expiration": { "type": "afterDuration", "duration": "PT1H" }
  }
}
```

### 2. Get a delegated Graph token for your test user

Sign in as the **test user from Stage 5/6**, not as the admin. The quickest way is Graph Explorer:

1. Open [Graph Explorer](https://developer.microsoft.com/graph/graph-explorer) and sign in as the test user.
2. **Modify permissions**: consent to `PrivilegedEligibilitySchedule.Read.AzureADGroup` and `PrivilegedAssignmentSchedule.ReadWrite.AzureADGroup` (an admin has to consent if the user can't).
3. Open the **Access token** tab and copy the token.

Paste the token into `@token` in [`PimApi.http`](pim-api/PimApi.http). The token is valid for about an hour.

### 3. Run the first tests

Run [`PimApi.http`](pim-api/PimApi.http) from top to bottom:

| # | Request | Expected |
|---|---------|----------|
| 0 | `GET /api/me` without a token | `401` with a hint, no Graph call |
| 1 | `GET /api/me` | your `oid`, and `scp` contains both PIM scopes |
| 2 | `GET /api/eligible` | the Stage 6 group, `accessId` = `member`. Copy `groupId` into `@groupId` |
| 3 | `POST /api/activate` | `201`, `status` = `Provisioned` (or `PendingApproval` if approval is required) |
| 4 | `GET /api/active` | the group with `assignmentType` = `Activated` and an `endDateTime` one hour from now |
| 5 | `POST /api/deactivate` | `201` (wait 5 minutes after the activation, see Troubleshooting) |
| 6 | `GET /api/active` | the group is gone |
| 7 | `POST /api/activate` with `{}` | `400` "groupId is required" |

The API console shows every Graph call, for example:

```text
===== 16:01:36 POST https://graph.microsoft.com/v1.0/identityGovernance/privilegedAccess/group/assignmentScheduleRequests
{ "accessId": "member", "principalId": "...", "action": "selfActivate", ... }
----- 201 Created
{ "id": "...", "status": "Provisioned", "targetScheduleId": "..." }
```

## Verification Steps
1. After request 3, open [PIM in the Azure portal](https://portal.azure.com/#view/Microsoft_Azure_PIMCommon/CommonMenuBlade/~/quickStart) → **My roles → Groups → Active assignments**: the group is there with the justification you sent.
2. **Audit:** Entra admin center → **Identity Governance → Privileged Identity Management → Groups → (the group) → Resource audit** shows the activation, requested by your test user.
3. After request 5 the active assignment is gone in the portal too.

## Homework
- Add an `"accessId": "owner"` eligibility in the Stage 6 module and activate ownership through the API.
- Add PIM for **Entra roles**: two more routes for `/roleManagement/directory/roleEligibilityScheduleInstances/filterByCurrentUser(on='principal')?$expand=roleDefinition` and `/roleManagement/directory/roleAssignmentScheduleRequests` (`roleDefinitionId`, `directoryScopeId` = `/`) with the `RoleEligibilitySchedule.Read.Directory` and `RoleAssignmentSchedule.ReadWrite.Directory` scopes.
- Send `"isValidationOnly": true` with the activation request to dry-run the role-settings check without activating.
- Protect the API itself: validate the incoming token (audience = your own API) and use the on-behalf-of flow to call Graph, instead of forwarding a Graph token.

## Troubleshooting

`401 InvalidAuthenticationToken` from Graph.
The token is expired (about an hour), was issued for another resource (`aud` must be `https://graph.microsoft.com`, check with `GET /api/me`), or was copied incompletely.

`403 Forbidden` from Graph.
`scp` is missing one of the two PIM scopes (check with `GET /api/me`). Consent to them (admin consent is needed) and get a new token.

`GET /api/eligible` returns an empty list.
You signed in as the wrong user, the user isn't a member of the `EntraDeveloper` group (Stage 5 Access Package), or Stage 6 isn't applied.

`400 RoleAssignmentRequestPolicyValidationFailed` with `["MfaRule"]` on activate.
The group's role settings require MFA on activation, and the token wasn't issued after an MFA sign-in. Sign in again with MFA and get a new token. If the settings require a Conditional Access authentication context instead, the token must satisfy that context.

`400 RoleAssignmentRequestPolicyValidationFailed` with `["JustificationRule"]` or `["ExpirationRule"]`.
The role settings require a justification, or the requested `duration` is longer than the maximum activation duration in the role settings. Send a justification and a shorter duration (for example `PT1H`).

Deactivate fails with "active duration too short".
PIM doesn't allow deactivation within 5 minutes after the activation. Wait and send the request again.

`400 RoleAssignmentExists` on activate.
The assignment is already active. Check `GET /api/active`.

---

## Stage Completion Checklist
- [ ] I understand the difference between schedule requests, schedules and instances.
- [ ] I know why self-activation needs a delegated token and not the workshop Service Principal.
- [ ] I started `PimApi.cs` and got a delegated token with the two PIM scopes.
- [ ] `GET /api/eligible` returned the Stage 6 group.
- [ ] I activated the group with `POST /api/activate` and saw it in `GET /api/active` and in the portal.
- [ ] I deactivated it with `POST /api/deactivate`.
- [ ] I am ready to proceed to the next stage.

> **Tip:** Please mark all boxes above prior to closing out the issue!

> **Report Issues:** Did you encounter a bug or hold a question? [Report your issue here](https://github.com/mjendza/workshop-entra-as-code-interactive/issues).

---
**Navigation:** [← Previous: Stage 23](../stage-23/README.md) | [Next → Stage Cleanup](../stage-cleanup/README.md)
