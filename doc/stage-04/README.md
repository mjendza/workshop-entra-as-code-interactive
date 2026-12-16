# Stage 4: Conditional Access

> **Note:** Execution of this stage specifically requires an active Entra ID Premium P1 or P2 license. Skip this section if operating inside an Entra Free tenant.

## Goals
- Automate the assignment of a Conditional Access policy specifically bound to the `OidcDebugger` SSO application.
- Enforce rigid network segmentation: RESTRICT application ingress strictly scoped to IP ranges reflecting the active workshop environment.
- Formally scope authorization matching a predefined geographic country configuration block provided inside the underlying module.
- *(Preview, last step)* Manage the tenant-wide Conditional Access **Global exclusions** setting (**Account onboarding and recovery**) as code with the `microsoft/msgraph` provider.

## ⏱️ Estimated Time: 20 minutes

## Operational Prerequisites
- The backend Service Principal maintaining pipeline access must be properly scoped across `Policy.ReadWrite.ConditionalAccess` and `Policy.Read.All` Graph API permissions.
- **Entra ID P1 license minimum** (Conditional Access capabilities are not integrated into Entra ID Free instances).
- Entra ID "Security Defaults" must be forcefully disabled across the tenant hierarchy (Entra ID → Properties → Manage Security Defaults → Disabled).
- You must already have a functional OidcDebugger SSO App Registration active inside the tenant (Completed previously in Stage 1).

> ⚠️ **Note:** Referencing previous license prerequisites above—if operating on a free tier, safely bypass this stage entirely and resume moving forward to Stage 5.

## Documentation & References
- [Entra ID: Conditional Access Foundations](https://learn.microsoft.com/en-us/entra/identity/conditional-access/)
- [Block Access via Geographic Locations or IP Logic](https://learn.microsoft.com/en-us/entra/identity/conditional-access/policy-block-by-location)
- *(Preview)* [Exclude onboarding and recovery from All resources policies](https://learn.microsoft.com/en-us/entra/identity/conditional-access/concept-conditional-access-cloud-apps#exclude-onboarding-and-recovery-from-all-resources-policies-preview)
- *(Preview)* [Enable the global onboarding and recovery exclusion](https://learn.microsoft.com/en-us/entra/identity/conditional-access/policy-require-identity-verification#enable-the-global-onboarding-and-recovery-exclusion-preview)
- *(Preview)* [Update conditionalAccessSettings (Graph beta)](https://learn.microsoft.com/en-us/graph/api/conditionalaccesssettings-update?view=graph-rest-beta)

## Implementation & Code
We will be mapping the Conditional Access constraints against the active Service Principal, orchestrated via `./modules/conditional_access`. 
To dynamically inject an isolated testing IP block, map it statically using CIDR conventions such as `80.80.10.222/32`.
Provide the App Registration ID logic mapping directly back linking access toward the functional OidcDebugger.

```hcl
module "OidcDebugger_Policy" {
  source                      = "./modules/conditional_access"
  business_name               = "${var.deployment_unique_name}-EnableWorkshopForDEAndIP"
  included_applications       = ["PUT_YOUR_OIDCDEBUGGER_CLIENT_ID_HERE"]
  trusted_locations_ip_ranges = ["PUT_YOUR_IP_ADDRESS_HERE_OR_ANY_OTHER_IP_ADDRESS_TO_TEST_BLOCK"]
}
```

## Verification Steps
- Validate that simulated network traffic explicitly violating the Geographic constraint drops correctly. Map out a scenario evaluating blocking rules reflecting your arbitrary Conditional Access constraint lists.
- Navigate to the `OidcDebugger` configuration manually via a web browser—attempting authorization simulating external/blocked IP address profiles. The quickest way is the Stage 1 link `terraform output -raw oidc_debugger_link`, which opens https://tenant.factorlabs.pl/oidcdebugger pre-filled with the app.
- Automated: [Stage 24](../stage-24/README.md) signs a test user in with a Temporary Access Pass through the same debugger and asserts this policy with Playwright ([`tests/playwright`](../../tests/playwright/README.md), `npm run test:stage-04` or `npm run test:stage-04:blocked`).
- Analyze your actively generated policy configuration mapping located within the Azure Portal's Conditional Access Overview. Evaluate telemetry effectively utilizing the feature suite corresponding to `Analyze Conditional Access Policy Impact`: [Reporting on Policy Impact Tracking](https://learn.microsoft.com/en-us/entra/identity/conditional-access/concept-conditional-access-report-only).

![Example of Blocked Request Activity](blocked.png)

---

## Last Step: Global Exclusions (Preview)

> 🧪 **PUBLIC PREVIEW:** Conditional Access **Settings (Preview) → Global exclusions** is in public preview. The portal, the Graph `beta` API (`/identity/conditionalAccess/settings`) and the setting names can change before general availability. Use a sandbox/dev tenant for this step.

### Rationale
A Conditional Access policy that targets **All resources** also applies when a user onboards (sets up their first credential) or recovers their account. At that point the user can't satisfy controls such as MFA or a compliant device yet, so the policy can lock them out of the bootstrap journey.

The **Account onboarding and recovery (Preview)** global exclusion removes the **Account onboarding and recovery** user action from every **All resources** policy in the tenant. Policies that target that user action directly still apply. Normal application access after onboarding or recovery is still covered by your resource policies.

This is a tenant-level Conditional Access setting, not part of a single policy. In this step you manage it as code.

> ⚠️ **Tenant-wide impact:**
> - The setting changes how **every** Conditional Access policy that targets **All resources** is evaluated, not only the policies from this workshop. Review it with the owner of your Conditional Access policies before you enable it outside a sandbox.
> - The policy from this stage (`OidcDebugger_Policy`) targets one application, not **All resources**, so this step doesn't change its behavior or the block shown above.
> - The exclusion isn't a general bypass. Protect onboarding and recovery with a policy that targets the **Account onboarding and recovery** user action. See [Require identity verification with Conditional Access](https://learn.microsoft.com/en-us/entra/identity/conditional-access/policy-require-identity-verification#configure-an-onboarding-and-recovery-policy) and [Stage 20](../stage-20/README.md).

### Prerequisites
- No new permission: the Graph API uses `Policy.ReadWrite.ConditionalAccess`, which you already granted for this stage.
- **Entra ID → Conditional Access → Settings (Preview)** is visible in the [Microsoft Entra admin center](https://entra.microsoft.com). If it isn't, the preview isn't available in your tenant yet. Skip this step.
- Write down the current value of the setting (Enabled or Disabled) for your rollback plan.

### Implementation & Code
The new module `./modules/conditional_access_global_exclusions` sends one `PATCH` to the Graph beta endpoint `identity/conditionalAccess/settings` through `msgraph_resource_action`. The `azuread` provider doesn't support this setting.

Add it to `main.tf` below the `OidcDebugger_Policy` module:

```hcl
module "ConditionalAccess_GlobalExclusions" {
  source                           = "./modules/conditional_access_global_exclusions"
  account_recovery_exclusion_state = "enabled"
}
```

The module sends this body (the same as the [Graph example](https://learn.microsoft.com/en-us/graph/api/conditionalaccesssettings-update?view=graph-rest-beta)):

```json
{
  "exclusions": {
    "allResourcesExclusions": {
      "userActionExclusions": [
        { "userAction": "accountrecovery", "state": "enabled" }
      ]
    }
  }
}
```

`account_recovery_exclusion_state` accepts `enabled`, `disabled` or `enabledForReportingButNotEnforced`.

Run `terraform plan`, then `terraform apply`.

> **Notes:**
> - **Singleton:** the settings object always exists in the tenant. The PATCH updates it and doesn't create a new object (the same pattern as the TAP policy in Stage 19).
> - **Full collection:** Graph replaces `userActionExclusions` as a whole. Always send the complete list you want. Any entry you leave out is removed.
> - **No revert on destroy:** `terraform destroy` doesn't restore the previous value. To roll back, set `account_recovery_exclusion_state = "disabled"` and run `terraform apply`.

### Verification Steps
1. In the [Microsoft Entra admin center](https://entra.microsoft.com), go to **Entra ID → Conditional Access → Settings (Preview)**.
2. Under **Global exclusions**, check that **Account onboarding and recovery (Preview)** shows **Policy state: Enabled**.
3. Optional: read the setting through Graph, for example in [Graph Explorer](https://developer.microsoft.com/graph/graph-explorer): `GET https://graph.microsoft.com/beta/identity/conditionalAccess/settings`. Check that `exclusions.allResourcesExclusions.userActionExclusions` contains `accountrecovery` with the state `enabled`.
4. Optional: if you have an onboarding or account recovery journey set up, test it with a pilot user. In the sign-in logs, check that **All resources** policies no longer apply to the onboarding and recovery user action.

---

## Stage Completion Checklist
- [ ] I have read and assessed the architectural mechanisms surrounding Conditional Access.
- [ ] I maintain P1 Licensing metrics locally (otherwise skipping section).
- [ ] I have manually disabled overarching Tenant Security Default configurations overriding Custom Policies.
- [ ] I successfully mapped Conditional Access policies securely terminating into my static `stage-04.tf` logic.
- [ ] I reliably declared a functional CIDR Network Range paired safely into the SSO Application payload struct.
- [ ] I generated a `terraform plan` simulating resource bindings.
- [ ] I actively pushed these mappings effectively utilizing `terraform apply`.
- [ ] I manually validated visual routing alongside constraints rendered inside the Azure Portal.
- [ ] I simulated and confirmed network blocking capabilities natively triggering.
- [ ] *(Preview)* I understand that the Global exclusions setting applies to every **All resources** policy in the tenant.
- [ ] *(Preview)* I applied the `ConditionalAccess_GlobalExclusions` module and saw **Account onboarding and recovery (Preview)** as **Enabled** in Conditional Access → Settings (Preview).
- [ ] *(Preview)* I know that `terraform destroy` doesn't revert this setting, and how to roll it back.
- [ ] I am securely moving forward onto the next phase seamlessly.

> **Tip:** Make sure to cross off checkpoints properly prior to resolving Stage interactions!

> **Report Issues:** Are pipeline resources operating unexpectedly? [Formulate issue context actively here](https://github.com/mjendza/workshop-entra-as-code-interactive/issues).

---
**Navigation:** [← Previous: Stage 3](../stage-03/README.md) | [Next → Stage 5: Access Packages](../stage-05/README.md)