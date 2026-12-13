# Playwright E2E Tests (workforce)

Browser end-to-end tests for the workshop, in Node.js/TypeScript with [Playwright](https://playwright.dev).
Modeled on the `playwright.e2e.mailbox.tests` project (page objects, `helpers/`, report annotations),
but the user signs in with a **Temporary Access Pass** (TAP) instead of a mailbox OTP.

See [`doc/stage-24/README.md`](../../doc/stage-24/README.md) for the stage that sets this up.

## How it works

```
terraform apply (Stage 1, 4, 19, 24)
        │  outputs: oidc_debugger_client_id, tap_e2e_*
        ▼
scripts/stage-24/New-TapE2EConfig.ps1    (PowerShell + Microsoft Graph)
        │  checks TAP policy scope, issues a TAP
        ▼
.auth/workforce-tap.json                  (git-ignored, holds the pass)
        │
        ▼
npm run test:stage-04                     (Playwright, Node.js)
   https://tenant.factorlabs.pl/oidcdebugger?data=<base64>  →  login.microsoftonline.com (UPN + TAP)
   →  /oidcdebugger/debug (auth code + PKCE)  →  assert tokens / AADSTS53003
```

## Tests

| Spec | Stage | Proves |
|------|-------|--------|
| `tests/workforce/stage-04.conditional-access.spec.ts` | [4](../../doc/stage-04/README.md) | The Stage 24 TAP user signs in to the Stage 1 OidcDebugger SSO app. `STAGE04_EXPECT=allowed` (default): ID token for the app, tenant and user, and no `FAIL` in the debugger's checks. `STAGE04_EXPECT=blocked`: the Stage 4 policy stops the sign-in with `AADSTS53003`. |

The test **skips** (with the reason) when the config file is missing, the TAP expired, or a one-time TAP was already used.

## Project structure

```
tests/playwright/
├── helpers/
│   ├── workforce-tap-config.ts  # loads .auth/workforce-tap.json, builds the ?data= debugger link, marks the TAP used
│   ├── token-extensions.ts      # JWT decode + token endpoint response capture
│   └── run-report.ts            # report annotations, token/URL redaction, AADSTS extraction
├── pages/
│   ├── IPageBase.ts
│   ├── OidcDebuggerPage.ts      # tenant.factorlabs.pl/oidcdebugger form + callback
│   └── EntraSignInPage.ts       # login.microsoftonline.com: UPN -> TAP -> interstitials
├── tests/workforce/
│   └── stage-04.conditional-access.spec.ts
├── playwright.config.ts         # 1 worker, no retries (a retry would reuse a consumed TAP)
├── .env.example
└── package.json
```

## Running

```bash
cd tests/playwright
npm install
npx playwright install chromium

npm run tap                      # = pwsh ../../scripts/stage-24/New-TapE2EConfig.ps1 (Terraform SP creds from env / workforce/.env, else interactive)
npm run tap -- -AuthMode Interactive
npm run test:stage-04            # expect the sign-in to be allowed
npm run test:stage-04:blocked    # expect the Stage 4 block (AADSTS53003)
npm run e2e:stage-04             # new TAP + test in one go
npm run test:headed              # watch the browser
npm run test:report              # open the HTML report
npm run typecheck
```

## Configuration

Copy `.env.example` to `.env` (git-ignored). All values are optional.

| Variable | Default | Purpose |
|----------|---------|---------|
| `TAP_CONFIG_PATH` | `.auth/workforce-tap.json` | Config file written by the TAP script |
| `STAGE04_EXPECT` | `allowed` | `allowed` or `blocked`: the Stage 4 result expected for this runner's location |
| `HEADLESS` | `true` | `false` shows the browser |

`.auth/workforce-tap.json` (written by the script):

```json
{
  "generatedAt": "2026-12-13T13:00:00Z",
  "tenantId": "<tenant id>",
  "user": { "userPrincipalName": "<name>-tape2e@<tenant>.onmicrosoft.com", "objectId": "<id>", "groupId": "<id>" },
  "tap": { "id": "<id>", "temporaryAccessPass": "<pass>", "startDateTime": "...", "lifetimeInMinutes": 60, "isUsableOnce": true, "usedAt": null },
  "app": {
    "name": "OidcDebugger SSO (Stage 1)",
    "clientId": "<Stage 1 client id>",
    "authorizationEndpoint": "https://login.microsoftonline.com/<tenant id>/oauth2/v2.0/authorize",
    "scope": "openid profile offline_access",
    "oidcDebuggerUrl": "https://tenant.factorlabs.pl/oidcdebugger"
  }
}
```

The report never contains the pass or a raw token, only the decoded ID token claims.
