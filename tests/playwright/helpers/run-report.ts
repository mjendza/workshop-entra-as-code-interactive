// ABOUTME: Surfaces the real state of an OAuth run in the Playwright report (annotations + attachments)
// ABOUTME: Parses authorize URLs, redacts tokens and passes, and extracts Entra (AADSTS) errors

import { Page, TestInfo } from '@playwright/test';
import { JwtToken } from './token-extensions';

const SECRET_PARAMS = ['access_token', 'id_token', 'refresh_token', 'code'];

export function redactTokens(url: string): string {
  const pattern = new RegExp(`([#?&](?:${SECRET_PARAMS.join('|')})=)[^&#]*`, 'g');
  return url.replace(pattern, '$1<redacted>');
}

export function readIdpError(url: string): { error: string; description: string } | null {
  const parsed = new URL(url);
  for (const params of [new URLSearchParams(parsed.hash.replace(/^#/, '')), parsed.searchParams]) {
    const error = params.get('error');
    if (error) {
      return { error, description: params.get('error_description') ?? '' };
    }
  }
  return null;
}

/** AADSTS code from the visible text or the page's embedded $Config ("iErrorCode":53003). */
export function findEntraErrorCode(text: string): string | null {
  const match = text.match(/AADSTS(\d{5,})/) ?? text.match(/"iErrorCode"\s*:\s*(\d{5,})/) ?? text.match(/Error Code:\s*(\d{5,})/i);
  return match ? match[1] : null;
}

/** Records the debugger configuration (never the pass) as report annotations. */
export async function reportRun(testInfo: TestInfo, label: string, values: Record<string, string>): Promise<void> {
  for (const [key, value] of Object.entries(values)) {
    testInfo.annotations.push({ type: `${label}: ${key}`, description: value });
  }
  await testInfo.attach(`${label} - run`, { body: JSON.stringify(values, null, 2), contentType: 'application/json' });
}

/** Records where the browser actually ended up (URL, title, IdP error) as report annotations. */
export async function reportLandingUrl(testInfo: TestInfo, label: string, page: Page): Promise<void> {
  const url = page.url();
  testInfo.annotations.push({ type: `${label}: landed on`, description: redactTokens(url) });
  console.log(`[${label}] landed on: ${redactTokens(url)}`);
  if (!url.startsWith('http')) {
    return;
  }
  const idpError = readIdpError(url);
  if (idpError) {
    testInfo.annotations.push({ type: `${label}: IdP error`, description: `${idpError.error} ${idpError.description}`.trim() });
  }
  const title = await page.title().catch(() => '');
  testInfo.annotations.push({ type: `${label}: page title`, description: title });
  const code = findEntraErrorCode(await page.content().catch(() => ''));
  if (code) {
    testInfo.annotations.push({ type: `${label}: Entra error`, description: `AADSTS${code}` });
  }
}

/** Attaches the decoded token claims (never the raw token) and highlights the identifying claims. */
export async function reportToken(testInfo: TestInfo, label: string, token: JwtToken): Promise<void> {
  const c = token.payload;
  testInfo.annotations.push({
    type: `${label}: token`,
    description: `aud=${c.aud} tid=${c.tid} oid=${c.oid} preferred_username=${c.preferred_username} amr=${JSON.stringify(c.amr ?? [])}`,
  });
  await testInfo.attach(`${label} - token claims`, {
    body: JSON.stringify({ header: token.header, payload: c }, null, 2),
    contentType: 'application/json',
  });
}
