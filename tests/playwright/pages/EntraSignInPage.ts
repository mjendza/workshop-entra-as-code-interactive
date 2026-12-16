// ABOUTME: Page object for the workforce Entra ID sign-in (login.microsoftonline.com) with a Temporary Access Pass
// ABOUTME: Walks username -> TAP -> interstitials (stay signed in, consent, skip registration) until it leaves Entra or errors
// ABOUTME: continueWithSso() reuses the session of an earlier TAP sign-in (account picker) and never submits a pass

import { Page, Locator } from '@playwright/test';
import { findEntraErrorCode } from '../helpers/run-report';

const ENTRA_HOSTS = /(^|\.)login\.microsoftonline\.com$|(^|\.)login\.microsoft\.com$|(^|\.)login\.live\.com$/;
const POLL_MS = 500;
const SSO_LOST = 'Entra asked for credentials again: the session of the earlier TAP sign-in was not reused (the one-time TAP is already consumed). Check sign-in frequency / Conditional Access session controls.';

export type SignInOutcome =
  | { kind: 'left-entra'; url: string }
  | { kind: 'entra-error'; code: string | null; message: string };

type State = 'pick-account' | 'username' | 'tap' | 'password' | 'kmsi' | 'consent' | 'interrupt' | 'error' | 'left' | 'unknown';

export class EntraSignInPage {
  /** True once the pass was submitted - a one-time TAP is consumed from then on. */
  tapSubmitted = false;
  private readonly page: Page;
  private readonly iptUsername: Locator;
  private readonly iptTap: Locator;
  private readonly iptPassword: Locator;
  private readonly lnkUseTap: Locator;
  private readonly btnPrimary: Locator;
  private readonly btnKmsiNo: Locator;
  private readonly txtKmsi: Locator;
  private readonly txtConsent: Locator;
  private readonly lnkSkip: Locator;
  private readonly txtInterrupt: Locator;
  private readonly txtError: Locator;
  private readonly txtPickAccount: Locator;

  constructor(page: Page) {
    this.page = page;
    this.iptUsername = page.locator('input[name="loginfmt"]');
    this.iptTap = page.locator('input[name="accesspass"]');
    this.iptPassword = page.locator('input[name="passwd"]');
    this.lnkUseTap = page.getByText(/Temporary Access Pass/i).and(page.locator('a, [role="link"], [role="button"], button'));
    this.btnPrimary = page.locator('#idSIButton9');
    this.btnKmsiNo = page.locator('#idBtn_Back');
    this.txtKmsi = page.locator('#KmsiCheckboxField, #KmsiDescription');
    this.txtConsent = page.getByText(/^Permissions requested$/);
    this.lnkSkip = page.getByRole('link', { name: /Skip for now|Ask later|Skip setup/i })
      .or(page.getByRole('button', { name: /Skip for now|Ask later|Skip setup/i }));
    this.txtInterrupt = page.getByText(/More information required|Let's keep your account secure/i);
    this.txtError = page.getByText(/You cannot access this right now|does not meet the criteria|AADSTS\d+|Error Code:/i);
    this.txtPickAccount = page.locator('#tilesHolder').or(page.getByText(/^Pick an account$/));
  }

  private accountTile(userPrincipalName: string): Locator {
    const name = new RegExp(userPrincipalName.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'i');
    return this.page.locator(`[data-test-id="${userPrincipalName}"]`)
      .or(this.page.getByRole('button', { name }))
      .or(this.page.getByRole('link', { name }));
  }

  private onEntra(): boolean {
    try {
      return ENTRA_HOSTS.test(new URL(this.page.url()).hostname);
    } catch {
      return true;
    }
  }

  private async visible(locator: Locator): Promise<boolean> {
    return locator.first().isVisible().catch(() => false);
  }

  private async detect(): Promise<State> {
    if (!this.onEntra()) return 'left';
    if (await this.visible(this.txtError)) return 'error';
    if (await this.visible(this.iptTap)) return 'tap';
    if (await this.visible(this.txtPickAccount)) return 'pick-account';
    if (await this.visible(this.iptUsername)) return 'username';
    if (await this.visible(this.txtKmsi)) return 'kmsi';
    if (await this.visible(this.txtConsent)) return 'consent';
    if (await this.visible(this.lnkSkip)) return 'interrupt';
    if (await this.visible(this.iptPassword)) return 'password';
    if (await this.visible(this.txtInterrupt)) return 'interrupt';
    return 'unknown';
  }

  /**
   * Polls until the page shows a known state that differs from `previous`. The same state is
   * returned again only after `sameStateGraceMs` (the page did not move on after our action).
   */
  private async nextState(previous: State | null, timeout: number, sameStateGraceMs: number): Promise<State> {
    const start = Date.now();
    let state: State = 'unknown';
    while (Date.now() - start < timeout) {
      state = await this.detect();
      if (state !== 'unknown' && (state !== previous || Date.now() - start >= sameStateGraceMs)) return state;
      await this.page.waitForTimeout(POLL_MS);
    }
    return state;
  }

  async signInWithTap(userPrincipalName: string, temporaryAccessPass: string, timeout = 90000): Promise<SignInOutcome> {
    return this.signIn(userPrincipalName, temporaryAccessPass, timeout);
  }

  /**
   * Finishes a sign-in that should ride on the Entra session of an earlier TAP sign-in in the same
   * browser context (picks the account, answers interstitials). A one-time TAP is already consumed,
   * so a pass prompt ends the walk with an error instead of a retry.
   */
  async continueWithSso(userPrincipalName: string, timeout = 60000): Promise<SignInOutcome> {
    return this.signIn(userPrincipalName, null, timeout);
  }

  private async signIn(userPrincipalName: string, temporaryAccessPass: string | null, timeout: number): Promise<SignInOutcome> {
    const deadline = Date.now() + timeout;
    const seen = new Map<State, number>();
    let previous: State | null = null;
    this.tapSubmitted = false;

    while (Date.now() < deadline) {
      const state = await this.nextState(previous, Math.max(1000, deadline - Date.now()), 15000);
      seen.set(state, (seen.get(state) ?? 0) + 1);
      if (state !== 'tap' && state !== 'left' && state !== 'error' && (seen.get(state) ?? 0) > 2) {
        return {
          kind: 'entra-error',
          code: findEntraErrorCode(await this.page.content()),
          message: `Sign-in is stuck on the '${state}' step: ${(await this.page.locator('[role="alert"], .alert-error, #usernameError').first().innerText().catch(() => '')).trim()}`,
        };
      }
      switch (state) {
        case 'left':
          return { kind: 'left-entra', url: this.page.url() };

        case 'error': {
          const message = (await this.txtError.first().innerText().catch(() => '')).trim();
          return { kind: 'entra-error', code: findEntraErrorCode(await this.page.content()), message };
        }

        case 'pick-account': {
          const tile = this.accountTile(userPrincipalName);
          if (!(await this.visible(tile))) {
            return { kind: 'entra-error', code: null, message: `The account picker does not list ${userPrincipalName}.` };
          }
          await tile.first().click();
          break;
        }

        case 'username':
          await this.iptUsername.fill(userPrincipalName);
          await this.btnPrimary.click();
          break;

        case 'tap':
          if (temporaryAccessPass === null) {
            return { kind: 'entra-error', code: null, message: SSO_LOST };
          }
          if (this.tapSubmitted) {
            const message = (await this.page.locator('#accessPassError, [role="alert"]').first().innerText().catch(() => '')).trim();
            return { kind: 'entra-error', code: findEntraErrorCode(await this.page.content()), message: message || 'The Temporary Access Pass was rejected.' };
          }
          await this.iptTap.fill(temporaryAccessPass);
          await this.btnPrimary.click();
          this.tapSubmitted = true;
          break;

        case 'password':
          // Entra asks for the TAP first when the user holds a valid one; offer the switch if it is there.
          if (temporaryAccessPass === null) {
            return { kind: 'entra-error', code: null, message: SSO_LOST };
          }
          if (await this.visible(this.lnkUseTap)) {
            await this.lnkUseTap.first().click();
            break;
          }
          return {
            kind: 'entra-error',
            code: null,
            message: 'Entra asked for a password instead of the Temporary Access Pass. Check that the TAP is valid and the user is in scope of the TAP policy (npm run tap).',
          };

        case 'kmsi':
          await this.btnKmsiNo.click();
          break;

        case 'consent':
          // Stage 24 grants the user's consent in Terraform; accept if the prompt shows anyway.
          await this.btnPrimary.click();
          break;

        case 'interrupt':
          if (await this.visible(this.lnkSkip)) {
            await this.lnkSkip.first().click();
            break;
          }
          return {
            kind: 'entra-error',
            code: null,
            message: 'Entra requires security info registration (no "Skip for now"). Check registration campaigns / CA policies for the test user.',
          };

        default:
          return {
            kind: 'entra-error',
            code: findEntraErrorCode(await this.page.content()),
            message: `Unrecognised sign-in page: ${await this.page.title().catch(() => '')}`,
          };
      }
      previous = state;
    }
    return { kind: 'entra-error', code: null, message: `Sign-in did not finish within ${timeout} ms.` };
  }
}
