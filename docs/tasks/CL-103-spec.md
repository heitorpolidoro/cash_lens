# CL-103 — Mercado Livre scraper: detect login and loaded purchases list instead of waiting for ENTER

## Scope

Covers `assets/scrapers/mercado_livre_orders.js` (run as `npm --prefix assets run scrape:mercado-livre`) and the pure helpers it uses in `assets/scrapers/mercado_livre_parser.js`:

- **Removing the `readline` `[ENTER]` prompt**: `readline` is removed from `mercado_livre_orders.js` so the scraper never reads from `process.stdin` and never fails when `stdin` is closed or piped (such as `(sleep 5; echo) | npm --prefix assets run scrape:mercado-livre`).
- **Automatically waiting for the first purchase row**: After navigating to the purchases list (`https://myaccount.mercadolivre.com.br/my_purchases/list`), the scraper polls until the page contains at least one extractable purchase row (`extractListPurchases(document).length > 0`) up to a configurable timeout (`LOGIN_TIMEOUT_MS`, default `300000` ms / 5 minutes).
- **Detecting login and notifying the terminal**: While waiting, if the current page URL or DOM indicates a login/authentication prompt (and not yet a loaded purchase row), the scraper logs a clear terminal warning once telling the operator to log in in the opened Chrome window, and continues waiting for the purchases list to load until the timeout expires.
- **Timeout failure**: If the timeout expires before any purchase row appears on the purchases list, the scraper closes the browser, prints a clear error message to `stderr` naming the timeout, and exits with a non-zero exit code (`process.exit(1)`) without modifying `statements/mercado_livre_compras.json`.
- **Preserving session reuse**: `statements/mercado_livre_session.json` continues to be loaded into `storageState` before opening the page when present, and saved via `context.storageState({ path: sessionPath })` as soon as the purchases list is detected as loaded.

Does **not** cover: headless login automation, 2FA/captcha solving, cutoff/merge logic (`CL-101`), detail-page repricing selectors, or the Elixir importer (`mix cash_lens.import_mercado_livre`).

## Approach

### Behavior

1. **No `readline` or `stdin` dependency**:
   - `assets/scrapers/mercado_livre_orders.js` no longer imports `readline` or creates a `readline.Interface`. Running the script with `stdin` closed (`stdio: ["ignore", ...]` or piped `(sleep 1; echo) | ...`) does not throw `ERR_USE_AFTER_CLOSE` or block on terminal input.

2. **Target URL and readiness check (`mercado_livre_parser.js`)**:
   - The scraper navigates to `https://myaccount.mercadolivre.com.br/my_purchases/list` (which Mercado Livre either serves directly or redirects through `purchases/list` / login).
   - `mercado_livre_parser.js` exports pure helpers and constants for login/list detection and timeout resolution:
     - `DEFAULT_LOGIN_TIMEOUT_MS = 300_000` (5 minutes) and `POLL_INTERVAL_MS = 1_000`.
     - `resolveLoginTimeoutMs(env = {})`: reads `env.LOGIN_TIMEOUT_MS`. When unset or `""`, returns `DEFAULT_LOGIN_TIMEOUT_MS`. When set to a positive integer string (e.g. `"60000"`), returns `Number(env.LOGIN_TIMEOUT_MS)`. Otherwise throws an `Error` naming `LOGIN_TIMEOUT_MS` (validated before launching the browser, alongside `resolveCutoff`).
     - `isLoginUrl(url)`: returns `true` when the URL string indicates an authentication/login step (host `www.mercadolivre.com` or `auth.mercadolivre.com.br`, or path containing `/jms/` / `/login` / `/authentication` / `/gz/account-verification`).
     - `inspectPageReadiness({ url, hasPurchaseRow, hasLoginForm })`: pure state classifier returning:
       - `"ready"` when `hasPurchaseRow` is truthy (at least one purchase row selector `li.andes-list__item`, `.bf-ui-card`, or purchase link matched via `extractListPurchases(document).length > 0`).
       - `"login_required"` when `hasPurchaseRow` is false and (`isLoginUrl(url)` is true or `hasLoginForm` is truthy, e.g. `#user_id`, `input[name="user_id"]`, `form[action*="login"]`).
       - `"loading"` otherwise.
     - `waitForPurchasesList({ evaluateState, sleep, timeoutMs, pollIntervalMs, onLoginRequired })`: async polling loop that calls `evaluateState()` every `pollIntervalMs` until `"ready"` is returned or `timeoutMs` elapses:
       - When `evaluateState()` returns `"login_required"` for the first time, invokes `onLoginRequired()` once so the terminal logs `"Sessão expirada ou ausente — aguardando login no navegador (timeout: Xs)..."` without spamming on subsequent polls.
       - When `evaluateState()` returns `"ready"`, resolves cleanly.
       - If `evaluateState()` throws a transient navigation/execution-context error while the user is being redirected across login pages (`Execution context was destroyed` / ` Navigation `), treats the poll tick as `"loading"` and keeps polling until `timeoutMs`.
       - When `timeoutMs` elapses without reaching `"ready"`, throws an `Error` with a clear message (`"Tempo limite esgotado aguardando a lista de compras do Mercado Livre carregar (login ou carregamento não concluído)."`).

3. **Browser lifecycle and session persistence (`mercado_livre_orders.js`)**:
   - `resolveCutoff(process.env)` and `resolveLoginTimeoutMs(process.env)` both run at startup before reading files or launching Chromium.
   - If `statements/mercado_livre_session.json` exists, it is passed as `storageState: sessionPath` when creating the browser context, exactly as today.
   - The parser script is registered with `await page.addInitScript({ path: parserPath })` before `page.goto("https://myaccount.mercadolivre.com.br/my_purchases/list")`, and `waitForPurchasesList` evaluates DOM readiness using `extractListPurchases(document, PLACEHOLDER_TITLE).length > 0` (injecting or falling back to selector checks if `window.MercadoLivreParser` is not yet attached on an intermediate frame).
   - Once `waitForPurchasesList` resolves, `context.storageState({ path: sessionPath })` saves the updated cookies/session and the infinite-scroll collection proceeds.
   - If `waitForPurchasesList` throws on timeout (or any fatal error occurs), `browser.close()` is awaited in a `try / finally` block, the error is written to `stderr`, `statements/mercado_livre_compras.json` is left untouched, and the process exits with code `1`.

### Files touched

- `assets/scrapers/mercado_livre_parser.js` — export `DEFAULT_LOGIN_TIMEOUT_MS`, `POLL_INTERVAL_MS`, `resolveLoginTimeoutMs`, `isLoginUrl`, `inspectPageReadiness`, and `waitForPurchasesList`.
- `assets/scrapers/mercado_livre_orders.js` — remove `readline` and the `[ENTER]` prompt; validate `resolveLoginTimeoutMs(process.env)` at startup; navigate to `https://myaccount.mercadolivre.com.br/my_purchases/list`; wait automatically via `waitForPurchasesList` with login detection and terminal notice; ensure `browser.close()` runs on failure before exiting non-zero.
- `assets/scrapers/mercado_livre_orders.test.mjs` — add unit and process tests for timeout resolution, login URL/state detection, `waitForPurchasesList` polling/login notice/timeout, and closed/piped `stdin` safety.
- `docs/behavior.md` — update the Mercado Livre scraper line under `Imports and parsers`.

### Test criteria

`mix test.js` (`node --test "assets/**/*.test.mjs"`) runs these named tests, plus all existing ones, green:

- `"login timeout uses LOGIN_TIMEOUT_MS or defaults to 300000"`: `{}` → `300000`; `{ LOGIN_TIMEOUT_MS: "45000" }` → `45000`; invalid values (`"0"`, `"-5"`, `"abc"`) throw an error naming `LOGIN_TIMEOUT_MS`.
- `"inspectPageReadiness distinguishes ready, login_required, and loading states"`: returns `"ready"` when `hasPurchaseRow` is true regardless of URL; returns `"login_required"` on Mercado Livre login URLs (`https://www.mercadolivre.com/jms/mlb/lgz/login?...`) or when `hasLoginForm` is true and `hasPurchaseRow` is false; returns `"loading"` while on `my_purchases/list` before rows render.
- `"waitForPurchasesList logs login notice once and resolves when purchase row appears"`: given a sequence of states `["loading", "login_required", "login_required", "ready"]`, calls `onLoginRequired` exactly once and resolves.
- `"waitForPurchasesList survives transient navigation errors and rejects on timeout"`: given a state evaluator that throws an execution-context error and then stays in `"login_required"`, rejects with a timeout error once `timeoutMs` elapses.
- `"scraper does not use readline or fail on closed/piped stdin"`: `mercado_livre_orders.js` contains no `readline` import, and spawning `node assets/scrapers/mercado_livre_orders.js` with piped `stdin` and invalid `LOGIN_TIMEOUT_MS=invalid` exits non-zero with `LOGIN_TIMEOUT_MS` on `stderr` before launching a browser and never throws `ERR_USE_AFTER_CLOSE`.
- `node --check assets/scrapers/mercado_livre_orders.js` exits `0`.

## Behavior changes

- changed: Imports and parsers — The Mercado Livre scraper waits automatically for the first purchase row on `my_purchases/list` (warning in the terminal if login is needed and failing non-zero on timeout instead of prompting for ENTER), stops at a cutoff date (`SINCE=YYYY-MM-DD`, else 1 January of `MIN_YEAR`, default 2025), never repricing older orders, writes every readable date with its year (repriced items take their list date), and merges its batch into the existing purchase file, keeping orders older than the cutoff. (`assets/scrapers/mercado_livre_orders.js`) (CL-103)

## Acceptance Criteria

- [ ] **AC-1** — The operator starts the Mercado Livre scraper and it begins collecting purchases on its own once the purchases list loads, with no ENTER keypress, including when stdin is piped or closed.
- [ ] **AC-2** — When the saved session is missing or expired, the terminal tells the operator once to log in in the opened Chrome window, and the scraper continues by itself after login, saving the refreshed session.
- [ ] **AC-3** — If the purchases list never loads within the timeout, the scraper closes the browser, prints a clear error and exits non-zero, leaving the purchase file untouched.
- [ ] **AC-4** — An invalid `LOGIN_TIMEOUT_MS` is rejected with a message naming it, before any browser opens.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `mix test.js` test "scraper does not use readline or fail on closed/piped stdin" passes, and `assets/scrapers/mercado_livre_orders.js` contains no `readline` or `[ENTER]` text.
- [ ] **TC-2** → AC-1 — `node --check assets/scrapers/mercado_livre_orders.js` exits `0`.
- [ ] **TC-3** → AC-2 — `mix test.js` tests "inspectPageReadiness distinguishes ready, login_required, and loading states" and "waitForPurchasesList logs login notice once and resolves when purchase row appears" pass.
- [ ] **TC-4** → AC-3 — `mix test.js` test "waitForPurchasesList survives transient navigation errors and rejects on timeout" passes.
- [ ] **TC-5** → AC-4 — `mix test.js` test "login timeout uses LOGIN_TIMEOUT_MS or defaults to 300000" passes, and `LOGIN_TIMEOUT_MS=invalid node assets/scrapers/mercado_livre_orders.js` exits non-zero with `LOGIN_TIMEOUT_MS` on `stderr`.

## Expected Results

- [ ] `assets/scrapers/mercado_livre_orders.js` contains no `readline` usage or `[ENTER]` prompt, and `node --check assets/scrapers/mercado_livre_orders.js` exits `0`.
- [ ] `mix test.js` passes, including the new tests for `resolveLoginTimeoutMs`, `inspectPageReadiness`, `waitForPurchasesList` (login notice once, transient redirect tolerance, and non-zero timeout rejection), and closed/piped `stdin` execution.
- [ ] Running `LOGIN_TIMEOUT_MS=invalid node assets/scrapers/mercado_livre_orders.js` exits non-zero naming `LOGIN_TIMEOUT_MS` on `stderr` without launching a browser.
- [ ] [operator] Running `npm --prefix assets run scrape:mercado-livre` with a valid saved session in `statements/mercado_livre_session.json` starts collecting purchases automatically as soon as the first order row loads, without pressing ENTER, and works when invoked with piped stdin (e.g. `(sleep 5; echo) | npm --prefix assets run scrape:mercado-livre`).

## Out of Scope

- Automated credential entry, 2FA, or CAPTCHA handling on the Mercado Livre login page.
- Changes to cutoff date calculation, merge rules, detail-page repricing, or `mix cash_lens.import_mercado_livre`.
