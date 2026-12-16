// ABOUTME: Stage 21 E2E - the Stage 24 TAP user's app role PIM assignments on the AppRolePim app, in ONE browser session
// ABOUTME: Active role is in the ID token, eligible role is not; activate it in PIM (Entra admin center), then a new SSO token has both

import { test, expect, Browser, BrowserContext, Page, TestInfo } from '@playwright/test';
import { OidcDebuggerPage } from '../../pages/OidcDebuggerPage';
import { EntraSignInPage, SignInOutcome } from '../../pages/EntraSignInPage';
import { PimAppRolesPage } from '../../pages/PimAppRolesPage';
import { buildOidcDebuggerLink, loadTapConfig, markTapUsed, PimApp, WorkforceTapConfig } from '../../helpers/workforce-tap-config';
import { JwtToken, waitForTokenResponse } from '../../helpers/token-extensions';
import { reportLandingUrl, reportRun, reportToken } from '../../helpers/run-report';

const SIGN_IN_TIMEOUT = 90000;

const activeRole = process.env.STAGE21_ACTIVE_ROLE || 'reader';
const eligibleRole = process.env.STAGE21_ELIGIBLE_ROLE || 'admin';
const justification = process.env.STAGE21_JUSTIFICATION || 'Workshop Stage 21 - Playwright E2E just-in-time activation';
// Activation can take a moment to reach the token service; a new token is requested this many times.
const tokenAttempts = Math.max(1, Number(process.env.STAGE21_TOKEN_ATTEMPTS || 4));

const AADSTS_HINTS: Record<string, string> = {
  '50011': 'Redirect URI mismatch: module AppRolePim (Stage 21) needs spa_uri "https://tenant.factorlabs.pl/oidcdebugger/debug".',
  '50105': 'The app requires assignment: the user has no app role assignment on AppRolePim (Stage 21 standing_role_value / Eligible group membership).',
  '53003': 'Blocked by Conditional Access (Stage 4). See the stage-04 test.',
  '65001': 'No consent for the app: add app_role_pim = module.AppRolePim.client_id to consent_clients of module TapE2E_User (Stage 24) and apply.',
  '700016': 'Unknown client ID: apply Stage 21 and regenerate the config (npm run tap).',
};

function describeOutcome(outcome: SignInOutcome): string {
  if (outcome.kind === 'left-entra') return `left Entra to ${outcome.url}`;
  const hint = outcome.code ? AADSTS_HINTS[outcome.code] : undefined;
  return `Entra error ${outcome.code ? `AADSTS${outcome.code}` : '(no code)'}: ${outcome.message}${hint ? `\nHint: ${hint}` : ''}`;
}

function rolesOf(token: JwtToken): string[] {
  const roles = token.payload.roles;
  return Array.isArray(roles) ? roles.map(String) : [];
}

/** STAGE21_APP_NAME / STAGE21_CLIENT_ID override the config (e.g. Stage 21 applied after npm run tap). */
function resolvePimApp(config: WorkforceTapConfig): PimApp | null {
  const clientId = process.env.STAGE21_CLIENT_ID || config.pimApp?.clientId;
  const name = process.env.STAGE21_APP_NAME || config.pimApp?.name;
  if (!clientId || !name) return null;
  return {
    servicePrincipalObjectId: '',
    eligibleGroupId: '',
    ...config.pimApp,
    name,
    clientId,
    authorizationEndpoint: config.pimApp?.authorizationEndpoint || `https://login.microsoftonline.com/${config.tenantId}/oauth2/v2.0/authorize`,
    scope: config.pimApp?.scope || 'openid profile',
    oidcDebuggerUrl: config.pimApp?.oidcDebuggerUrl || config.app.oidcDebuggerUrl,
  };
}

test.describe.configure({ mode: 'serial' });

test.describe('Stage 21 - App role PIM: active + eligible assignment, just-in-time activation (Stage 24 TAP user)', () => {
  const loaded = loadTapConfig();
  test.skip(!loaded.config, loaded.skipReason ?? '');
  const pimApp = loaded.config ? resolvePimApp(loaded.config) : null;
  test.skip(!!loaded.config && !pimApp,
    'No Stage 21 AppRolePim app in the TAP config. Apply Stage 21 and run npm run tap, or set STAGE21_CLIENT_ID + STAGE21_APP_NAME.');

  // One context for every test: the TAP is used once, later steps ride on the Entra session.
  let context: BrowserContext;
  let page: Page;

  test.beforeAll(async ({ browser }: { browser: Browser }) => {
    context = await browser.newContext({ locale: 'en-US' });
    page = await context.newPage();
  });

  test.afterAll(async () => {
    await context?.close();
  });

  test.afterEach(async ({}, testInfo) => {
    if (testInfo.status !== testInfo.expectedStatus && page && !page.isClosed()) {
      await reportLandingUrl(testInfo, 'on failure', page);
      await testInfo.attach('on failure - screenshot', { body: await page.screenshot({ fullPage: true }), contentType: 'image/png' });
    }
  });

  /** Runs the debugger (auth code + PKCE) for the AppRolePim app; TAP on the first call, SSO afterwards. */
  async function acquireIdToken(testInfo: TestInfo, label: string, withTap: boolean): Promise<JwtToken> {
    const config = loaded.config!;
    const upn = config.user.userPrincipalName;
    const debuggerPage = new OidcDebuggerPage(page, buildOidcDebuggerLink(config, pimApp!));
    await debuggerPage.navigateToBaseAsync();
    await debuggerPage.expectPrefilled(pimApp!.authorizationEndpoint, pimApp!.clientId);
    await debuggerPage.setExtraParams(withTap ? { prompt: 'login', login_hint: upn } : { login_hint: upn });

    const tokenResponse = waitForTokenResponse(page, SIGN_IN_TIMEOUT + 60000);
    tokenResponse.catch(() => undefined); // never awaited when the sign-in fails

    await debuggerPage.authorize();
    // With SSO, Entra can answer the authorize request straight back to /debug.
    await page.waitForURL(/login\.microsoftonline\.com|\/oidcdebugger\/debug/, { timeout: 60000 });

    const signIn = new EntraSignInPage(page);
    let outcome: SignInOutcome;
    if (withTap) {
      try {
        outcome = await signIn.signInWithTap(upn, config.tap.temporaryAccessPass, SIGN_IN_TIMEOUT);
      } finally {
        if (signIn.tapSubmitted) markTapUsed(config);
      }
    } else {
      outcome = await signIn.continueWithSso(upn, SIGN_IN_TIMEOUT);
    }
    testInfo.annotations.push({ type: `${label}: sign-in outcome`, description: describeOutcome(outcome) });
    expect(outcome.kind, describeOutcome(outcome)).toBe('left-entra');

    const tokens = await tokenResponse;
    expect(tokens.status, `Token request failed: ${tokens.error} ${tokens.errorDescription}`).toBe(200);
    expect(tokens.idToken, 'The token response has no id_token').toBeDefined();
    const id = tokens.idToken!;
    await reportToken(testInfo, label, id);
    testInfo.annotations.push({ type: `${label}: roles`, description: JSON.stringify(rolesOf(id)) });

    expect(id.payload.aud).toBe(pimApp!.clientId);
    expect(id.payload.tid).toBe(config.tenantId);
    expect(id.payload.oid).toBe(config.user.objectId);

    await debuggerPage.waitForCallback(30000);
    expect(await debuggerPage.checkResults()).not.toContain('FAIL');
    return id;
  }

  test(`active assignment: '${activeRole}' is in the ID token, eligible '${eligibleRole}' is not`, async ({}, testInfo) => {
    const config = loaded.config!;
    await reportRun(testInfo, 'stage-21', {
      'debugger link': buildOidcDebuggerLink(config, pimApp!),
      app: pimApp!.name,
      client_id: pimApp!.clientId,
      tenant: config.tenantId,
      user: config.user.userPrincipalName,
      'active role': activeRole,
      'eligible role': eligibleRole,
    });

    const roles = rolesOf(await acquireIdToken(testInfo, 'before activation', true));
    expect(roles, `The standing (active) assignment '${activeRole}' must be in the roles claim.`).toContain(activeRole);
    expect(roles,
      `'${eligibleRole}' is already in the token: it is still activated from an earlier run, or assigned as active. ` +
      'Deactivate it in PIM (My roles -> Active assignments, at least 5 minutes after activation) or wait for its End time.',
    ).not.toContain(eligibleRole);
  });

  test(`eligible assignment: '${eligibleRole}' is listed in PIM and activates just-in-time`, async ({}, testInfo) => {
    const pim = new PimAppRolesPage(page, loaded.config!.user.userPrincipalName, process.env.STAGE21_PIM_URL);
    await pim.navigateToBaseAsync();
    await pim.openApplication(pimApp!.name);
    await pim.openMyRoles();

    await pim.openTab('Eligible assignments');
    const eligibleRow = await pim.findRoleRow(eligibleRole);
    await testInfo.attach('pim - eligible assignments', { body: await page.screenshot(), contentType: 'image/png' });
    expect(eligibleRow, `'${eligibleRole}' must be under My roles -> Eligible assignments (PIM eligible assignment, Stage 21 step 3).`).not.toBeNull();
    expect(await pim.findRoleRow(activeRole, 3000), `'${activeRole}' is a standing assignment and must not be eligible.`).toBeNull();

    const result = await pim.activate(eligibleRole, justification);
    await testInfo.attach('pim - after activation', { body: await page.screenshot(), contentType: 'image/png' });
    testInfo.annotations.push({ type: 'stage-21: activation', description: JSON.stringify(result) });
    expect(result.kind,
      result.kind === 'pending-approval'
        ? `The activation of '${eligibleRole}' waits for approval. Approve it, or turn off "Require approval to activate" in the role settings.`
        : result.kind === 'failed' ? result.message : '',
    ).toBe('activated');
  });

  test(`after activation: a new SSO token has '${activeRole}' and '${eligibleRole}'`, async ({}, testInfo) => {
    let roles: string[] = [];
    for (let attempt = 1; attempt <= tokenAttempts; attempt++) {
      roles = rolesOf(await acquireIdToken(testInfo, `after activation #${attempt}`, false));
      if (roles.includes(eligibleRole)) break;
      if (attempt < tokenAttempts) await page.waitForTimeout(30000);
    }
    expect(roles).toContain(activeRole);
    expect(roles, `'${eligibleRole}' is not in a new token after ${tokenAttempts} attempt(s).`).toContain(eligibleRole);
  });
});
