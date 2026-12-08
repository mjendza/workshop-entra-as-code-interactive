<#
.SYNOPSIS
    Stage 23: tests the "require a tag before app deletion" Rego with evaluatePolicy.

.DESCRIPTION
    Sends the rendered Rego (terraform output resource_policy_app_delete_policy_source) to
    POST /beta/admin/resourcePolicy/evaluatePolicy with simulated fetchAsPolicy()
    responses. Nothing is deleted and no definition or assignment is created.

    Cases:
      1. App has the required tag        -> expected: compliant
      2. App has other tags only          -> expected: deny
      3. The tag read returns 403         -> expected: deny (fail closed)

    Prerequisites: Microsoft.Graph.Authentication module, an active Resource Policy
    Evaluator or Resource Policy Administrator role, and admin consent for
    Microsoft Graph PowerShell's delegated ResourcePolicyEvaluation.Read.All.

.EXAMPLE
    cd workforce
    ../scripts/stage-23/Test-AppDeletePolicy.ps1 -TenantId <tenant-id>
#>
param(
    [Parameter(Mandatory)] [string] $TenantId,
    [string] $RequiredTag = 'deprecated',
    [string] $PolicySourceFile
)

$ErrorActionPreference = 'Stop'

if ($PolicySourceFile) {
    $policy = Get-Content -Raw -Path $PolicySourceFile
} else {
    $policy = (terraform output -raw resource_policy_app_delete_policy_source) -join "`n"
}
if (-not $policy) { throw 'No policy source. Run terraform apply first, or pass -PolicySourceFile.' }

Connect-MgGraph -TenantId $TenantId -Scopes 'ResourcePolicyEvaluation.Read.All' -NoWelcome

$appId = '00000000-0000-0000-0000-000000000123'   # placeholder object ID, nothing is read for real
$readPath = "/v1.0/applications/$appId`?`$select=id,tags"

function Invoke-Case {
    param([string] $Name, [int] $Code, $Data, [string] $Expected)

    $body = @{
        policy                        = $policy
        resourceUri                   = "/v1.0/applications/$appId"
        httpMethod                    = 'delete'
        params                        = @{ required_tag = $RequiredTag }
        enforcementMode               = 'enforce'
        isResultDetailed              = $true
        includeNormalizedRequestInput = $true
        fetchResponses                = @(@{ relativePathUri = $readPath; code = $Code; data = $Data })
    }

    $result = Invoke-MgGraphRequest -Method POST `
        -Uri 'https://graph.microsoft.com/beta/admin/resourcePolicy/evaluatePolicy' `
        -ContentType 'application/json' -Body ($body | ConvertTo-Json -Depth 20)

    $effect = $result.appliedPoliciesEffects
    $status = if ($effect -eq $Expected) { 'PASS' } else { 'FAIL' }
    Write-Host ("[{0}] {1}: effect={2} isBlocked={3} (expected {4})" -f $status, $Name, $effect, $result.isBlocked, $Expected)
    if ($status -eq 'FAIL') { $result | ConvertTo-Json -Depth 20 | Write-Host }
    return $result
}

$first = Invoke-Case -Name 'tagged app' -Code 200 -Expected 'compliant' `
    -Data @{ id = $appId; tags = @('HideApp', $RequiredTag) }
Invoke-Case -Name 'untagged app' -Code 200 -Expected 'deny' `
    -Data @{ id = $appId; tags = @('HideApp') } | Out-Null
Invoke-Case -Name 'tag read fails (403)' -Code 403 -Expected 'deny' `
    -Data @{ error = @{ code = 'Authorization_RequestDenied' } } | Out-Null

Write-Host "`nFull result of the first case. Look for the normalized request input (uriSegments, keys):"
$first | ConvertTo-Json -Depth 20
