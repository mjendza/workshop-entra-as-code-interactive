# Stage 8: Entra Agent Identity

## Business scenario: the Tenant Auditor agent

Your security team wants an AI assistant that answers questions such as *"which apps have expiring secrets?"* or *"who is in the admin roles?"* against your Entra tenant. In [Stage 13](../stage-13/README.md) you wire up Lokka, an MCP server that does this through Microsoft Graph.

The quick way is a classic app registration with a client secret. That pattern hurts once AI agents multiply (Stage 13 even shows an *expired secret* in the logs):

| Concern | Classic app registration + secret | Entra Agent Identity |
|---|---|---|
| Accountable human | Often nobody; the creator leaves the company | A **sponsor** is required, and owners are set |
| Credentials | Shared client secret to rotate, leak or expire | Created from a blueprint; no shared secret for you to store |
| Inventory | Looks like any other app | Typed as an agent, so it can be listed and governed as one |
| Many instances | Copy the app or share one secret | One **blueprint** (the definition) and one **agent identity** per instance |
| Audit | Sign-ins look like any other app | Activity is attributed to a distinct agent identity |

In this stage you create the identity for a read-only **TenantAuditor** agent: one blueprint, its principal, and one agent identity sponsored by you.

> **Scope of this stage:** it provisions and governs the identity. Lokka in Stage 13 still authenticates with a client secret, so treat Stage 13 as the "before" picture. Whether Lokka can obtain tokens as an agent identity is not covered here.

## ⏱️ Estimated Time: 15-20 minutes

## Goals
- Understand why AI agents need their own governed identity (sponsor, blueprint, no shared secret).
- Create the TenantAuditor Agent Identity Blueprint via Terraform with **read-only** Graph permissions.
- Provision an Agent Identity Blueprint Principal.
- Create an Agent Identity and an Agent User (optional).

## Prerequisites
- **Permissions:** `Application.ReadWrite.All`, `AgentIdentityBlueprint.Create`, `AgentIdentityBlueprintPrincipal.Create`, `AgentIdentityBlueprint.AddRemoveCreds.All`, `AgentIdentityBlueprint.ReadWrite.All`, and `AgentIdentity.Create.All`.
- **Provider:** `microsoft/msgraph` (Blueprint, Principal and Agent Identity use MS Graph **v1.0**; the optional Agent User still uses **beta**).

> **Note:** Microsoft Entra Agent ID is generally available. The optional **Agent User** (agent's user account) is still in preview and only works in tenants enrolled in the [Frontier preview program](https://www.microsoft.com/microsoft-365-copilot/frontier-program). If your tenant isn't enrolled, set `create_agent_user = false`.

---

## Steps

### Step 1: Find Sponsor Object ID

You need your user `Object ID` to use as the blueprint sponsor.

```powershell
Connect-MgGraph -Scopes "User.Read"
$me = Get-MgUser -UserId "your-email@yourdomain.com"
$me.Id
```
*(Alternatively, find it in Entra ID Portal -> Users -> Find by email -> Object ID).*

### Step 2: Add Logic to `stage-08.tf`

Add the following to `stage-08.tf` and replace placeholders with your info:

```hcl
module "EntraAgent" {
  source = "./modules/entra_agent"

  deployment_env_name   = var.deployment_env_name
  business_name         = "${var.deployment_unique_name}-TenantAuditor"
  sponsor_user_id       = "<your-user-object-id>"
  oauth2_scope_id       = "<generate-a-uuid>"

  # Read-only delegated Graph scopes (same intent as Stage 13, but scope IDs, not app role IDs)
  microsoft_graph_sp_id = "<object-id-of-microsoft-graph-sp>"
  graph_permissions = [
    "a154be20-db9c-4678-8ab7-66f6cc099a59", # User.Read.All (delegated)
    "c79f8feb-a9db-4090-85f9-90d820caa0eb"  # Application.Read.All (delegated)
  ]

  create_agent_user     = true
  agent_user_upn_domain = "<name-your-agent>"
}
```

### Step 3: Run Terraform

```bash
terraform init -upgrade
terraform plan
terraform apply
```
This deploys the Blueprint, API scopes, Principal, Agent Identity, and (if enabled) an Agent User.

> ⚠️ **Least privilege:** the auditor only needs to *read*, so do not add write permissions. Stage 13 uses application **role** IDs (`df021288…`, `9a5d68dd…`); this module declares delegated **scopes**, hence the different IDs above. Look up others in the [permissions reference](https://learn.microsoft.com/graph/permissions-reference).

Find the Microsoft Graph service principal object ID (for `microsoft_graph_sp_id`) with:

```powershell
(Get-MgServicePrincipal -Filter "AppId eq '00000003-0000-0000-c000-000000000000'").Id
```

### Step 4 (Optional): Protect users who work through assistive agents

The blueprint and identity above cover agents that act **as themselves**. Many AI assistants instead act **on behalf of a human user** (*assistive agents*, for example a Copilot-style assistant using the user's delegated permissions). Here the user is the token subject, so a policy that targets agent identities does not apply. Conditional Access has a new **Assistive agent protections (Preview)** setting for this case. It adds a layer on top of your existing user policies: the user keeps direct access, but access *through* a supported high-risk assistive agent can be blocked.

Create the policy in the portal (a report-only policy never blocks anyone):

1. Sign in to the [Microsoft Entra admin center](https://entra.microsoft.com) as at least a **Conditional Access Administrator**.
2. Go to **Entra ID** > **Conditional Access** > **Policies** > **New policy** and name it, for example `TF.Workshop - Block high-risk assistive-agent access`.
3. Under **Users, agents or workload identities**, scope the **users and groups** (for the workshop, a test group that contains you).
4. Under **Assistive agent protections (Preview)**, set **Configure** to **Yes**.
5. Under **Target resources**, choose the resources in scope (for the workshop, the ones your test user uses).
6. Under **Conditions** > **Agent risk (Preview)**, select **High**.
7. Under **Grant**, select **Block access**.
8. Set **Enable policy** to **Report-only** and select **Create**.

Review the sign-in logs and the policy impact before you ever switch it to **On**. Blocking a new token request does not end existing tokens or sessions.

> **Notes:**
> - This is a **preview** feature that is configured in the portal here. The workshop's Terraform does not manage this policy.
> - Keep the policy scoped to human users, the intended resources and recognized assistive-agent access. Do not remove or weaken your existing user policies.
> - Agent risk comes from Microsoft Entra ID Protection, and agent policies can have license prerequisites. See [Secure assistive agents with Conditional Access](https://learn.microsoft.com/entra/identity/conditional-access/policy-assistive-agents) before you run this in a production tenant.
> - The same policy can be expressed as a rule (**Block high risk assistive agents**) in the **AI Agents** template of **Policy Plans**.
> - For the other two access patterns, see [Conditional Access for agents](https://learn.microsoft.com/entra/identity/conditional-access/agent-id): autonomous agents (agent identity, as created in this stage) and agent users.

---

## Verification

### Scripted Verification

```powershell
Connect-MgGraph -Scopes "Application.Read.All"

# Check Blueprint
$blueprint = Invoke-MgGraphRequest -Method GET `
    -Uri "https://graph.microsoft.com/v1.0/applications/microsoft.graph.agentIdentityBlueprint" -OutputType PSObject
$myBlueprint = $blueprint.value | Where-Object { $_.displayName -like "*TenantAuditor.AgentBlueprint" }
$myBlueprint | Format-List displayName, appId, id

# Check Principal
$principal = Get-MgServicePrincipal -Filter "AppId eq '$($myBlueprint.appId)'"
$principal | Format-List DisplayName, AppId

# Check Agent Identity
$agent = Get-MgServicePrincipal -Filter "DisplayName eq 'TF.Workshop.$($env:DEPLOYMENT_NAME)-TenantAuditor.AgentIdentity'"
$agent | Format-List DisplayName, AppId, Id
```

### Manual Verification

Navigate to [Microsoft Entra Admin Center](https://entra.microsoft.com) -> Enterprise Applications and find your Blueprint and Agent identities (like on the screenshot below):
![Entra ID Agent in Portal](entra-id-agent.png)
---

## Stage Completion Checklist
- [ ] Found your user `Object ID`.
- [ ] Added `EntraAgent` module to `stage-08.tf`.
- [ ] Ran `terraform init -upgrade`, `plan`, and `apply`.
- [ ] Verified the Agent Blueprint, Principal, and Agent Identity in the portal/PS.
- [ ] Verified the Agent Identity Blueprint was created. It is a definition.
- [ ] Verified the Agent Identity Blueprint Principal was created. It is the service principal representing the blueprint in the (current) tenant.
- [ ] Verified the Agent Identity as Service Principal was created. It is the service principal representing the agent in the tenant.

### Governance outcomes (the business case)
- [ ] The blueprint and agent identity have **you as sponsor** (an accountable human).
- [ ] No client secret was created or stored for the agent.
- [ ] Only read-only Graph permissions are declared on the blueprint.
- [ ] *(Optional)* Created a report-only Conditional Access policy with **Assistive agent protections (Preview)** set to **Configure: Yes** and **Agent risk: High**.
- [ ] I can explain in one sentence why this beats a shared secret-based app registration for an AI agent.

> **Next:** see how an AI agent consumes Graph through MCP in [Stage 13: Lokka](../stage-13/README.md), then compare it with this identity model.

> **Tip:** Close this issue when completed!

> **Report Issues:** [Report it here](https://github.com/mjendza/workshop-entra-as-code-interactive/issues)

---
**Navigation:** [← Previous: Stage 7](../stage-07/README.md) | [Next → Stage 9: Cleanup](../stage-cleanup/README.md)
