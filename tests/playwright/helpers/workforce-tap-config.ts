// ABOUTME: Loads the TAP config written by scripts/stage-24/New-TapE2EConfig.ps1
// ABOUTME: Builds the tenant.factorlabs.pl OIDC debugger link and marks a one-time TAP as used

import * as fs from 'node:fs';
import * as path from 'node:path';

export interface OidcApp {
  name: string;
  clientId: string;
  authorizationEndpoint: string;
  scope: string;
  oidcDebuggerUrl: string;
}

/** Stage 21 AppRolePim app; null when Stage 21 was not applied when the TAP was issued. */
export interface PimApp extends OidcApp {
  servicePrincipalObjectId: string;
  eligibleGroupId: string;
}

export interface WorkforceTapConfig {
  generatedAt: string;
  tenantId: string;
  user: {
    userPrincipalName: string;
    objectId: string;
    groupId: string;
  };
  tap: {
    id: string;
    temporaryAccessPass: string;
    startDateTime: string;
    lifetimeInMinutes: number;
    isUsableOnce: boolean;
    usedAt: string | null;
  };
  app: OidcApp;
  pimApp?: PimApp | null;
}

export type TapConfigResult =
  | { config: WorkforceTapConfig; skipReason?: undefined }
  | { config?: undefined; skipReason: string };

export function tapConfigPath(): string {
  return path.resolve(process.env.TAP_CONFIG_PATH || '.auth/workforce-tap.json');
}

function readJson(file: string): WorkforceTapConfig {
  // Windows PowerShell 5.1 writes UTF-8 with a BOM, which JSON.parse rejects.
  return JSON.parse(fs.readFileSync(file, 'utf8').replace(/^\uFEFF/, '')) as WorkforceTapConfig;
}

/** Returns the config, or a reason to skip (missing, expired or already used TAP). */
export function loadTapConfig(now: Date = new Date()): TapConfigResult {
  const file = tapConfigPath();
  if (!fs.existsSync(file)) {
    return { skipReason: `No TAP config at ${file}. Run: npm run tap` };
  }
  const config = readJson(file);
  const missing = [
    ['tenantId', config.tenantId],
    ['user.userPrincipalName', config.user?.userPrincipalName],
    ['tap.temporaryAccessPass', config.tap?.temporaryAccessPass],
    ['app.clientId', config.app?.clientId],
  ].filter(([, v]) => !v).map(([k]) => k);
  if (missing.length > 0) {
    return { skipReason: `TAP config ${file} is missing: ${missing.join(', ')}. Run: npm run tap` };
  }
  if (config.tap.isUsableOnce && config.tap.usedAt) {
    return { skipReason: `The one-time TAP was already used at ${config.tap.usedAt}. Run: npm run tap` };
  }
  const expires = new Date(new Date(config.tap.startDateTime).getTime() + config.tap.lifetimeInMinutes * 60000);
  if (expires <= now) {
    return { skipReason: `The TAP expired at ${expires.toISOString()}. Run: npm run tap` };
  }
  return { config };
}

/** Records that the pass was submitted, so the next run skips with a clear reason instead of failing. */
export function markTapUsed(config: WorkforceTapConfig, when: Date = new Date()): void {
  const file = tapConfigPath();
  const current = readJson(file);
  if (current.tap.id !== config.tap.id) {
    return; // a newer TAP was written meanwhile
  }
  current.tap.usedAt = when.toISOString();
  fs.writeFileSync(file, JSON.stringify(current, null, 2));
}

/**
 * Same format as the sso_app module output `oidc_debugger_link` and
 * doc/external-05/New-SpaConfigBase64.ps1: <debugger>?data=<url-encoded base64 JSON>.
 */
export function buildOidcDebuggerLink(config: WorkforceTapConfig, app: OidcApp = config.app): string {
  const json = JSON.stringify({
    name: app.name,
    authorizationEndpoint: app.authorizationEndpoint,
    clientId: app.clientId,
    scope: app.scope,
  });
  const base64 = Buffer.from(json, 'utf8').toString('base64');
  return `${app.oidcDebuggerUrl.replace(/\/+$/, '')}?data=${encodeURIComponent(base64)}`;
}
