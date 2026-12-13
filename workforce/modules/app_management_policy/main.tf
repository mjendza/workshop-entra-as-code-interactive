terraform {
  required_providers {
    msgraph = {
      source  = "microsoft/msgraph"
      version = ">= 0.3.0"
    }
  }
}

variable "deployment_env_name" {
  description = "Unique name for the deployment"
  type        = string
  default     = "Workshop"
}

variable "block_personal_account_apps_state" {
  description = "Block apps that sign in personal Microsoft accounts (signInAudience AzureADandPersonalMicrosoftAccount / PersonalMicrosoftAccount). Portal: 'Block consumer account applications'. enabled = enforced, audit = evaluated but not enforced, disabled = off."
  type        = string
  default     = "enabled"
  validation {
    condition     = contains(["enabled", "disabled", "audit"], var.block_personal_account_apps_state)
    error_message = "block_personal_account_apps_state must be one of: enabled, disabled, audit"
  }
}

variable "block_multitenant_apps_state" {
  description = "Block multitenant apps (signInAudience AzureADMultipleOrgs). Portal: 'Block multitenant applications'. Default disabled: Stage 18 creates a multitenant app, and re-creating it or changing its audience is blocked when this is enabled."
  type        = string
  default     = "disabled"
  validation {
    condition     = contains(["enabled", "disabled", "audit"], var.block_multitenant_apps_state)
    error_message = "block_multitenant_apps_state must be one of: enabled, disabled, audit"
  }
}

variable "restrict_for_apps_created_after" {
  description = "The restriction applies to apps created after this date (ISO 8601). A date in the past also covers updates to existing apps (e.g. changing their signInAudience)."
  type        = string
  default     = "2019-01-01T00:00:00Z"
}

# Configures the tenant-wide default app management policy (Graph BETA - the
# `audiences` restriction does not exist in v1.0).
#
# IMPORTANT:
# - Singleton: a PATCH updates the one existing policy. `terraform destroy` does
#   NOT revert it. To roll back, set both states to "disabled" and apply.
# - isEnabled = true also activates any other restrictions already stored in the
#   policy (password / certificate rules). GET the policy before you apply.
# - The PATCH replaces `applicationRestrictions`. Restrictions configured there
#   earlier (e.g. passwordCredentials) are not sent and can be removed. Copy them
#   into this body if your tenant uses them.
# - The policy blocks creating / updating apps that break it. It does NOT block
#   sign-in or token issuance for existing apps.
resource "msgraph_resource_action" "default_app_management_policy" {
  resource_url = "policies/defaultAppManagementPolicy"
  api_version  = "beta"
  method       = "PATCH"

  body = {
    displayName = "TF.${var.deployment_env_name}.DefaultAppManagementPolicy"
    description = "Tenant-wide app management policy managed by Terraform - restricts app sign-in audiences"
    isEnabled   = true

    applicationRestrictions = {
      audiences = {
        personalMicrosoftAccount = {
          state                               = var.block_personal_account_apps_state
          restrictForAppsCreatedAfterDateTime = var.restrict_for_apps_created_after
        }
        azureAdMultipleOrgs = {
          state                               = var.block_multitenant_apps_state
          restrictForAppsCreatedAfterDateTime = var.restrict_for_apps_created_after
        }
      }
    }
  }
}
