<#
.SYNOPSIS
    Reviews the .env files and checks that every file of a tenant uses the same credentials.

.DESCRIPTION
    Two groups are checked independently:
      workforce        - workforce/.env, tests/validation/workforce/.env, tests/peaster/.env (ARM_*)
      external_tenant  - external_tenant/.env, tests/peaster/.env (EXTERNAL_*)

    For each group the tenant id, client id and client secret must be identical in every file
    that defines them. 1Password secret references (op://<vault>/<item>/<field>) are compared
    as references and must all point to the same 1Password item. Literal values are compared
    directly. When a group mixes references and literals (or different references), run with
    -Resolve to resolve the references with `op read` (1Password CLI) and compare the real values.

    The workforce and external tenant ids must differ.
    Values are never printed: GUIDs are shortened and secrets are shown as a SHA-256 fingerprint.

.PARAMETER Resolve
    Resolve op:// references with the 1Password CLI (`op read`) and compare resolved values.
    Set OP_ACCOUNT if you have several 1Password accounts.

.EXAMPLE
    ./Review-EnvCredentials.ps1
.EXAMPLE
    ./Review-EnvCredentials.ps1 -Resolve

.NOTES
    Exit code: 0 = consistent, 1 = mismatch found.
#>
[CmdletBinding()]
param(
    [switch]$Resolve
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Role -> variable names, per file, per group. Add files/variables here.
$Groups = [ordered]@{
    workforce       = @(
        @{ Path = 'workforce/.env';                  Tenant = 'ARM_TENANT_ID';                         ClientId = 'ARM_CLIENT_ID';            Secret = 'ARM_CLIENT_SECRET' }
        @{ Path = 'tests/validation/workforce/.env'; Tenant = 'ARM_TENANT_ID';                         ClientId = 'WORKFORCE_SP_CLIENT_ID';   Secret = 'WORKFORCE_SP_CLIENT_SECRET' }
        @{ Path = 'tests/peaster/.env';              Tenant = 'ARM_TENANT_ID', 'AZURE_TENANT_ID' }
    )
    external_tenant = @(
        @{ Path = 'external_tenant/.env';            Tenant = 'ARM_TENANT_ID';                         ClientId = 'ARM_CLIENT_ID';            Secret = 'ARM_CLIENT_SECRET' }
        @{ Path = 'tests/peaster/.env';              Tenant = 'EXTERNAL_TENANT_ID', 'EXTERNAL_GRAPH_TENANT_ID'; ClientId = 'EXTERNAL_GRAPH_CLIENT_ID'; Secret = 'EXTERNAL_GRAPH_CLIENT_SECRET' }
    )
}
$Roles = 'Tenant', 'ClientId', 'Secret'

$script:Failures = 0
$script:Warnings = 0
$script:OpCache = @{}

function Write-Result([string]$Level, [string]$Message) {
    switch ($Level) {
        'OK'   { Write-Host "  [OK]   $Message" -ForegroundColor Green }
        'WARN' { Write-Host "  [WARN] $Message" -ForegroundColor Yellow; $script:Warnings++ }
        'FAIL' { Write-Host "  [FAIL] $Message" -ForegroundColor Red; $script:Failures++ }
        default { Write-Host "         $Message" -ForegroundColor DarkGray }
    }
}

function Read-DotEnv([string]$Path) {
    $vars = @{}
    foreach ($line in Get-Content -LiteralPath $Path) {
        if ($line -notmatch '^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*?)\s*$') { continue }
        $name, $value = $Matches[1], $Matches[2]
        if ($value -match '^"(.*)"$' -or $value -match "^'(.*)'$") {
            $value = $Matches[1]
        } else {
            $value = ($value -replace '\s+#.*$', '').Trim()
        }
        $vars[$name] = $value
    }
    $vars
}

function Test-OpReference([string]$Value) { $Value -match '^op://' }

# op://vault/item/[section/]field -> vault/item
function Get-OpItem([string]$Reference) {
    $parts = $Reference.Substring(5).Split('/')
    if ($parts.Count -ge 2) { "$($parts[0])/$($parts[1])".ToLowerInvariant() } else { $Reference }
}

function Resolve-OpReference([string]$Reference) {
    if (-not $script:OpCache.ContainsKey($Reference)) {
        $out = & op read --no-newline $Reference 2>&1
        if ($LASTEXITCODE -ne 0) { throw "op read '$Reference' failed: $out" }
        $script:OpCache[$Reference] = "$out".Trim()
    }
    $script:OpCache[$Reference]
}

function Format-Masked([string]$Role, [string]$Value) {
    if (Test-OpReference $Value) { return $Value }
    if ($Role -eq 'Secret') {
        $sha = [System.Security.Cryptography.SHA256]::Create()
        $hash = -join ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($Value))[0..3] | ForEach-Object { $_.ToString('x2') })
        return "<secret sha256:$hash>"
    }
    if ($Value.Length -gt 8) { return "$($Value.Substring(0, 8))...<len $($Value.Length)>" }
    $Value
}

function Get-ComparableValue([string]$Role, [string]$Value) {
    if ($Role -eq 'Secret') { $Value } else { $Value.ToLowerInvariant() }
}

if ($Resolve -and -not (Get-Command op -ErrorAction SilentlyContinue)) {
    throw "-Resolve needs the 1Password CLI ('op') on PATH."
}

$root = $PSScriptRoot
$groupTenants = @{}

foreach ($groupName in $Groups.Keys) {
    Write-Host "`n=== $groupName ===" -ForegroundColor Cyan

    # Collect (file, variable, role, value)
    $entries = New-Object System.Collections.Generic.List[object]
    foreach ($source in $Groups[$groupName]) {
        $full = Join-Path $root $source.Path
        if (-not (Test-Path -LiteralPath $full)) {
            Write-Result 'INFO' "$($source.Path) not found - skipped"
            continue
        }
        $vars = Read-DotEnv $full
        foreach ($role in $Roles) {
            if (-not $source.ContainsKey($role)) { continue }
            foreach ($name in @($source[$role])) {
                if ($vars.ContainsKey($name) -and $vars[$name]) {
                    $entries.Add([pscustomobject]@{ File = $source.Path; Name = $name; Role = $role; Value = $vars[$name] })
                }
            }
        }
    }

    if ($entries.Count -eq 0) {
        Write-Result 'WARN' 'no credentials found in any file of this group'
        continue
    }

    # All op:// references of a group should point to the same 1Password item
    $items = @($entries | Where-Object { Test-OpReference $_.Value } | ForEach-Object { Get-OpItem $_.Value } | Sort-Object -Unique)
    if ($items.Count -gt 1) {
        Write-Result 'FAIL' "1Password references point to different items: $($items -join ', ')"
    } elseif ($items.Count -eq 1) {
        Write-Result 'OK' "all 1Password references use item '$($items[0])'"
    }

    foreach ($role in $Roles) {
        $roleEntries = @($entries | Where-Object Role -eq $role)
        if ($roleEntries.Count -eq 0) { continue }

        foreach ($e in $roleEntries) { Write-Result 'INFO' ('{0,-8} {1,-32} {2,-30} {3}' -f $role, $e.File, $e.Name, (Format-Masked $role $e.Value)) }

        if ($Resolve) {
            $resolved = @(foreach ($e in $roleEntries) {
                $v = if (Test-OpReference $e.Value) { Resolve-OpReference $e.Value } else { $e.Value }
                Get-ComparableValue $role $v
            })
            $distinct = @($resolved | Sort-Object -Unique -CaseSensitive)
            if ($distinct.Count -eq 1) {
                Write-Result 'OK' "$role identical in $($roleEntries.Count) place(s) (resolved)"
                if ($role -eq 'Tenant') { $groupTenants[$groupName] = $distinct[0] }
            } else {
                Write-Result 'FAIL' "$role differs after resolving ($($distinct.Count) distinct values)"
            }
            continue
        }

        $distinct = @($roleEntries | ForEach-Object { Get-ComparableValue $role $_.Value } | Sort-Object -Unique -CaseSensitive)
        $refs = @($distinct | Where-Object { Test-OpReference $_ })
        if ($distinct.Count -eq 1) {
            Write-Result 'OK' "$role identical in $($roleEntries.Count) place(s)"
            if ($role -eq 'Tenant' -and -not (Test-OpReference $distinct[0])) { $groupTenants[$groupName] = $distinct[0] }
        } elseif ($refs.Count -eq $distinct.Count -or $refs.Count -eq 0) {
            # Only references, or only literals, and they differ
            $what = if ($refs.Count -eq 0) { 'literal values' } else { '1Password references' }
            Write-Result 'FAIL' "$role differs ($($distinct.Count) distinct $what)"
        } else {
            Write-Result 'WARN' "$role mixes 1Password references and literal values - rerun with -Resolve to compare"
        }
    }
}

if ($groupTenants.Contains('workforce') -and $groupTenants.Contains('external_tenant')) {
    Write-Host "`n=== cross-group ===" -ForegroundColor Cyan
    if ($groupTenants['workforce'] -eq $groupTenants['external_tenant']) {
        Write-Result 'FAIL' 'workforce and external_tenant use the same tenant id'
    } else {
        Write-Result 'OK' 'workforce and external_tenant tenant ids differ'
    }
}

Write-Host ''
if ($script:Failures -gt 0) {
    Write-Host "Review FAILED: $($script:Failures) failure(s), $($script:Warnings) warning(s)." -ForegroundColor Red
    exit 1
}
Write-Host "Review passed with $($script:Warnings) warning(s)." -ForegroundColor Green
exit 0
