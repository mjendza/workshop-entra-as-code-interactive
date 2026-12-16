terraform {
  required_providers {
    azuread = {
      source  = "hashicorp/azuread"
      version = ">= 3.0.0"
    }
    msgraph = {
      source  = "microsoft/msgraph"
      version = ">= 0.6.0"
    }
  }
}

variable "deployment_env_name" {
  description = "Unique name for the deployment"
  type        = string
  default     = "Workshop"
}

variable "business_name" {
  description = "Business name used in the application display name"
  type        = string
}

variable "scim_base_url" {
  description = "Base URL of the SCIM 2.0 service, WITHOUT the /Users or /Groups suffix. Entra appends /Users itself (e.g. https://saml.factorlabs.pl/scim -> https://saml.factorlabs.pl/scim/Users)."
  type        = string
  default     = "https://saml.factorlabs.pl/scim"
  validation {
    condition     = can(regex("^https://", var.scim_base_url)) && !can(regex("/(Users|Groups)/?$", var.scim_base_url))
    error_message = "scim_base_url must start with https:// and must not end with /Users or /Groups. Entra adds the resource path itself."
  }
}

variable "scim_secret_token" {
  description = "Bearer token Entra sends to the SCIM endpoint (Graph secret key 'SecretToken')."
  type        = string
  sensitive   = true
}

variable "upn_domain" {
  description = "Verified domain for the test user's UPN. Empty = the tenant's initial onmicrosoft.com domain."
  type        = string
  default     = ""
}

variable "create_test_user" {
  description = "Create a cloud-only test user, add it to the group and let provisioning push it to the SCIM endpoint."
  type        = bool
  default     = true
}

variable "assigned_principal_object_ids" {
  description = "Extra object IDs of users or groups assigned to the app next to the module's own group."
  type        = list(string)
  default     = []
}

variable "start_provisioning" {
  description = "Start the provisioning job after the credentials are stored. Set to false to review attribute mappings in the portal first."
  type        = bool
  default     = true
}

locals {
  # "Application you're developing" - the non-gallery (custom) application template
  non_gallery_template_id = "8adf8e6e-67b2-4cf2-a259-e3dc5476c621"
  # Graph synchronization template id for a custom SCIM 2.0 provisioning app
  scim_template_id = "scim"
  # "User" default access app role (non-gallery apps have no custom roles)
  default_access_role_id = "00000000-0000-0000-0000-000000000000"
}

# 1. App + Service Principal from the non-gallery template. Instantiating the
#    template creates the Service Principal too; `use_existing` adopts it.
resource "azuread_application" "this" {
  display_name     = "TF.${var.deployment_env_name}.${var.business_name}.ScimApp"
  sign_in_audience = "AzureADMyOrg"
  template_id      = local.non_gallery_template_id
}

resource "azuread_service_principal" "this" {
  client_id                    = azuread_application.this.client_id
  app_role_assignment_required = true
  use_existing                 = true
  feature_tags {
    enterprise = true
    gallery    = false
  }
}

# 2. Test group (+ optional test user) - the group is what gets assigned to the app
data "azuread_domains" "initial" {
  only_initial = true
}

locals {
  upn_domain    = var.upn_domain != "" ? var.upn_domain : data.azuread_domains.initial.domains[0].domain_name
  mail_nickname = lower(replace("${var.business_name}-scim", "/[^A-Za-z0-9.-]/", ""))
}

resource "azuread_group" "this" {
  display_name     = "TF.${var.deployment_env_name}.${var.business_name}.ScimGroup"
  description      = "Stage 25: members of this group are provisioned to the SCIM endpoint."
  security_enabled = true
  mail_enabled     = false
}

resource "azuread_user" "this" {
  count = var.create_test_user ? 1 : 0

  user_principal_name = "${local.mail_nickname}@${local.upn_domain}"
  display_name        = "TF.${var.deployment_env_name}.${var.business_name}.ScimUser"
  given_name          = "Scim"
  surname             = "Test"
  mail_nickname       = local.mail_nickname
  account_enabled     = true

  # Required on create. Random and never shared (same pattern as Stage 24).
  password                    = "Scim!${uuid()}"
  force_password_change       = false
  disable_password_expiration = true

  lifecycle {
    ignore_changes = [password]
  }
}

resource "azuread_group_member" "this" {
  count = var.create_test_user ? 1 : 0

  group_object_id  = azuread_group.this.object_id
  member_object_id = azuread_user.this[0].object_id
}

# 3. Who is in provisioning scope: the group (needs Entra ID P1) plus any extra principals.
#    Provisioning expands group membership, so the group's users are sent to the app.
resource "azuread_app_role_assignment" "group" {
  app_role_id         = local.default_access_role_id
  principal_object_id = azuread_group.this.object_id
  resource_object_id  = azuread_service_principal.this.object_id
}

resource "azuread_app_role_assignment" "extra" {
  for_each            = { for i, id in var.assigned_principal_object_ids : tostring(i) => id }
  app_role_id         = local.default_access_role_id
  principal_object_id = each.value
  resource_object_id  = azuread_service_principal.this.object_id
}

# 4. Synchronization job from the SCIM template
#    POST /servicePrincipals/{id}/synchronization/jobs
resource "msgraph_resource" "job" {
  url = "servicePrincipals/${azuread_service_principal.this.object_id}/synchronization/jobs"

  body = {
    templateId = local.scim_template_id
  }
}

# 5. Tenant URL + secret token
#    PUT /servicePrincipals/{id}/synchronization/secrets (replaces ALL secrets)
resource "msgraph_resource_action" "secrets" {
  resource_url = "servicePrincipals/${azuread_service_principal.this.object_id}/synchronization/secrets"
  method       = "PUT"

  body = {
    value = [
      { key = "BaseAddress", value = var.scim_base_url },
      { key = "SecretToken", value = var.scim_secret_token }
    ]
  }

  depends_on = [msgraph_resource.job]
}

# 6. Start the job (runs once on create; later changes of the credentials don't restart it)
resource "msgraph_resource_action" "start" {
  count = var.start_provisioning ? 1 : 0

  resource_url = "servicePrincipals/${azuread_service_principal.this.object_id}/synchronization/jobs/${msgraph_resource.job.id}/start"
  method       = "POST"

  depends_on = [msgraph_resource_action.secrets, azuread_app_role_assignment.group, azuread_app_role_assignment.extra, azuread_group_member.this]
}

output "client_id" {
  value = azuread_application.this.client_id
}

output "service_principal_object_id" {
  value = azuread_service_principal.this.object_id
}

output "synchronization_job_id" {
  value = msgraph_resource.job.id
}

output "scim_users_endpoint" {
  value = "${trimsuffix(var.scim_base_url, "/")}/Users"
}

output "group_object_id" {
  value = azuread_group.this.object_id
}

output "test_user_principal_name" {
  value = var.create_test_user ? azuread_user.this[0].user_principal_name : null
}
