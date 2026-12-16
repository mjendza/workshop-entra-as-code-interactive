<#
.SYNOPSIS
    Stage 23: tests the "require two user owners when a group is created" Rego with evaluatePolicy.

.DESCRIPTION
    Sends the rendered Rego (terraform output resource_policy_group_owners_policy_source) to
    POST /beta/admin/resourcePolicy/evaluatePolicy with a simulated group-create body and
    simulated fetchAsPolicy() responses. No group is created and no definition or assignment
    is created.

    Cases:
      1. Two user owners                        -> expected: compliant
      2. One user + one service principal owner -> expected: deny
      3. No owners@odata.bind                   -> expected: deny (no read needed)
      4. The owner read returns 403             -> expected: deny (fail closed)
      5. One user owner, group NOT tagged        -> expected: compliant (out of scope)

    Connects to Microsoft Graph (-AuthMode):
      Interactive (default)  Delegated sign-in. Needs an active Resource Policy Evaluator or
                             Resource Policy Administrator role and admin consent for
                             Microsoft Graph PowerShell's delegated ResourcePolicyEvaluation.Read.All.
      TerraformSp            App-only as the workshop Terraform SP with ARM_CLIENT_ID /
                             ARM_CLIENT_SECRET / ARM_TENANT_ID from the environment or from
                             workforce/.env (-EnvFile). op:// values are read with the 1Password
                             CLI (`op read`) and never written to the environment. The SP needs the
                             application permission ResourcePolicyEvaluation.Read.All (admin consent).
                             The session is process-scoped and disconnected at the end.

    Prerequisites: Microsoft.Graph.Authentication module.

.EXAMPLE
    cd workforce
    ./scripts/stage-23/Test-GroupOwnersPolicy.ps1 -TenantId <tenant-id>

.EXAMPLE
    cd workforce
    ./scripts/stage-23/Test-GroupOwnersPolicy.ps1 -AuthMode TerraformSp
#>
param(
    # Required for Interactive; for TerraformSp it defaults to ARM_TENANT_ID.
    [string] $TenantId,
    [int] $MinUserOwners = 2,
    [string] $PolicySourceFile,
    [string] $RequiredTag = 'compliant-100',

    [ValidateSet('Interactive', 'TerraformSp')]
    [string] $AuthMode = 'Interactive',

    # .env files read for TerraformSp; a variable already set in the environment wins.
    [string[]] $EnvFile = @((Join-Path $PSScriptRoot '..\..\.env'))
)

$ErrorActionPreference = 'Stop'

if ($AuthMode -eq 'Interactive' -and -not $TenantId) { throw '-TenantId is required for -AuthMode Interactive.' }

if ($PolicySourceFile) {
    $policy = Get-Content -Raw -Path $PolicySourceFile
} else {
    # -chdir: the output lives in the workforce state, whatever the current directory is.
    $workforceDir = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
    $policy = (terraform "-chdir=$workforceDir" output -raw resource_policy_group_owners_policy_source 2>$null) -join "`n"
    if ($LASTEXITCODE -ne 0) { $policy = $null }
}
# Without the output, terraform prints a "No outputs found" warning to stdout and still exits 0.
if (-not $policy -or $policy.TrimStart() -notmatch '^package\s') {
    throw 'No policy source. Run terraform apply in workforce first (stage 23), or pass -PolicySourceFile.'
}

if ($AuthMode -eq 'TerraformSp') {
    # Same .env loading and op:// resolution as the workforce validation tests.
    . (Join-Path $PSScriptRoot '..\validation\WorkforceValidation.ps1')
    Import-WorkforceValidationEnv -Path $EnvFile

    if (-not $env:ARM_CLIENT_ID -or -not $env:ARM_CLIENT_SECRET) {
        throw 'TerraformSp needs ARM_CLIENT_ID and ARM_CLIENT_SECRET in the environment or in workforce/.env (see workforce/.env.example).'
    }
    $envTenant = "$(Resolve-WorkforceSecretReference $env:ARM_TENANT_ID)".Trim()
    if (-not $TenantId) { $TenantId = $envTenant }
    if (-not $TenantId) { throw 'No tenant: pass -TenantId or set ARM_TENANT_ID.' }
    if ($envTenant -and $envTenant -ne $TenantId) { throw "ARM_TENANT_ID ($envTenant) is not -TenantId ($TenantId)." }

    $spClientId = "$(Resolve-WorkforceSecretReference $env:ARM_CLIENT_ID)".Trim()
    $secure = ConvertTo-SecureString -String (Resolve-WorkforceSecretReference $env:ARM_CLIENT_SECRET) -AsPlainText -Force
    Connect-MgGraph -TenantId $TenantId -ClientSecretCredential ([pscredential]::new($spClientId, $secure)) -ContextScope Process -NoWelcome
} else {
    Connect-MgGraph -TenantId $TenantId -Scopes 'ResourcePolicyEvaluation.Read.All' -NoWelcome
}

# Placeholder object IDs, nothing is read for real.
$userA = '00000000-0000-0000-0000-000000000001'
$userB = '00000000-0000-0000-0000-000000000002'
$sp    = '00000000-0000-0000-0000-000000000003'

# Must match the policy's fetchAsPolicy() path exactly: IDs sorted ordinally, at most 15.
function Get-UsersReadPath([string[]] $Ids) {
    $sorted = [string[]]($Ids | ForEach-Object { $_.ToLowerInvariant() } | Select-Object -Unique)
    [Array]::Sort($sorted, [StringComparer]::Ordinal)
    $list = ($sorted | Select-Object -First 15 | ForEach-Object { "'$_'" }) -join ','
    "/v1.0/users?`$filter=id%20in%20($list)&`$select=id"
}

function New-GroupBody([string[]] $OwnerRefs, [string] $Description = "Stage 23 policy test compliant-100") {
    $body = [ordered]@{
        displayName     = 'TF.Workshop.Stage23.PolicyTest'
        description     = $Description
        groupTypes      = @()
        mailEnabled     = $false
        mailNickname    = 'tf-workshop-stage23-policytest'
        securityEnabled = $true
    }
    if ($OwnerRefs) { $body['owners@odata.bind'] = @($OwnerRefs) }
    $body
}

function Invoke-Case {
    param([string] $Name, $ResourceBody, [array] $FetchResponses, [string] $Expected)

    $body = @{
        policy                        = $policy
        resourceUri                   = '/v1.0/groups'
        httpMethod                    = 'post'
        resourceBody                  = $ResourceBody
        params                        = @{ min_user_owners = $MinUserOwners; required_tag = $RequiredTag }
        enforcementMode               = 'enforce'
        isResultDetailed              = $true
        includeNormalizedRequestInput = $true
        fetchResponses                = @($FetchResponses)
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

try {
    $graph = 'https://graph.microsoft.com/v1.0'

    $first = Invoke-Case -Name 'two user owners' -Expected 'compliant' `
        -ResourceBody (New-GroupBody @("$graph/users/$userA", "$graph/users/$userB")) `
        -FetchResponses @(@{ relativePathUri = (Get-UsersReadPath @($userA, $userB)); code = 200
                             data = @{ value = @(@{ id = $userA }, @{ id = $userB }) } })

    # The servicePrincipal ID isn't returned by GET /users, so only one user owner remains.
    Invoke-Case -Name 'one user + one service principal' -Expected 'deny' `
        -ResourceBody (New-GroupBody @("$graph/users/$userA", "$graph/servicePrincipals/$sp")) `
        -FetchResponses @(@{ relativePathUri = (Get-UsersReadPath @($userA, $sp)); code = 200
                             data = @{ value = @(@{ id = $userA }) } }) | Out-Null

    Invoke-Case -Name 'no owners' -Expected 'deny' `
        -ResourceBody (New-GroupBody @()) -FetchResponses @() | Out-Null

    Invoke-Case -Name 'owner read fails (403)' -Expected 'deny' `
        -ResourceBody (New-GroupBody @("$graph/users/$userA", "$graph/users/$userB")) `
        -FetchResponses @(@{ relativePathUri = (Get-UsersReadPath @($userA, $userB)); code = 403
                             data = @{ error = @{ code = 'Authorization_RequestDenied' } } }) | Out-Null

    Invoke-Case -Name 'untagged group, one owner' -Expected 'compliant' `
        -ResourceBody (New-GroupBody @("$graph/users/$userA") -Description 'no tag here') -FetchResponses @() | Out-Null

    Write-Host "`nFull result of the first case. Look for the normalized request input (resource.owners@odata.bind):"
    $first | ConvertTo-Json -Depth 20
}
finally {
    if ($AuthMode -eq 'TerraformSp') { Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null }
}
