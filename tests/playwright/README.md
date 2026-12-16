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
| `tests/workforce/stage-21.app-role-pim.spec.ts` | [21](../../doc/stage-21/README.md) | One browser session, one TAP, three serial tests on the Stage 21 AppRolePim app: (1) the ID token has the active role (`reader`) but not the eligible one (`admin`); (2) the Entra admin center → PIM → App Roles (Preview) → My roles lists `admin` as eligible, the test activates it with a reason and waits for **Activated**; (3) a new token, through SSO (no second TAP), has `reader` and `admin`. |

The tests **skip** (with the reason) when the config file is missing, the TAP expired, or a one-time TAP was already used. The Stage 21 test also skips when the config has no AppRolePim app.

Stage 21 setup for the TAP user: `eligible_member_object_ids = [module.TapE2E_User.user_object_id]` in module `AppRolePim`, `app_role_pim = module.AppRolePim.client_id` in `consent_clients` of module `TapE2E_User`, an eligible `admin` assignment in PIM without approval. Then `npm run e2e:stage-21`. The activation stays until its end time; deactivate it in PIM (after 5 minutes) before the next run.

PIM for app roles has no public API in the preview, so the test drives the portal UI (`pages/PimAppRolesPage.ts`). If the menu navigation breaks, open the application's PIM blade by hand and set `STAGE21_PIM_URL` to its URL.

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
│   ├── EntraSignInPage.ts       # login.microsoftonline.com: UPN -> TAP -> interstitials, or SSO (account picker)
│   └── PimAppRolesPage.ts       # entra.microsoft.com: PIM -> App Roles (Preview) -> My roles -> Activate
├── tests/workforce/
│   ├── stage-04.conditional-access.spec.ts
│   └── stage-21.app-role-pim.spec.ts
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
npm run test:stage-21            # app role PIM: active + eligible, activate (needs Stage 21)
npm run e2e:stage-21             # new TAP + Stage 21 test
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
| `STAGE21_ACTIVE_ROLE` | `reader` | Stage 21: role with the standing (active) assignment |
| `STAGE21_ELIGIBLE_ROLE` | `admin` | Stage 21: role with the PIM eligible assignment, activated by the test |
| `STAGE21_JUSTIFICATION` | `Workshop Stage 21 - ...` | Stage 21: activation reason |
| `STAGE21_TOKEN_ATTEMPTS` | `4` | Stage 21: new tokens requested (30 s apart) until the activated role shows up |
| `STAGE21_CLIENT_ID` / `STAGE21_APP_NAME` | from the config | Stage 21: AppRolePim client ID / display name (when Stage 21 was applied after `npm run tap`) |
| `STAGE21_PIM_URL` | PIM Quick start | Stage 21: URL of the application's PIM blade, skips the menu navigation |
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
  },
  "pimApp": {
    "name": "TF.Workshop.<name>-AppRolePim.Application",
    "clientId": "<Stage 21 client id>",
    "authorizationEndpoint": "https://login.microsoftonline.com/<tenant id>/oauth2/v2.0/authorize",
    "scope": "openid profile",
    "oidcDebuggerUrl": "https://tenant.factorlabs.pl/oidcdebugger",
    "servicePrincipalObjectId": "<id>",
    "eligibleGroupId": "<id>"
  }
}

`pimApp` is `null` when Stage 21 wasn't applied.
```

The report never contains the pass or a raw token, only the decoded ID token claims.
