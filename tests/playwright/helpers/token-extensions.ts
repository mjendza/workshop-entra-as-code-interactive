// ABOUTME: JWT decoding and token-endpoint capture for the OIDC debugger (auth code + PKCE) flow
// ABOUTME: The debugger redeems the code in the browser, so the token response is read off the network

import { Page, Response } from '@playwright/test';

export interface JwtToken {
  header: Record<string, unknown>;
  payload: Record<string, any>;
  raw: string;
}

export interface TokenResponse {
  status: number;
  idToken?: JwtToken;
  accessToken?: JwtToken;
  scope?: string;
  error?: string;
  errorDescription?: string;
}

function decodeSegment(segment: string): Record<string, any> {
  return JSON.parse(Buffer.from(segment, 'base64url').toString('utf8'));
}

export function decodeJwt(raw: string): JwtToken {
  const parts = raw.split('.');
  if (parts.length < 2) {
    throw new Error('Not a JWT');
  }
  return { header: decodeSegment(parts[0]), payload: decodeSegment(parts[1]), raw };
}

export function isTokenEndpointResponse(response: Response): boolean {
  return response.request().method() === 'POST' && /\/oauth2\/v2\.0\/token(\?|$)/.test(response.url());
}

/** Start BEFORE the sign-in; resolves with the decoded token response the debugger receives. */
export function waitForTokenResponse(page: Page, timeout: number): Promise<TokenResponse> {
  return page.waitForResponse(isTokenEndpointResponse, { timeout }).then(async (response) => {
    const body = (await response.json().catch(() => ({}))) as Record<string, string>;
    return {
      status: response.status(),
      idToken: body.id_token ? decodeJwt(body.id_token) : undefined,
      // Microsoft Graph access tokens are not meant to be decoded by clients; this one is only reported.
      accessToken: body.access_token && body.access_token.split('.').length === 3 ? tryDecode(body.access_token) : undefined,
      scope: body.scope,
      error: body.error,
      errorDescription: body.error_description,
    };
  });
}

function tryDecode(raw: string): JwtToken | undefined {
  try {
    return decodeJwt(raw);
  } catch {
    return undefined;
  }
}
