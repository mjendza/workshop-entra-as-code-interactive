# Microsoft Graph *Application* permissions the workshop Service Principal (the identity in
# workforce/provider.tf) needs, per stage, so `terraform apply` succeeds in the workforce/ stack.
# Source of truth: the Prerequisites section of each doc/stage-XX/README.md.
# Stages without Terraform changes (9 Maester, 10 EntraExporter, 11 ZTA, 12 Diff, 13 Lokka) are omitted.
@{
    Stages = @(
        @{ Stage = '00'; Title = 'Basic setup';                                 Permissions = @('Application.ReadWrite.All') }
        @{ Stage = '01'; Title = 'SSO application for OidcDebugger';            Permissions = @('Application.ReadWrite.All') }
        @{ Stage = '02'; Title = 'Demo Service Principal';                      Permissions = @('Application.ReadWrite.All') }
        @{ Stage = '03'; Title = 'Workload Identity';                           Permissions = @('Application.ReadWrite.All') }
        @{ Stage = '04'; Title = 'Conditional Access';                          Permissions = @('Policy.ReadWrite.ConditionalAccess', 'Policy.Read.All') }
        @{ Stage = '05'; Title = 'EntraDeveloper Access Package';               Permissions = @('EntitlementManagement.ReadWrite.All', 'Group.ReadWrite.All', 'Directory.ReadWrite.All') }
        # RoleManagementPolicy.* is required by azuread_group_role_management_policy (workforce/modules/pim).
        @{ Stage = '06'; Title = 'EntraDeveloper PIM';                          Permissions = @('PrivilegedEligibilitySchedule.ReadWrite.AzureADGroup', 'RoleManagementPolicy.ReadWrite.AzureADGroup') }
        @{ Stage = '07'; Title = 'Tenant Security Hardening';                   Permissions = @('Policy.ReadWrite.Authorization') }
        @{ Stage = '08'; Title = 'Entra ID Agent';                              Permissions = @('Application.ReadWrite.All', 'AgentIdentityBlueprint.Create', 'AgentIdentityBlueprintPrincipal.Create', 'AgentIdentityBlueprint.AddRemoveCreds.All', 'AgentIdentityBlueprint.ReadWrite.All', 'AgentIdentity.Create.All') }
        @{ Stage = '14'; Title = 'SPA SSO for Application';                     Permissions = @('Application.ReadWrite.All') }
        @{ Stage = '15'; Title = 'Application Roles for SPA SSO';               Permissions = @('Application.ReadWrite.All') }
        @{ Stage = '16'; Title = 'Certificate-Based SP Authentication';         Permissions = @('Application.ReadWrite.All') }
        @{ Stage = '17'; Title = 'Workload Federated Identity for GitHub';      Permissions = @('Application.ReadWrite.All') }
        @{ Stage = '18'; Title = 'Multi-Tenant App with GitHub Actions OIDC';   Permissions = @('Application.ReadWrite.All') }
        @{ Stage = '19'; Title = 'Temporary Access Pass';                       Permissions = @('Policy.ReadWrite.AuthenticationMethod') }
        @{ Stage = '20'; Title = 'Verified ID step-up with Conditional Access'; Permissions = @('Policy.ReadWrite.ConditionalAccess', 'Policy.Read.All', 'Group.ReadWrite.All', 'User.Read.All', 'Policy.ReadWrite.AuthenticationMethod') }
        @{ Stage = '21'; Title = 'App Role PIM';                                Permissions = @('AppRoleAssignment.ReadWrite.All', 'User.Read.All', 'Group.ReadWrite.All') }
        @{ Stage = '22'; Title = 'App Management Policy';                       Permissions = @('Policy.ReadWrite.ApplicationConfiguration') }
        @{ Stage = '23'; Title = 'Resource Policy - Group Owners';              Permissions = @('ResourcePolicyDefinition.ReadWrite.All', 'ResourcePolicyAssignment.ReadWrite.All', 'ResourcePolicyConfiguration.ReadWrite.All', 'Application.ReadWrite.All') }
        # azuread_domains reads the initial domain for the UPN; the delegated grant is the user's consent for the Stage 1 app.
        # The last three are for scripts/stage-24/New-TapE2EConfig.ps1, which signs in as this SP by default.
        @{ Stage = '24'; Title = 'TAP test user + Playwright E2E';              Permissions = @('User.ReadWrite.All', 'Group.ReadWrite.All', 'DelegatedPermissionGrant.ReadWrite.All', 'Domain.Read.All', 'Application.ReadWrite.All', 'UserAuthenticationMethod.ReadWrite.All', 'Policy.Read.All', 'GroupMember.Read.All') }
    )
}
