// ABOUTME: Stage 04 E2E - the Stage 24 TAP user signs in to the Stage 1 OidcDebugger SSO app via tenant.factorlabs.pl/oidcdebugger
// ABOUTME: Asserts the Conditional Access result (STAGE04_EXPECT=allowed|blocked) of the Stage 4 location policy

import { test, expect } from '@playwright/test';
import { OidcDebuggerPage } from '../../pages/OidcDebuggerPage';
import { EntraSignInPage, SignInOutcome } from '../../pages/EntraSignInPage';
import { buildOidcDebuggerLink, loadTapConfig, markTapUsed } from '../../helpers/workforce-tap-config';
import { waitForTokenResponse } from '../../helpers/token-extensions';
import { reportLandingUrl, reportRun, reportToken } from '../../helpers/run-report';

type Expectation = 'allowed' | 'blocked';

const CA_BLOCK_CODE = '53003';
const SIGN_IN_TIMEOUT = 90000;

// What to do when Entra stops the sign-in with one of these codes.
const AADSTS_HINTS: Record<string, string> = {
  '50011': 'Redirect URI mismatch: add spa_uri = ["https://tenant.factorlabs.pl/oidcdebugger/debug"] to module OidcDebugger_SSO (Stage 1) and apply.',
  '53003': 'Blocked by Conditional Access (Stage 4): the runner is outside the trusted IP ranges / countries. Expected? Set STAGE04_EXPECT=blocked.',
  '65001': 'No consent for the app: apply Stage 24 (consent_clients) or grant admin consent for the OidcDebugger SSO app.',
  '700016': 'Unknown client ID: apply Stage 1 and regenerate the config (npm run tap).',
};

function describeOutcome(outcome: SignInOutcome): string {
  if (outcome.kind === 'left-entra') return `left Entra to ${outcome.url}`;
  const hint = outcome.code ? AADSTS_HINTS[outcome.code] : undefined;
  return `Entra error ${outcome.code ? `AADSTS${outcome.code}` : '(no code)'}: ${outcome.message}${hint ? `\nHint: ${hint}` : ''}`;
}

const expectation = (process.env.STAGE04_EXPECT || 'allowed').toLowerCase() as Expectation;
if (!['allowed', 'blocked'].includes(expectation)) {
  throw new Error(`STAGE04_EXPECT must be 'allowed' or 'blocked', got '${process.env.STAGE04_EXPECT}'`);
}

test.describe.configure({ mode: 'serial' });

test.describe('Stage 04 - Conditional Access on the OidcDebugger SSO app (Stage 24 TAP user)', () => {
  const loaded = loadTapConfig();
  test.skip(!loaded.config, loaded.skipReason ?? '');

  test.afterEach(async ({ page }, testInfo) => {
    if (testInfo.status !== testInfo.expectedStatus && !page.isClosed()) {
      await reportLandingUrl(testInfo, 'on failure', page);
    }
  });

  test(`TAP user signs in to the OidcDebugger SSO app - expected CA result: ${expectation}`, async ({ page }, testInfo) => {
    const config = loaded.config!;
    const upn = config.user.userPrincipalName;
    const link = buildOidcDebuggerLink(config);
    const tapExpires = new Date(new Date(config.tap.startDateTime).getTime() + config.tap.lifetimeInMinutes * 60000);

    await reportRun(testInfo, 'stage-04', {
      'debugger link': link,
      client_id: config.app.clientId,
      tenant: config.tenantId,
      user: upn,
      'user group': config.user.groupId,
      'TAP expires': tapExpires.toISOString(),
      'expected CA result': expectation,
    });

    // 1. The debugger is pre-filled from ?data= with the Stage 1 app (same link format as the Terraform output).
    const debuggerPage = new OidcDebuggerPage(page, link);
    await debuggerPage.navigateToBaseAsync();
    await debuggerPage.expectPrefilled(config.app.authorizationEndpoint, config.app.clientId);
    await debuggerPage.setExtraParams({ prompt: 'login', login_hint: upn });

    // 2. The debugger redeems the code in the browser; catch the token response on the wire.
    const tokenResponse = waitForTokenResponse(page, SIGN_IN_TIMEOUT + 60000);
    tokenResponse.catch(() => undefined); // never awaited when the sign-in is blocked

    await debuggerPage.authorize();
    await page.waitForURL(/login\.microsoftonline\.com/, { timeout: 60000 });

    // 3. Sign in with the Temporary Access Pass.
    const signIn = new EntraSignInPage(page);
    let outcome: SignInOutcome;
    try {
      outcome = await signIn.signInWithTap(upn, config.tap.temporaryAccessPass, SIGN_IN_TIMEOUT);
    } finally {
      if (signIn.tapSubmitted) markTapUsed(config);
    }
    testInfo.annotations.push({ type: 'stage-04: sign-in outcome', description: describeOutcome(outcome) });

    if (expectation === 'blocked') {
      expect(outcome.kind, `Expected the Stage 4 policy to block the sign-in, but it ${describeOutcome(outcome)}`).toBe('entra-error');
      expect(outcome.kind === 'entra-error' ? outcome.code : null, describeOutcome(outcome)).toBe(CA_BLOCK_CODE);
      return;
    }

    expect(outcome.kind, describeOutcome(outcome)).toBe('left-entra');

    // 4. Tokens: issued for the Stage 1 app, in the workshop tenant, to the Stage 24 user.
    const tokens = await tokenResponse;
    expect(tokens.status, `Token request failed: ${tokens.error} ${tokens.errorDescription}`).toBe(200);
    expect(tokens.idToken, 'The token response has no id_token').toBeDefined();
    const id = tokens.idToken!.payload;
    await reportToken(testInfo, 'id_token', tokens.idToken!);
    expect(id.aud).toBe(config.app.clientId);
    expect(id.tid).toBe(config.tenantId);
    expect(id.oid).toBe(config.user.objectId);
    expect(String(id.preferred_username).toLowerCase()).toBe(upn.toLowerCase());

    // 5. The debugger's own checks (state, nonce, aud, exp, signature...) report no FAIL.
    await debuggerPage.waitForCallback(30000);
    const results = await debuggerPage.checkResults();
    testInfo.annotations.push({ type: 'stage-04: debugger checks', description: results.join(', ') });
    expect(results.length).toBeGreaterThan(0);
    expect(results).not.toContain('FAIL');
  });
});
