terraform {
  required_providers {
    msgraph = {
      source  = "microsoft/msgraph"
      version = ">= 0.3.0"
    }
  }
}

variable "account_recovery_exclusion_state" {
  description = "State of the 'Account onboarding and recovery (Preview)' global exclusion. When enabled, the Account onboarding and recovery user action is excluded from every Conditional Access policy that targets All resources. Possible values: enabled, disabled, enabledForReportingButNotEnforced."
  type        = string
  default     = "enabled"
  validation {
    condition     = contains(["enabled", "disabled", "enabledForReportingButNotEnforced"], var.account_recovery_exclusion_state)
    error_message = "account_recovery_exclusion_state must be one of: enabled, disabled, enabledForReportingButNotEnforced"
  }
}

# PREVIEW - Conditional Access > Settings (Preview) > Global exclusions.
# Tenant-wide singleton: a PATCH updates the existing Conditional Access settings
# object instead of creating a new one (same msgraph_resource_action PATCH pattern
# as modules/auth_methods_tap). The setting is only available in Graph beta.
#
# - userActionExclusions is replaced as a whole: the PATCH must carry the complete
#   desired collection, not only the entries that changed.
# - terraform destroy does NOT revert the setting. To roll back, set
#   account_recovery_exclusion_state = "disabled" and apply again.
# - Requires Policy.ReadWrite.ConditionalAccess (already granted in Stage 4).
resource "msgraph_resource_action" "global_exclusions" {
  resource_url = "identity/conditionalAccess/settings"
  api_version  = "beta"
  method       = "PATCH"

  body = {
    exclusions = {
      allResourcesExclusions = {
        userActionExclusions = [
          {
            userAction = "accountrecovery"
            state      = var.account_recovery_exclusion_state
          }
        ]
      }
    }
  }
}
