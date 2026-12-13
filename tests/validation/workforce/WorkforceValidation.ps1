<#
.SYNOPSIS
    Helpers for the workforce validation (Pester) tests.

.DESCRIPTION
    Dot-source in BOTH Pester phases (BeforeDiscovery and BeforeAll): variables set during
    discovery are not visible at run time, so each phase resolves its inputs again.
#>

<#
.SYNOPSIS
    Load KEY=VALUE pairs from .env files into the process environment.

.DESCRIPTION
    Files are read in order; a variable is only set when it is still unset/empty, so values
    already exported in the shell (or CI) and earlier files win. Lines starting with # are ignored
    and surrounding single/double quotes are stripped from values.
#>
function Import-WorkforceValidationEnv {
    [CmdletBinding()]
    param(
        [string[]] $Path = @(
            (Join-Path $PSScriptRoot '.env'),
            (Join-Path $PSScriptRoot '..\..\peaster\.env')
        )
    )

    foreach ($file in $Path) {
        if (-not (Test-Path -LiteralPath $file)) { continue }
        foreach ($line in Get-Content -LiteralPath $file) {
            if ($line -match '^\s*(#|$)') { continue }
            if ($line -notmatch '^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$') { continue }
            $name  = $Matches[1]
            $value = $Matches[2] -replace '^(["''])(.*)\1$', '$2'
            if ([string]::IsNullOrEmpty([Environment]::GetEnvironmentVariable($name))) {
                Set-Item -Path "env:$name" -Value $value
            }
        }
    }
}

<#
.SYNOPSIS
    Resolve a 1Password secret reference (op://vault/item/field) with the 1Password CLI.

.DESCRIPTION
    Any other value is returned unchanged. Uses `op read`, so the CLI must be signed in
    (1Password desktop app integration or `op signin`). Set OP_ACCOUNT when you have more than
    one 1Password account.
#>
function Resolve-WorkforceSecretReference {
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][string] $Value)

    if ($Value -notmatch '^\s*op://') { return $Value }
    $reference = $Value.Trim()

    if ($null -eq (Get-Command op -ErrorAction SilentlyContinue)) {
        throw "1Password CLI 'op' is not installed, but '$reference' is a 1Password reference (winget install AgileBits.1Password.CLI)."
    }

    $output = & op read --no-newline $reference 2>&1
    $stdout = @($output | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
    $stderr = @($output | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] })
    if ($LASTEXITCODE -ne 0) {
        $err = (($stderr | ForEach-Object { "$_" }) -join ' ').Trim().TrimEnd('.')
        throw "op read '$reference' failed (exit $LASTEXITCODE): $err. Check the reference (vault/item/field) and that the 1Password CLI is signed in (desktop app integration or 'op signin')."
    }
    return ($stdout | ForEach-Object { "$_" }) -join "`n"
}

<#
.SYNOPSIS
    Resolve the live inputs and list every reason the live tests can't run.

.OUTPUTS
    @{ ObjectId; TenantId; SkipReasons = string[] }
#>
function Resolve-WorkforceValidationInput {
    [CmdletBinding()]
    param()

    $reasons = [System.Collections.Generic.List[string]]::new()

    $objectId = $null
    $tenantId = $null
    try {
        $objectId = "$(Resolve-WorkforceSecretReference $env:WORKFORCE_SP_OBJECT_ID)".Trim()
        $tenantId = "$(Resolve-WorkforceSecretReference $env:ARM_TENANT_ID)".Trim()
        if (-not $tenantId) { $tenantId = "$(Resolve-WorkforceSecretReference $env:AZURE_TENANT_ID)".Trim() }
    } catch {
        $reasons.Add($_.Exception.Message)
    }

    if (-not $objectId) {
        $objectId = $null
        if ($reasons.Count -eq 0) {
            $reasons.Add('WORKFORCE_SP_OBJECT_ID is missing (set it in .env: Enterprise applications -> your Terraform SP -> Object ID, or an op:// reference)')
        }
    } elseif ($objectId -notmatch '^[0-9a-fA-F]{8}-([0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}$') {
        $reasons.Add("WORKFORCE_SP_OBJECT_ID is not a GUID: '$objectId'")
    }
    if (-not $tenantId) { $tenantId = $null }

    if ($null -eq (Get-Module -ListAvailable -Name Microsoft.Graph.Authentication)) {
        $reasons.Add('Microsoft.Graph.Authentication module is not installed (Install-Module Microsoft.Graph.Authentication)')
    }

    return @{
        ObjectId    = $objectId
        TenantId    = $tenantId
        SkipReasons = @($reasons)
    }
}

<#
.SYNOPSIS
    Ensure a Microsoft Graph connection that can read the Service Principal's app role assignments.

.DESCRIPTION
    In order:
      1. App-only with WORKFORCE_SP_CLIENT_ID / WORKFORCE_SP_CLIENT_SECRET, when both are set.
         Values may be 1Password references (op://...); the secret is read with `op read` just
         before Connect-MgGraph and is never written to the environment.
      2. Reuse an existing Connect-MgGraph context (same tenant when TenantId is known).
      3. Interactive delegated sign-in with the Application.Read.All scope.

    Returns $true when this function created the connection (caller should disconnect).
#>
function Connect-WorkforceValidationGraph {
    [CmdletBinding()]
    param(
        [string] $TenantId
    )

    $connectArgs = @{ NoWelcome = $true }
    if ($TenantId) { $connectArgs.TenantId = $TenantId }
    $ctx = Get-MgContext -ErrorAction SilentlyContinue

    if ($env:WORKFORCE_SP_CLIENT_ID -and $env:WORKFORCE_SP_CLIENT_SECRET) {
        if (-not $TenantId) { throw 'ARM_TENANT_ID is required for app-only sign-in with WORKFORCE_SP_CLIENT_ID / WORKFORCE_SP_CLIENT_SECRET.' }
        $clientId = "$(Resolve-WorkforceSecretReference $env:WORKFORCE_SP_CLIENT_ID)".Trim()
        if ($ctx -and $ctx.AuthType -eq 'AppOnly' -and $ctx.ClientId -eq $clientId -and $ctx.TenantId -eq $TenantId) {
            return $false
        }
        $secret = ConvertTo-SecureString -String (Resolve-WorkforceSecretReference $env:WORKFORCE_SP_CLIENT_SECRET) -AsPlainText -Force
        $connectArgs.ClientSecretCredential = [pscredential]::new($clientId, $secret)
    } elseif ($ctx -and (-not $TenantId -or $ctx.TenantId -eq $TenantId)) {
        return $false
    } else {
        $connectArgs.Scopes = @('Application.Read.All')
    }

    Connect-MgGraph @connectArgs | Out-Null
    return $true
}

function Invoke-WorkforceGraphGetAll {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $Uri)

    $items = [System.Collections.Generic.List[object]]::new()
    $next  = $Uri
    while ($next) {
        $page = Invoke-MgGraphRequest -Method GET -Uri $next -OutputType Hashtable
        foreach ($item in @($page['value'])) { if ($null -ne $item) { $items.Add($item) } }
        $next = $page['@odata.nextLink']
    }
    return , $items.ToArray()
}

<#
.SYNOPSIS
    Return the admin-consented Microsoft Graph application permissions of a Service Principal.

.DESCRIPTION
    Reads GET /servicePrincipals/{id}/appRoleAssignments (an assignment exists only after admin
    consent) and maps each Microsoft Graph appRoleId to its permission name (e.g.
    Policy.ReadWrite.ApplicationConfiguration) via the Microsoft Graph Service Principal's appRoles.

.OUTPUTS
    @{ DisplayName; AppId; Permissions = string[] }
#>
function Get-WorkforceSpGraphPermission {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string] $ObjectId)

    try {
        $sp = Invoke-MgGraphRequest -Method GET -OutputType Hashtable `
            -Uri "v1.0/servicePrincipals/$($ObjectId)?`$select=id,appId,displayName"
    } catch {
        throw ("Service Principal '$ObjectId' not found or not readable. Use the Enterprise application " +
               "(Service Principal) Object ID, not the App registration Object ID, and make sure the signed-in " +
               "identity can read applications (Application.Read.All). $($_.Exception.Message)")
    }

    $graphSp = Invoke-MgGraphRequest -Method GET -OutputType Hashtable `
        -Uri "v1.0/servicePrincipals(appId='00000003-0000-0000-c000-000000000000')?`$select=id,appRoles"

    $roleNames = @{}
    foreach ($role in @($graphSp['appRoles'])) { $roleNames[[string]$role['id']] = [string]$role['value'] }

    $assignments = Invoke-WorkforceGraphGetAll -Uri "v1.0/servicePrincipals/$ObjectId/appRoleAssignments?`$top=999"
    $permissions = @(
        $assignments |
            Where-Object { $_['resourceId'] -eq $graphSp['id'] } |
            ForEach-Object { $roleNames[[string]$_['appRoleId']] } |
            Where-Object { $_ } |
            Sort-Object -Unique
    )

    return @{
        DisplayName = $sp['displayName']
        AppId       = $sp['appId']
        Permissions = $permissions
    }
}
