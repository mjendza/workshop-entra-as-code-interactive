# =============================================================================
# tap_test_user — a cloud-only test user + security group for browser E2E tests
# =============================================================================
# Stage 24. The user signs in with a Temporary Access Pass (TAP) only. The
# password is random, set once at creation and never shared.
# The group is the TAP policy target (Stage 19 `include_target_group_id`).
# Optionally grants the user's consent (Principal grant) to the given clients,
# so the sign-in works even when Stage 7 disabled user consent.
# =============================================================================

terraform {
  required_providers {
    azuread = {
      source = "hashicorp/azuread"
    }
  }
}

variable "business_name" {
  description = "Business name, used for the display names and the UPN local part."
  type        = string
}

variable "deployment_env_name" {
  description = "Unique name for the deployment"
  type        = string
  default     = "Workshop"
}

variable "upn_domain" {
  description = "Verified domain for the user principal name. Empty = the tenant's initial onmicrosoft.com domain."
  type        = string
  default     = ""
}

variable "consent_clients" {
  description = "Map of static key => client ID. The user gets a delegated (Principal) consent to Microsoft Graph for each client. Static keys keep for_each plannable while the client IDs are still unknown."
  type        = map(string)
  default     = {}
}

variable "consent_scopes" {
  description = "Delegated Microsoft Graph scopes consented for the user on each client in consent_clients."
  type        = list(string)
  default     = ["openid", "profile", "email", "offline_access", "User.Read"]
}

data "azuread_client_config" "current" {}

data "azuread_domains" "initial" {
  only_initial = true
}

locals {
  upn_domain    = var.upn_domain != "" ? var.upn_domain : data.azuread_domains.initial.domains[0].domain_name
  mail_nickname = lower(replace(var.business_name, "/[^A-Za-z0-9.-]/", ""))
}

resource "azuread_group" "this" {
  display_name     = "TF.${var.deployment_env_name}.${var.business_name}.Group"
  description      = "Stage 24: TAP E2E test users. Target of the Temporary Access Pass policy."
  security_enabled = true
  mail_enabled     = false
}

resource "azuread_user" "this" {
  user_principal_name = "${local.mail_nickname}@${local.upn_domain}"
  display_name        = "TF.${var.deployment_env_name}.${var.business_name}.User"
  mail_nickname       = local.mail_nickname
  account_enabled     = true

  # azuread requires a password on create. This one is random (uuid() uses crypto/rand) and
  # never shared: the user signs in with a TAP only. The prefix meets the complexity rules.
  password                    = "Tap!${uuid()}"
  force_password_change       = false
  disable_password_expiration = true

  lifecycle {
    # uuid() changes on every plan; keep the password set at creation.
    ignore_changes = [password]
  }
}

resource "azuread_group_member" "this" {
  group_object_id  = azuread_group.this.object_id
  member_object_id = azuread_user.this.object_id
}

data "azuread_service_principal" "msgraph" {
  client_id = "00000003-0000-0000-c000-000000000000"
}

data "azuread_service_principal" "consent_client" {
  for_each  = var.consent_clients
  client_id = each.value
}

resource "azuread_service_principal_delegated_permission_grant" "user_consent" {
  for_each                             = var.consent_clients
  service_principal_object_id          = data.azuread_service_principal.consent_client[each.key].object_id
  resource_service_principal_object_id = data.azuread_service_principal.msgraph.object_id
  claim_values                         = var.consent_scopes
  user_object_id                       = azuread_user.this.object_id
}

output "tenant_id" {
  value = data.azuread_client_config.current.tenant_id
}

output "user_principal_name" {
  value = azuread_user.this.user_principal_name
}

output "user_object_id" {
  value = azuread_user.this.object_id
}

output "group_id" {
  value = azuread_group.this.object_id
}

output "group_display_name" {
  value = azuread_group.this.display_name
}
