#########################################################################
# Stage 23: Resource Policy - Require two user owners when a group is created PLACEHOLDER
#########################################################################
module "Tenant_ResourcePolicy_GroupOwners" {
  source          = "./modules/resource_policy_group_owners"
  min_user_owners = 2
  required_tag    = "compliant-100"
  # Start report-only, switch to "enforce" after the evaluatePolicy tests pass
  enforcement_mode = "doNotEnforce"
}

output "resource_policy_group_owners_policy_source" {
  value = module.Tenant_ResourcePolicy_GroupOwners.policy_source
}