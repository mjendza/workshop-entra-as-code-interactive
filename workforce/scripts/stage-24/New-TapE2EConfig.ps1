<#
.SYNOPSIS
    Stage 24 - Issue a Temporary Access Pass (TAP) for the E2E test user and write the
    config file the Playwright (Node.js) browser tests read.

.DESCRIPTION
    1. Reads the Terraform outputs in workforce/ (Stage 1 + Stage 24):
         tap_e2e_tenant_id, tap_e2e_user_principal_name, tap_e2e_user_object_id,
         tap_e2e_group_id, oidc_debugger_client_id
       Every value can be overridden with a parameter.
       Optional (Stage 21, for the app role PIM test): app_role_pim_client_id,
       app_role_pim_service_principal_object_id, app_role_pim_eligible_group_id.
    2. Connects to Microsoft Graph (-AuthMode):
         Auto (default)  TerraformSp when its credentials are available, otherwise Interactive.
         TerraformSp     App-only as the workshop Terraform SP, with the same credentials as
                         Terraform and the workforce validation tests:
                           ARM_CLIENT_ID / ARM_CLIENT_SECRET / ARM_TENANT_ID
                           (fallback WORKFORCE_SP_CLIENT_ID / WORKFORCE_SP_CLIENT_SECRET)
                         from the environment (e.g. `op run --env-file workforce/.env -- ...`)
                         or from workforce/.env, tests/validation/workforce/.env and
                         tests/peaster/.env. op:// values are read with the 1Password CLI
                         (`op read`) and never written to the environment.
         CertificateSp   App-only as the Stage 16 certificate SP.
         Interactive     Delegated sign-in (reuses a Connect-MgGraph session for the tenant).
       TerraformSp and CertificateSp use a dedicated, process-scoped Graph session
       (-ContextScope Process) that is disconnected at the end; your own Connect-MgGraph
       session and token cache are untouched.
    3. Makes sure the user is in scope of the TAP policy (Stage 19): the policy is enabled,
       includeTargets contains all_users or a group the user is a member of, and no
       excludeTargets group contains the user. Fails otherwise.
       With Stage 21 applied it also warns when the user is not in the AppRolePim Eligible group.
    4. Deletes the user's existing TAP (a user holds one at a time) and creates a new one.
    5. Writes tests/playwright/.auth/workforce-tap.json (git-ignored - it holds the pass).

    Graph permissions (application for the SPs, delegated for Interactive):
      UserAuthenticationMethod.ReadWrite.All  create/delete the TAP
      Policy.Read.All                         read the TAP policy
      GroupMember.Read.All                    checkMemberGroups for the scope check
      Application.Read.All                    (Stage 21 only) display name of the AppRolePim app
    A delegated caller also needs the Authentication Administrator role (or higher).

.EXAMPLE
    ./scripts/stage-24/New-TapE2EConfig.ps1

.EXAMPLE
    op run --env-file workforce/.env -- pwsh ./scripts/stage-24/New-TapE2EConfig.ps1 -AuthMode TerraformSp

.EXAMPLE
    ./scripts/stage-24/New-TapE2EConfig.ps1 -AuthMode Interactive -LifetimeInMinutes 30
#>
[CmdletBinding()]
param(
    [string] $TerraformDir = (Join-Path $PSScriptRoot '..\..\workforce'),

    [string] $OutputPath = (Join-Path $PSScriptRoot '..\..\tests\playwright\.auth\workforce-tap.json'),

    [string] $TenantId,
    [string] $UserPrincipalName,
    [string] $UserObjectId,
    [string] $GroupId,

    # Stage 1 OidcDebugger SSO app the test signs in to.
    [string] $ClientId,

    [string] $AppName = 'OidcDebugger SSO (Stage 1)',
    [string] $Scope = 'openid profile offline_access',
    [string] $OidcDebuggerUrl = 'https://tenant.factorlabs.pl/oidcdebugger',

    # Stage 21 AppRolePim app (optional; the stage-21 test skips without it).
    [string] $PimClientId,
    [string] $PimServicePrincipalId,
    [string] $PimEligibleGroupId,
    # Display name shown in PIM -> App Roles (Preview). Not set = read from Graph.
    [string] $PimAppName,

    # Not set = the policy default (Stage 19 default_lifetime_in_minutes).
    [ValidateRange(10, 43200)]
    [int] $LifetimeInMinutes,

    [ValidateSet('Auto', 'TerraformSp', 'CertificateSp', 'Interactive')]
    [string] $AuthMode = 'Auto',

    # .env files read for TerraformSp; a variable already set in the environment wins.
    [string[]] $EnvFile = @(
        (Join-Path $PSScriptRoot '..\..\workforce\.env'),
        (Join-Path $PSScriptRoot '..\..\tests\validation\workforce\.env'),
        (Join-Path $PSScriptRoot '..\..\tests\peaster\.env')
    ),

    [string] $CertPfxPassword = $(if ($env:CERT_PFX_PASSWORD) { $env:CERT_PFX_PASSWORD } else { 'Workshop123!' }),

    # Print the pass to the console as well.
    [switch] $ShowPass
)

$ErrorActionPreference = 'Stop'
$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path

# Same .env loading and op:// resolution as the workforce validation tests.
. (Join-Path $repoRoot 'tests\validation\workforce\WorkforceValidation.ps1')

function Get-TfOutputs([string] $dir) {
    if (-not (Get-Command terraform -ErrorAction SilentlyContinue)) {
        Write-Warning 'terraform is not on PATH - pass every value as a parameter.'
        return $null
    }
    Push-Location $dir
    try {
        $json = terraform output -json 2>$null
        if ($LASTEXITCODE -ne 0) { Write-Warning "terraform output failed in $dir"; return $null }
        return ($json -join "`n") | ConvertFrom-Json
    }
    finally { Pop-Location }
}

function Get-FirstEnvValue([string[]] $names) {
    foreach ($n in $names) {
        $v = [Environment]::GetEnvironmentVariable($n)
        if (-not [string]::IsNullOrWhiteSpace($v)) { return $v }
    }
    return $null
}

$tf = Get-TfOutputs (Resolve-Path $TerraformDir).Path

function Resolve-Value([string] $current, [string] $outputName, [string] $paramName) {
    if (-not [string]::IsNullOrWhiteSpace($current)) { return $current }
    if ($tf -and $tf.PSObject.Properties[$outputName]) { return [string] $tf.$outputName.value }
    throw "Missing $paramName. Apply Stage 1 + Stage 24 (terraform output '$outputName') or pass -$paramName."
}

$TenantId          = Resolve-Value $TenantId          'tap_e2e_tenant_id'           'TenantId'
$UserPrincipalName = Resolve-Value $UserPrincipalName 'tap_e2e_user_principal_name' 'UserPrincipalName'
$UserObjectId      = Resolve-Value $UserObjectId      'tap_e2e_user_object_id'      'UserObjectId'
$GroupId           = Resolve-Value $GroupId           'tap_e2e_group_id'            'GroupId'
$ClientId          = Resolve-Value $ClientId          'oidc_debugger_client_id'     'ClientId'

function Resolve-Optional([string] $current, [string] $outputName) {
    if (-not [string]::IsNullOrWhiteSpace($current)) { return $current }
    if ($tf -and $tf.PSObject.Properties[$outputName]) { return [string] $tf.$outputName.value }
    return $null
}

$PimClientId           = Resolve-Optional $PimClientId           'app_role_pim_client_id'
$PimServicePrincipalId = Resolve-Optional $PimServicePrincipalId 'app_role_pim_service_principal_object_id'
$PimEligibleGroupId    = Resolve-Optional $PimEligibleGroupId    'app_role_pim_eligible_group_id'

# --- Connect --------------------------------------------------------------------------------
if (-not (Get-Module -ListAvailable -Name Microsoft.Graph.Authentication)) {
    throw 'Install-Module Microsoft.Graph.Authentication -Scope CurrentUser'
}
Import-Module Microsoft.Graph.Authentication

$spClientIdNames = @('ARM_CLIENT_ID', 'WORKFORCE_SP_CLIENT_ID')
$spSecretNames   = @('ARM_CLIENT_SECRET', 'WORKFORCE_SP_CLIENT_SECRET')

if ($AuthMode -in 'Auto', 'TerraformSp') {
    Import-WorkforceValidationEnv -Path $EnvFile
    if ($AuthMode -eq 'Auto') {
        $AuthMode = if ((Get-FirstEnvValue $spClientIdNames) -and (Get-FirstEnvValue $spSecretNames)) { 'TerraformSp' } else { 'Interactive' }
    }
}

$dedicatedSession = $AuthMode -in 'TerraformSp', 'CertificateSp'
switch ($AuthMode) {
    'TerraformSp' {
        $spClientId = "$(Resolve-WorkforceSecretReference (Get-FirstEnvValue $spClientIdNames))".Trim()
        $spSecret   = Get-FirstEnvValue $spSecretNames
        if (-not $spClientId -or -not $spSecret) {
            throw 'TerraformSp needs ARM_CLIENT_ID and ARM_CLIENT_SECRET (or WORKFORCE_SP_CLIENT_ID / WORKFORCE_SP_CLIENT_SECRET) in the environment or in workforce/.env.'
        }
        $envTenant = "$(Resolve-WorkforceSecretReference (Get-FirstEnvValue @('ARM_TENANT_ID', 'AZURE_TENANT_ID')))".Trim()
        if ($envTenant -and $envTenant -ne $TenantId) {
            throw "ARM_TENANT_ID ($envTenant) is not the Stage 24 tenant ($TenantId)."
        }
        $secure = ConvertTo-SecureString -String (Resolve-WorkforceSecretReference $spSecret) -AsPlainText -Force
        Connect-MgGraph -TenantId $TenantId -ClientSecretCredential ([pscredential]::new($spClientId, $secure)) -ContextScope Process -NoWelcome
    }
    'CertificateSp' {
        $spClientId = if ($tf -and $tf.PSObject.Properties['sp_with_certificate_client_id']) { [string] $tf.sp_with_certificate_client_id.value }
        if (-not $spClientId) { throw "terraform output 'sp_with_certificate_client_id' not found - apply Stage 16 first." }
        $thumb = (Get-Content (Join-Path $repoRoot 'cert\cert.thumbprint.txt') -Raw).Trim()
        if (-not (Get-ChildItem Cert:\CurrentUser\My | Where-Object Thumbprint -eq $thumb)) {
            $securePfx = ConvertTo-SecureString $CertPfxPassword -AsPlainText -Force
            Import-PfxCertificate -FilePath (Join-Path $repoRoot 'cert\cert.pfx') -CertStoreLocation Cert:\CurrentUser\My -Password $securePfx | Out-Null
        }
        Connect-MgGraph -ClientId $spClientId -CertificateThumbprint $thumb -TenantId $TenantId -ContextScope Process -NoWelcome
    }
    'Interactive' {
        $scopes = @('UserAuthenticationMethod.ReadWrite.All', 'Policy.Read.All', 'GroupMember.Read.All')
        if ($PimClientId -and -not $PimAppName) { $scopes += 'Application.Read.All' }
        $ctx = Get-MgContext
        if (-not $ctx -or $ctx.TenantId -ne $TenantId -or ($ctx.AuthType -eq 'Delegated' -and @($scopes | Where-Object { $ctx.Scopes -notcontains $_ }).Count -gt 0)) {
            Connect-MgGraph -TenantId $TenantId -Scopes $scopes -NoWelcome
        }
    }
}
$ctx = Get-MgContext
Write-Host "Graph ($AuthMode): $($ctx.AuthType) as $(if ($ctx.Account) { $ctx.Account } else { $ctx.ClientId }) in $($ctx.TenantId)" -ForegroundColor DarkGray

try {
    # --- Make sure the user is in scope of the TAP policy -----------------------------------------
    $policy = Invoke-MgGraphRequest -Method GET -Uri 'https://graph.microsoft.com/v1.0/policies/authenticationMethodsPolicy/authenticationMethodConfigurations/temporaryAccessPass'
    if ($policy.state -ne 'enabled') {
        throw "The TAP policy is '$($policy.state)'. Apply Stage 19 (module Tenant_TapPolicy, state = enabled)."
    }

    $includeIds = @($policy.includeTargets | ForEach-Object { $_.id })
    $excludeIds = @($policy.excludeTargets | Where-Object { $_.targetType -eq 'group' } | ForEach-Object { $_.id })
    $groupIdsToCheck = @(@($includeIds) + @($excludeIds) + @($GroupId) + @($PimEligibleGroupId) | Where-Object { $_ -and $_ -ne 'all_users' } | Select-Object -Unique)

    # checkMemberGroups is transitive and accepts up to 20 ids per call.
    $memberOf = @()
    for ($i = 0; $i -lt $groupIdsToCheck.Count; $i += 20) {
        $chunk = @($groupIdsToCheck[$i..([Math]::Min($i + 19, $groupIdsToCheck.Count - 1))])
        $res = Invoke-MgGraphRequest -Method POST -Uri "https://graph.microsoft.com/v1.0/users/$UserObjectId/checkMemberGroups" `
            -Body (@{ groupIds = $chunk } | ConvertTo-Json) -ContentType 'application/json'
        $memberOf += @($res.value)
    }

    if ($memberOf -notcontains $GroupId) {
        throw "The user $UserPrincipalName is not a member of the Stage 24 group $GroupId. Run terraform apply."
    }
    $excludedBy = @($excludeIds | Where-Object { $memberOf -contains $_ })
    if ($excludedBy.Count -gt 0) {
        throw "The user is excluded from the TAP policy by group(s): $($excludedBy -join ', ')."
    }
    $includedBy = if ($includeIds -contains 'all_users') { 'all_users' } else { @($includeIds | Where-Object { $memberOf -contains $_ }) -join ', ' }
    if (-not $includedBy) {
        throw ("The user is not in scope of the TAP policy (includeTargets: $($includeIds -join ', ')). " +
               "Set Stage 19 include_target_group_id = module.TapE2E_User.group_id ($GroupId) or 'all_users' and apply.")
    }
    Write-Host "TAP policy: enabled, user in scope via $includedBy" -ForegroundColor Green

    # --- Stage 21 AppRolePim app (optional) ----------------------------------------------------------
    $pimApp = $null
    if ($PimClientId) {
        if ($PimEligibleGroupId -and $memberOf -notcontains $PimEligibleGroupId) {
            Write-Warning ("The user is not a member of the Stage 21 Eligible group $PimEligibleGroupId. " +
                "Set eligible_member_object_ids = [module.TapE2E_User.user_object_id] in module AppRolePim, or make the PIM assignments to the user directly.")
        }
        if (-not $PimAppName -or -not $PimServicePrincipalId) {
            try {
                $sp = Invoke-MgGraphRequest -Method GET -Uri "https://graph.microsoft.com/v1.0/servicePrincipals(appId='$PimClientId')?`$select=id,displayName"
                if (-not $PimAppName) { $PimAppName = $sp.displayName }
                if (-not $PimServicePrincipalId) { $PimServicePrincipalId = $sp.id }
            }
            catch {
                Write-Warning "Could not read the AppRolePim service principal ($($_.Exception.Message)). Pass -PimAppName or set STAGE21_APP_NAME for the test."
            }
        }
        $pimApp = [ordered] @{
            name                     = $PimAppName
            clientId                 = $PimClientId
            authorizationEndpoint    = "https://login.microsoftonline.com/$TenantId/oauth2/v2.0/authorize"
            scope                    = 'openid profile'
            oidcDebuggerUrl          = $OidcDebuggerUrl
            servicePrincipalObjectId = $PimServicePrincipalId
            eligibleGroupId          = $PimEligibleGroupId
        }
        Write-Host "Stage 21 AppRolePim app: $PimAppName ($PimClientId)" -ForegroundColor Green
    }

    # --- Issue the TAP -------------------------------------------------------------------------------
    $tapUri = "https://graph.microsoft.com/v1.0/users/$UserObjectId/authentication/temporaryAccessPassMethods"
    foreach ($m in @((Invoke-MgGraphRequest -Method GET -Uri $tapUri).value)) {
        Invoke-MgGraphRequest -Method DELETE -Uri "$tapUri/$($m.id)" | Out-Null
        Write-Host "Deleted the existing TAP $($m.id)" -ForegroundColor DarkGray
    }

    # isUsableOnce is left to the policy: asking for a reusable pass fails when the policy forces one-time use.
    $body = @{}
    if ($PSBoundParameters.ContainsKey('LifetimeInMinutes')) { $body.lifetimeInMinutes = $LifetimeInMinutes }

    $tap = $null
    for ($attempt = 1; -not $tap; $attempt++) {
        try {
            $tap = Invoke-MgGraphRequest -Method POST -Uri $tapUri -Body ($body | ConvertTo-Json) -ContentType 'application/json'
        }
        catch {
            # A freshly created user can take a moment to replicate.
            if ($attempt -ge 5 -or $_.Exception.Message -match 'Forbidden|Authorization_RequestDenied') { throw }
            Write-Warning "TAP creation failed (attempt $attempt): $($_.Exception.Message). Retrying in 10 s."
            Start-Sleep -Seconds 10
        }
    }

    # --- Write the config for the Playwright tests --------------------------------------------------
    $config = [ordered] @{
        generatedAt = (Get-Date).ToUniversalTime().ToString('o')
        tenantId    = $TenantId
        user        = [ordered] @{
            userPrincipalName = $UserPrincipalName
            objectId          = $UserObjectId
            groupId           = $GroupId
        }
        tap         = [ordered] @{
            id                  = $tap.id
            temporaryAccessPass = $tap.temporaryAccessPass
            startDateTime       = ([datetime] $tap.startDateTime).ToUniversalTime().ToString('o')
            lifetimeInMinutes   = $tap.lifetimeInMinutes
            isUsableOnce        = $tap.isUsableOnce
            usedAt              = $null
        }
        app         = [ordered] @{
            name                  = $AppName
            clientId              = $ClientId
            authorizationEndpoint = "https://login.microsoftonline.com/$TenantId/oauth2/v2.0/authorize"
            scope                 = $Scope
            oidcDebuggerUrl       = $OidcDebuggerUrl
        }
        pimApp      = $pimApp
    }

    $outDir = Split-Path -Parent $OutputPath
    if (-not (Test-Path $outDir)) { New-Item -ItemType Directory -Path $outDir | Out-Null }
    $config | ConvertTo-Json -Depth 5 | Set-Content -Path $OutputPath -Encoding utf8

    $resolved = (Resolve-Path $OutputPath).Path
    Write-Host "TAP for $UserPrincipalName - lifetime $($tap.lifetimeInMinutes) min, usable once: $($tap.isUsableOnce)" -ForegroundColor Green
    Write-Host "Config written to $resolved (git-ignored, contains the pass)" -ForegroundColor Green
    if ($ShowPass) { Write-Host "TAP: $($tap.temporaryAccessPass)" -ForegroundColor Yellow }
}
finally {
    if ($dedicatedSession) { Disconnect-MgGraph -ErrorAction SilentlyContinue | Out-Null }
}
