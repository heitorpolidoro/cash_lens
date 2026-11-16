# CL-92 — Run the Mercado Livre scrape and import from the UI

Builds on CL-84. Mock: [`CL-92-mock.html`](CL-92-mock.html).

## Scope

Covers:

- A **Mercado Livre** card on `/imports` (`CashLensWeb.ImportLive.Index`) that starts the
  write-only Playwright scraper (`assets/scrapers/mercado_livre_orders.js`) as an external OS
  process on the machine running the server, streams its progress lines to the screen as they are
  emitted, lets the operator confirm login from the screen instead of pressing ENTER in a terminal,
  and on a zero exit runs `CashLens.MercadoLivre.import_orders/3` for the logged-in user and shows
  the imported, already-present and skipped counts.
- A background runner (`CashLens.MercadoLivre.Runner`) supervised under `CashLens.Application` and
  registered per user (`CashLens.MercadoLivre.Registry`) so at most one run is active for a given
  user at a time, a second start for the same user is refused with a message, a non-zero scraper
  exit reports the failure without running the import, and the post-scrape import runs pinned to
  the user who started the run.
- Flushing the login prompt line with a trailing newline in
  `assets/scrapers/mercado_livre_orders.js` so both terminal runs and the line-streamed UI runner
  receive the prompt immediately before the process waits on standard input.

Does **not** cover:

- Running a headless browser, embedding remote browser frames, or entering credentials/2FA inside
  CashLens (the visible Chromium window still opens on the machine running the Phoenix server, as
  stated on the card).
- Per-user scraper output files or per-user browser session files on disk (`statements/` remains a
  single local directory on the operator's server machine, while the database import itself is
  strictly scoped to the logged-in user).
- Cancelling a running scrape from the UI, recording an `import_runs` history row for Mercado
  Livre order imports (excluded by CL-84), or changing any order-parsing/dedup rule from CL-84.

## Approach

**Flushing the scraper login prompt.** `assets/scrapers/mercado_livre_orders.js` prints
`"Pressione [ENTER] quando estiver logado na lista de compras..."` with `console.log` before
awaiting `question("")`. In a terminal the prompt still appears and waits for ENTER; when spawned
over pipes, standard output flushes a newline-terminated line immediately instead of holding an
incomplete line in `readline` while waiting on standard input. The script remains write-only and
keeps every selector, cookie and output behavior from CL-84.

**Running the scraper and import per user.** `CashLens.MercadoLivre.Runner` runs each scrape+import
inside a supervised process under `CashLens.MercadoLivre.TaskSupervisor` and registers it in
`CashLens.MercadoLivre.Registry` under `user.id`:

- *Starting and single-run guard* — `Runner.start(user, opts)` registers the run under `user.id`.
  If a run is already registered for `user.id`, it returns `{:error, :already_running}` without
  spawning a second process.
- *External process and stubbing* — By default, the runner launches the scraper as an external OS
  process (`node scrapers/mercado_livre_orders.js` in `assets/`, merging stderr into stdout and
  reading lines). For tests, the command/spawner and order-file path are configurable via
  application config or `start/2` options so tests can substitute a stub script/process that emits
  progress lines, waits on stdin for the login confirmation newline, and exits zero (after writing
  a fixture file) or non-zero without touching Playwright.
- *Progress streaming and login confirmation* — Every output line from the scraper is appended to
  the run's state and broadcast on the user's PubSub topic (`"mercado_livre:#{user.id}"`). When the
  scraper emits the `"Pressione [ENTER]"` prompt line, the run enters `:awaiting_login` and
  broadcasts the state change. Calling `Runner.confirm_login(user)` writes `"\n"` to the running
  process's standard input, moves the run back to `:scraping`, and broadcasts the transition. The
  scraper continues only after receiving that newline.
- *Exit handling and user-scoped import* — When the external process exits with status `0`, the
  runner pins `user.id` with `CashLens.Repo.with_user/2` and calls
  `CashLens.MercadoLivre.import_orders(user, path, import_opts)`. It broadcasts the resulting
  `{:ok, %{imported, existing, skipped, account_created}}` (or `{:error, reason}` if reading/parsing
  the output file failed) and unregisters before broadcasting completion. If the external process
  exits with any non-zero status, `import_orders/3` is **not** called and the runner broadcasts
  `{:error, {:exit_status, status}}`.

**`/imports` UI flow.** `CashLensWeb.ImportLive.Index` subscribes to `"mercado_livre:#{user.id}"`
when connected and renders the Mercado Livre card (`#mercado-livre-card`) with:

- A note explaining that the visible browser opens on the machine running the server.
- A start button (`#ml-start-button`, `phx-click="ml_start"`). If `Runner.start/2` returns
  `{:error, :already_running}`, the screen keeps the active run state and shows a refusal message
  stating that a Mercado Livre refresh is already in progress.
- While a run is active, a live log area (`#ml-progress-log`) showing the scraper output lines in
  order as they arrive.
- When the run is in `:awaiting_login`, a highlighted prompt banner (`#ml-login-prompt`) with a
  confirmation button (`#ml-confirm-login`, `phx-click="ml_confirm_login"`) that calls
  `Runner.confirm_login(current_user)`.
- When the run finishes with `{:ok, result}`, a result banner (`#ml-result`) showing the same
  imported, already-present (`já existiam`) and skipped (`ignorados`) counts that
  `mix cash_lens.import_mercado_livre` prints (`"✓ X importados, Y já existiam, Z ignorados (sem valor ou data)"`).
- When the run fails (non-zero scraper exit or invalid output file), an error banner (`#ml-error`)
  describing the failure.

### Files touched

- `assets/scrapers/mercado_livre_orders.js` — print the login prompt line with `console.log`
  before `await question("")` so the prompt flushes with a newline over pipes.
- `lib/cash_lens/application.ex` — start `CashLens.MercadoLivre.TaskSupervisor` and
  `CashLens.MercadoLivre.Registry`.
- `lib/cash_lens/mercado_livre/runner.ex` (new) — `start/2`, `confirm_login/1`, `running?/1`,
  `subscribe/1`, external process port lifecycle, line streaming, login-prompt detection, exit-code
  check, and `Repo.with_user/2` call to `CashLens.MercadoLivre.import_orders/3`.
- `lib/cash_lens_web/live/import_live/index.ex` — render `#mercado-livre-card`, subscribe on
  mount, handle `"ml_start"` and `"ml_confirm_login"`, and handle PubSub messages for progress
  lines, login prompt, completion summary and failure.
- `docs/behavior.md` — add the behavior registry line under `Imports and parsers`.
- `AGENTS.md` — document `CashLens.MercadoLivre.Runner` and the `/imports` Mercado Livre refresh
  action alongside the CLI workflow.
- `test/cash_lens/mercado_livre/runner_test.exs` (new) — unit/integration tests for `Runner` with
  stub external scripts (progress lines, login gate, zero vs non-zero exit, single-run per user,
  two-user isolation).
- `test/cash_lens_web/live/import_live_mercado_livre_test.exs` (new) — LiveView tests for starting
  a run on `/imports`, streaming progress lines, confirming login from the screen, displaying final
  imported/existing/skipped counts, refusing a second concurrent start for the same user, showing
  a non-zero scraper failure without importing, and isolating the import to the logged-in user.

### Test criteria

- `ImportLiveMercadoLivreTest` and `MercadoLivre.RunnerTest`:
  - Clicking `#ml-start-button` on `/imports` starts the configured scraper as an external process
    and, after it exits 0, imports the orders for the logged-in user.
  - Progress lines emitted by the stub process appear in `#ml-progress-log` while the run is
    still active, before the process exits.
  - A stub process that prints the login prompt and blocks on stdin causes `#ml-login-prompt` and
    `#ml-confirm-login` to appear; the process does not proceed until `#ml-confirm-login` is
    clicked, and finishes after the click.
  - When the run completes, `#ml-result` renders the `imported`, `existing` (`já existiam`) and
    `skipped` (`ignorados`) counts matching `mix cash_lens.import_mercado_livre`.
  - Starting a second run for the same user while one is active returns `{:error, :already_running}`
    and renders the refusal message on `/imports` without spawning a second run.
  - When the stub scraper exits with a non-zero status, `#ml-error` is rendered on `/imports` and
    zero transactions or accounts are created.
  - Running the refresh as user A creates the `Mercado Livre` ledger account and order
    transactions only for user A, leaving user B's account and transaction counts unchanged.
- `node --check assets/scrapers/mercado_livre_orders.js` exits 0, and `mix precommit` passes.

## Behavior changes

- added: Imports and parsers — The import screen can also run the Mercado Livre scraper as an external process, stream its progress and login confirmation, and import the resulting order file for the logged-in user, at most one run at a time per user. (`lib/cash_lens/mercado_livre/runner.ex`) (CL-92)

## Expected Results

- [ ] Clicking `#ml-start-button` on `/imports` starts the scraper as an external process and then runs `CashLens.MercadoLivre.import_orders/3` for the current user (`ImportLiveMercadoLivreTest` "starts scraper and imports orders").
- [ ] While the run is active, scraper output lines appear in `#ml-progress-log` as they are emitted (`ImportLiveMercadoLivreTest` "streams progress lines while active").
- [ ] When the scraper prompts for login, `#ml-confirm-login` appears on `/imports` and the scraper continues only after it is clicked (`ImportLiveMercadoLivreTest` "waits for login confirmation from the screen").
- [ ] When a run finishes with exit status 0, `#ml-result` displays the imported, already-present (`já existiam`) and skipped (`ignorados`) counts (`ImportLiveMercadoLivreTest` "shows imported, existing and skipped counts").
- [ ] Triggering `"ml_start"` while a run is already active for the same user is refused with a message and starts no second process (`ImportLiveMercadoLivreTest` "refuses a second concurrent start for the same user").
- [ ] When the scraper exits non-zero, `#ml-error` displays the failure on `/imports` and no orders or accounts are imported (`ImportLiveMercadoLivreTest` "shows failure on non-zero exit without importing").
- [ ] A UI refresh run by user A imports orders only for user A and leaves user B's account and transaction counts unchanged (`ImportLiveMercadoLivreTest` "imports only for the logged-in user").
- [ ] [operator] On the operator machine, clicking `#ml-start-button` on `/imports` opens the visible Chromium window, and after logging in and clicking `#ml-confirm-login` the run finishes with a non-zero imported count.

## Operator Results Coverage

All eight operator-provided `expected_results` on CL-92 are preserved and mapped below.

| Operator result | Spec section | Returned result |
|---|---|---|
| A Mercado Livre refresh action on /imports starts the scraper as an external process on the server machine, then runs the order import for the current user (LiveView test with a stub runner). | Scope, Approach "Running the scraper and import per user", "`/imports` UI flow", Test criteria | 1 |
| While the run is active the screen shows the scraper progress lines as they are produced (LiveView test with a stub that emits lines). | Approach "Progress streaming and login confirmation", "`/imports` UI flow", Test criteria | 2 |
| The login confirmation that the terminal asks for with ENTER can be given from the screen, and the scraper continues only after it (stub test). | Approach "Flushing the scraper login prompt", "Progress streaming and login confirmation", "`/imports` UI flow", Test criteria | 3 |
| When the run ends the screen shows the imported, already present and skipped counts that the mix task prints. | Approach "Exit handling and user-scoped import", "`/imports` UI flow", Test criteria | 4 |
| A second start while a run is active for the same user is refused with a message (LiveView test). | Approach "Starting and single-run guard", "`/imports` UI flow", Test criteria | 5 |
| If the scraper exits non-zero the screen shows the failure and no import runs (stub test). | Approach "Exit handling and user-scoped import", "`/imports` UI flow", Test criteria | 6 |
| The import runs only for the logged-in user, and another user account and transaction counts are unchanged (two-user test). | Approach "Exit handling and user-scoped import", Test criteria | 7 |
| [operator] On the operator machine the browser opens, and after login the run finishes with a non-zero imported count. | Scope, Expected Results | 8 |

## Out of Scope

Headless scraping, entering Mercado Livre credentials inside CashLens, cancelling an in-flight
scrape from the UI, recording `import_runs` history rows for Mercado Livre order imports, and
order-to-charge/refund linking (CL-85, CL-86).
