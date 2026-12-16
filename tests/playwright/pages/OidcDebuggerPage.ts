// ABOUTME: Page object for the workshop OIDC debugger (https://tenant.factorlabs.pl/oidcdebugger)
// ABOUTME: Pre-filled via ?data=<base64 JSON>; runs authorization code + PKCE and shows the tokens

import { Page, Locator, expect } from '@playwright/test';
import { IPageBase } from './IPageBase';

const PAGE_LOAD_TIMEOUT = 60000;

export class OidcDebuggerPage implements IPageBase {
  private readonly page: Page;
  private readonly link: string;
  readonly iptAuthorizationEndpoint: Locator;
  readonly iptClientId: Locator;
  readonly iptScope: Locator;
  readonly iptExtraParams: Locator;
  readonly btnAuthorize: Locator;
  readonly hdrTokenResponse: Locator;
  readonly checksResults: Locator;

  constructor(page: Page, link: string) {
    this.page = page;
    this.link = link;
    this.iptAuthorizationEndpoint = page.locator('#oidc-auth');
    this.iptClientId = page.locator('#oidc-client');
    this.iptScope = page.locator('#oidc-scope');
    this.iptExtraParams = page.locator('#oidc-extra');
    this.btnAuthorize = page.getByRole('button', { name: 'Authorize', exact: true });
    this.hdrTokenResponse = page.getByRole('heading', { name: 'Token response' });
    // First column of the PASS/FAIL checks table on /oidcdebugger/debug.
    this.checksResults = page.locator('table:has(th:text-is("Result")) tbody tr td:first-child');
  }

  async navigateToBaseAsync(): Promise<void> {
    await this.page.goto(this.link, { timeout: PAGE_LOAD_TIMEOUT });
  }

  async expectPrefilled(authorizationEndpoint: string, clientId: string): Promise<void> {
    await expect(this.iptAuthorizationEndpoint).toHaveValue(authorizationEndpoint);
    await expect(this.iptClientId).toHaveValue(clientId);
  }

  /** Query-string style; the debugger drops keys it sets itself (state, nonce, code_challenge...). */
  async setExtraParams(params: Record<string, string>): Promise<void> {
    await this.iptExtraParams.fill(new URLSearchParams(params).toString());
  }

  async authorize(): Promise<void> {
    await expect(this.btnAuthorize).toBeEnabled();
    await this.btnAuthorize.click();
  }

  async waitForCallback(timeout: number): Promise<void> {
    await this.page.waitForURL(/\/oidcdebugger\/debug/, { timeout });
    await expect(this.hdrTokenResponse).toBeVisible({ timeout });
  }

  async checkResults(): Promise<string[]> {
    return (await this.checksResults.allInnerTexts()).map((t) => t.trim());
  }
}
