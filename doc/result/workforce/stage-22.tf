#########################################################################
# Stage 22: App Management Policy - Restrict app sign-in audiences PLACEHOLDER
#########################################################################
module "Tenant_AppManagementPolicy" {
  source                            = "./modules/app_management_policy"
  block_personal_account_apps_state = "enabled"
  # Decide later: "enabled" blocks new multitenant apps (Stage 18 can't be re-created)
  block_multitenant_apps_state = "disabled"
}