#########################################################################
# Stage 23: Resource Policy - Require a deprecation tag before app deletion PLACEHOLDER
#########################################################################
module "Tenant_ResourcePolicy_AppDelete" {
  source       = "./modules/resource_policy_app_delete"
  required_tag = "deprecated"
  # Start report-only, switch to "enforce" after the evaluatePolicy tests pass
  enforcement_mode = "doNotEnforce"
}

output "resource_policy_app_delete_policy_source" {
  value = module.Tenant_ResourcePolicy_AppDelete.policy_source
}