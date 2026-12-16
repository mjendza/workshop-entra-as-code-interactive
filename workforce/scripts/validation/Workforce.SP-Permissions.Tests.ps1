<#
.SYNOPSIS
    Workforce - validate that the Terraform Service Principal holds the Microsoft Graph
    application permissions each workshop stage needs.

.DESCRIPTION
    For every stage in StagePermissions.psd1 this test asserts that each required Graph
    application permission is assigned AND admin-consented on the Service Principal used by
    workforce/provider.tf. A missing permission fails only that stage, e.g. Stage 22 fails until
    Policy.ReadWrite.ApplicationConfiguration is granted.

    Inputs (environment, or .env next to this file, or tests/peaster/.env). Any value may be a
    1Password secret reference (op://vault/item/field), resolved with `op read`:
      WORKFORCE_SP_OBJECT_ID      - Object ID of the Terraform SP (Enterprise application). Required.
      ARM_TENANT_ID               - tenant id; used to (re)connect Microsoft Graph.
      WORKFORCE_SP_CLIENT_ID      - optional, with WORKFORCE_SP_CLIENT_SECRET: sign in app-only
      WORKFORCE_SP_CLIENT_SECRET    (preferred). Otherwise an existing Connect-MgGraph context is
                                    reused, or an interactive sign-in (Application.Read.All) starts.

    The tests auto-skip (with a warning) when WORKFORCE_SP_OBJECT_ID or the
    Microsoft.Graph.Authentication module is missing.

    Run all:     Invoke-Pester ./tests/validation/workforce -Output Detailed
    One stage:   Invoke-Pester ./tests/validation/workforce -TagFilter Stage-22 -Output Detailed
#>

BeforeDiscovery {
    . "$PSScriptRoot/WorkforceValidation.ps1"
    Import-WorkforceValidationEnv

    $stages   = (Import-PowerShellDataFile -Path "$PSScriptRoot/StagePermissions.psd1").Stages
    $inputs   = Resolve-WorkforceValidationInput
    $skipLive = $inputs.SkipReasons.Count -gt 0
    $tenantLabel = $inputs.TenantId
    if (-not $tenantLabel) {
        try { $tenantLabel = (Get-MgContext -ErrorAction SilentlyContinue).TenantId } catch { }
    }
    if (-not $tenantLabel) { $tenantLabel = 'unknown-tenant' }
    if ($skipLive) {
        Write-Warning ("[validation] Skipping workforce SP permission tests because:`n  - " + ($inputs.SkipReasons -join "`n  - "))
    }
}

BeforeAll {
    . "$PSScriptRoot/WorkforceValidation.ps1"
    Import-WorkforceValidationEnv

    # Discovery-phase variables are not visible here; resolve the inputs again for the run phase.
    $inputs = Resolve-WorkforceValidationInput
    $script:connectedHere = $false
    if ($inputs.SkipReasons.Count -eq 0) {
        $script:connectedHere = Connect-WorkforceValidationGraph -TenantId $inputs.TenantId
        $script:sp = Get-WorkforceSpGraphPermission -ObjectId $inputs.ObjectId
        $script:spLabel = "'$($script:sp.DisplayName)' (appId $($script:sp.AppId))"
    }
}

AfterAll {
    if ($script:connectedHere) {
        try { Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null } catch { }
    }
}

foreach ($stage in $stages) {
    $cases = foreach ($permission in $stage.Permissions) { @{ Stage = $stage.Stage; Permission = $permission } }

    Describe "[$tenantLabel] Workforce Stage $($stage.Stage): $($stage.Title)" -Tag 'Live', 'Workforce', "Stage-$($stage.Stage)" -Skip:$skipLive {

        It "Terraform SP has Microsoft Graph application permission '<Permission>'" -ForEach $cases {
            $script:sp.Permissions | Should -Contain $Permission -Because (
                "Stage $Stage needs it to run terraform. Add it to $($script:spLabel) " +
                "(App registrations -> API permissions -> Microsoft Graph -> Application) and grant admin consent")
        }
    }
}
