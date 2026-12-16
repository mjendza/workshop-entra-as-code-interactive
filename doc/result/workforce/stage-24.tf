# =============================================================================
# workforce — Stage 24: TAP test user + Playwright E2E sign-in (Stage 4 test)
# =============================================================================
# See doc/stage-24/README.md. Terraform loads every *.tf file in this
# directory, so splitting stages into files does not change resource addresses.
# =============================================================================

module "TapE2E_User" {
  source        = "./modules/tap_test_user"
  business_name = "${var.deployment_unique_name}-TapE2E"
  # The user's own consent for the Stage 1 app, in case Stage 7 disabled user consent.
  consent_clients = {
    oidc_debugger = module.OidcDebugger_SSO.client_id
  }
}

# Stage 19: scope the TAP policy to this group (or keep "all_users"):
#   include_target_group_id = module.TapE2E_User.group_id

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
