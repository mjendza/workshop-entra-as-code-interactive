// ABOUTME: Page object for Entra admin center -> ID Governance -> PIM -> App Roles (Preview) -> <app> -> My roles
// ABOUTME: Lists eligible / active app role assignments and self-activates an eligible role (no public API in the preview)

import { Page, Frame, Locator } from '@playwright/test';
import { EntraSignInPage, SignInOutcome } from './EntraSignInPage';
import { IPageBase } from './IPageBase';

const LOGIN_HOSTS = /(^|\.)login\.microsoftonline\.com$|(^|\.)login\.microsoft\.com$|(^|\.)login\.live\.com$/;
export const PIM_QUICK_START_URL = 'https://entra.microsoft.com/#view/Microsoft_Azure_PIMCommon/CommonMenuBlade/~/quickStart';
const POLL_MS = 500;
const STEP_TIMEOUT = 60000;

export type ActivationResult =
  | { kind: 'activated' }
  | { kind: 'pending-approval' }
  | { kind: 'failed'; message: string };

export type AssignmentTab = 'Eligible assignments' | 'Active assignments';

function escapeRegex(text: string): string {
  return text.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
}

function onLoginHost(url: string): boolean {
  try {
    return LOGIN_HOSTS.test(new URL(url).hostname);
  } catch {
    return false;
  }
}

export class PimAppRolesPage implements IPageBase {
  private readonly page: Page;
  private readonly userPrincipalName: string;
  private readonly startUrl: string;
  /** Set when startUrl already points at the application's PIM blade (STAGE21_PIM_URL). */
  private readonly startsOnApplication: boolean;

  constructor(page: Page, userPrincipalName: string, startUrl?: string) {
    this.page = page;
    this.userPrincipalName = userPrincipalName;
    this.startUrl = startUrl || PIM_QUICK_START_URL;
    this.startsOnApplication = !!startUrl;
  }

  /**
   * The portal renders blades in iframes, so every lookup polls all frames and returns the LAST visible
   * match (the newest blade). Returns null after `timeout`.
   */
  private async tryFind(make: (root: Frame) => Locator, timeout: number): Promise<Locator | null> {
    const deadline = Date.now() + timeout;
    do {
      let found: Locator | null = null;
      for (const frame of this.page.frames()) {
        const visible = make(frame).filter({ visible: true });
        const count = await visible.count().catch(() => 0);
        if (count > 0) found = visible.nth(count - 1);
      }
      if (found) return found;
      await this.page.waitForTimeout(POLL_MS);
    } while (Date.now() < deadline);
    return null;
  }

  private async find(make: (root: Frame) => Locator, what: string, timeout = STEP_TIMEOUT): Promise<Locator> {
    const found = await this.tryFind(make, timeout);
    if (!found) {
      throw new Error(`Entra admin center: '${what}' not visible within ${timeout} ms (on ${this.page.url()}).`);
    }
    return found;
  }

  private async click(make: (root: Frame) => Locator, what: string, timeout = STEP_TIMEOUT): Promise<void> {
    await (await this.find(make, what, timeout)).click();
  }

  /** Answers an Entra redirect / popup with the session of the earlier TAP sign-in. */
  private async ssoIfNeeded(target: Page): Promise<void> {
    if (!onLoginHost(target.url())) return;
    const outcome: SignInOutcome = await new EntraSignInPage(target).continueWithSso(this.userPrincipalName);
    if (outcome.kind === 'entra-error') {
      throw new Error(`Entra admin center sign-in failed: ${outcome.code ? `AADSTS${outcome.code} ` : ''}${outcome.message}`);
    }
  }

  async navigateToBaseAsync(): Promise<void> {
    await this.page.goto(this.startUrl, { waitUntil: 'domcontentloaded', timeout: 90000 });
    // The portal redirects to login.microsoftonline.com once; the TAP session signs it in.
    await this.page.waitForURL((u) => onLoginHost(u.toString()) || /entra\.microsoft\.com/.test(u.hostname), { timeout: 60000 });
    for (let i = 0; i < 3 && onLoginHost(this.page.url()); i++) {
      await this.ssoIfNeeded(this.page);
      await this.page.waitForURL((u) => !onLoginHost(u.toString()), { timeout: 60000 }).catch(() => undefined);
    }
    if (onLoginHost(this.page.url())) {
      throw new Error(`The Entra admin center sign-in did not finish (still on ${this.page.url()}).`);
    }
  }

  /** PIM -> App Roles (Preview) -> the application (by display name). */
  async openApplication(appName: string): Promise<void> {
    if (this.startsOnApplication) return;

    await this.click((f) => f.getByRole('link', { name: /^App roles( \(preview\))?$/i })
      .or(f.getByRole('treeitem', { name: /^App roles( \(preview\))?$/i }))
      .or(f.getByText(/^App roles( \(preview\))?$/i)), 'PIM menu: App Roles (Preview)', 90000);

    const appLink = (f: Frame) => f.getByRole('link', { name: appName, exact: true })
      .or(f.getByRole('gridcell', { name: appName, exact: true }))
      .or(f.getByText(appName, { exact: true }));

    let app = await this.tryFind(appLink, 15000);
    if (!app) {
      const search = await this.find((f) => f.getByRole('searchbox')
        .or(f.getByPlaceholder(/search|filter/i)), `the App Roles (Preview) list (app '${appName}' not shown and no search box)`);
      await search.fill(appName);
      app = await this.find(appLink, `application '${appName}' in App Roles (Preview)`);
    }
    await app.click();
  }

  async openMyRoles(): Promise<void> {
    await this.click((f) => f.getByRole('link', { name: /^My roles$/i })
      .or(f.getByRole('treeitem', { name: /^My roles$/i }))
      .or(f.getByText(/^My roles$/i)), 'application menu: My roles');
  }

  async openTab(tab: AssignmentTab): Promise<void> {
    await this.click((f) => f.getByRole('tab', { name: new RegExp(`^${tab}`, 'i') })
      .or(f.getByText(new RegExp(`^${tab}$`, 'i'))), `tab: ${tab}`);
    await this.page.waitForTimeout(1500); // the grid reloads after the tab switch
  }

  private roleRow(role: string): (f: Frame) => Locator {
    return (f) => f.getByRole('row').filter({ has: f.getByText(new RegExp(`^\\s*${escapeRegex(role)}\\s*$`, 'i')) });
  }

  /** The row for `role` on the current tab, or null when it is not listed within `timeout`. */
  async findRoleRow(role: string, timeout = 20000): Promise<Locator | null> {
    return this.tryFind(this.roleRow(role), timeout);
  }

  async isActivated(role: string, timeout = 10000): Promise<boolean> {
    await this.openTab('Active assignments');
    const row = await this.findRoleRow(role, timeout);
    return !!row && /Activated/i.test(await row.innerText().catch(() => ''));
  }

  private async refresh(): Promise<void> {
    const btn = await this.tryFind((f) => f.getByRole('button', { name: /^Refresh$/i })
      .or(f.getByRole('menuitem', { name: /^Refresh$/i })), 2000);
    if (btn) await btn.click().catch(() => undefined);
  }

  /** Eligible assignments -> Activate -> (step-up) -> Reason -> Activate, then waits for Activated. */
  async activate(role: string, reason: string, timeout = 240000): Promise<ActivationResult> {
    await this.openTab('Eligible assignments');
    const row = await this.findRoleRow(role);
    if (!row) {
      return { kind: 'failed', message: `'${role}' is not listed under My roles -> Eligible assignments.` };
    }

    // A step-up (MFA claim) may open a popup on login.microsoftonline.com.
    const context = this.page.context();
    const onPopup = (popup: Page) => {
      popup.waitForLoadState('domcontentloaded').then(() => this.ssoIfNeeded(popup)).catch(() => undefined);
    };
    context.on('page', onPopup);
    try {
      await row.getByRole('link', { name: /^Activate$/i }).or(row.getByRole('button', { name: /^Activate$/i }))
        .or(row.getByText(/^Activate$/i)).first().click();

      const stepUp = await this.tryFind((f) => f.getByText(/Additional verification required|verify your identity/i), 5000);
      if (stepUp) {
        await stepUp.click();
        await this.page.waitForTimeout(3000);
        await this.ssoIfNeeded(this.page);
      }

      const reasonBox = await this.tryFind((f) => f.getByRole('textbox', { name: /Reason/i }).or(f.getByLabel(/Reason/i)), 20000);
      if (reasonBox) await reasonBox.fill(reason);

      // The pane's submit button; the grid row action is a link, the pane renders after it (last match).
      await this.click((f) => f.getByRole('button', { name: /^Activate$/i }), 'activation pane: Activate button');

      const deadline = Date.now() + timeout;
      while (Date.now() < deadline) {
        await this.ssoIfNeeded(this.page);
        if (await this.tryFind((f) => f.getByText(/Pending approval/i), 1000)) {
          return { kind: 'pending-approval' };
        }
        const error = await this.tryFind((f) => f.getByText(/Activation failed|request failed|failed to activate/i), 1000);
        if (error) {
          return { kind: 'failed', message: (await error.innerText().catch(() => '')).trim() };
        }
        // The status pane closes and the blade refreshes when the request completes.
        const statusPaneOpen = await this.tryFind((f) => f.getByText(/Processing request|Validating|Activating/i), 1000);
        if (!statusPaneOpen && await this.isActivated(role, 5000)) {
          return { kind: 'activated' };
        }
        await this.refresh();
        await this.page.waitForTimeout(5000);
      }
      return { kind: 'failed', message: `'${role}' did not show State = Activated under Active assignments within ${timeout} ms.` };
    } finally {
      context.off('page', onPopup);
    }
  }
}
