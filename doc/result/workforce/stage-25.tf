#########################################################################
# Stage 25: SCIM to App Provisioning - Entra ID provisions users to a SCIM endpoint
#########################################################################
variable "scim_secret_token" {
  description = "Bearer token for the SCIM endpoint. Pass it with TF_VAR_scim_secret_token, never commit it."
  type        = string
  sensitive   = true
}

module "ScimProvisioning" {
  source        = "./modules/scim_provisioning"
  business_name = "${var.deployment_unique_name}-Scim"
  # Entra appends /Users itself: https://saml.factorlabs.pl/scim/Users
  scim_base_url     = "https://saml.factorlabs.pl/scim"
  scim_secret_token = var.scim_secret_token
  # Paste your test user object IDs, e.g. ["00000000-0000-0000-0000-000000000000"]
  assigned_principal_object_ids = []
  # false = review attribute mappings in the portal before the first cycle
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
