#########################################################################
# Stage 25: SCIM to App Provisioning - Entra ID provisions users to a SCIM endpoint
#########################################################################
variable "scim_secret_token" {
  description = "Bearer token for the SCIM endpoint. Pass it with TF_VAR_scim_secret_token, never commit it."
  type        = string
  sensitive   = true
}

# scim_base_url: Entra appends /Users itself -> https://saml.factorlabs.pl/scim/Users
# create_test_user: creates a test user + group, the group is assigned to the app
# start_provisioning: false = review attribute mappings in the portal before the first cycle
module "ScimProvisioning" {
  source             = "./modules/scim_provisioning"
  business_name      = "${var.deployment_unique_name}-Scim"
  scim_base_url      = "https://saml.factorlabs.pl/scim"
  scim_secret_token  = var.scim_secret_token
  create_test_user   = true
  start_provisioning = true
}

output "scim_client_id" {
  value = module.ScimProvisioning.client_id
}

output "scim_service_principal_object_id" {
  value = module.ScimProvisioning.service_principal_object_id
}

output "scim_synchronization_job_id" {
  value = module.ScimProvisioning.synchronization_job_id
}

output "scim_users_endpoint" {
  value = module.ScimProvisioning.scim_users_endpoint
}

output "scim_group_object_id" {
  value = module.ScimProvisioning.group_object_id
}

output "scim_test_user_principal_name" {
  value = module.ScimProvisioning.test_user_principal_name
}
