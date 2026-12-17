# AGENTS.md — CashLens Project Manifest

This document is the domain and architectural reference for anyone (human or AI agent) working on
CashLens. It describes what the system does, how it's built, where things live, and the
vocabulary the codebase uses for its business logic.

## Project Context & Purpose

CashLens is a **personal finance tracking application** with no
multi-tenancy yet: every domain table carries a NOT NULL `user_id` (FK to `users`, `ON DELETE RESTRICT`),
and PostgreSQL row-level security (CL-53) already confines every query to the current user, while
the application scopes every query by `user_id` as well (`Ownership.scope/2`). Access is gated by login (`users` table, bcrypt)
plus an operator-controlled `enabled` flag that a new sign-up does not have until it is set by
hand in the DB — see `BACKLOG.md` for future SaaS plans). It
solves the problem of consolidating money movement across many disconnected sources — bank CSV/OFX
exports, credit-card PDF/text statements, and live Open Finance bank connections — into one
place where transactions can be categorized, reconciled, and turned into monthly balances and
forward-looking forecasts.

Core jobs the app performs:

- **Ingest** transactions from files (CSV, OFX, PDF, proprietary TXT formats) or from live bank
  connections via the Pluggy Open Finance API.
- **Deduplicate** aggressively and safely, so the same statement can be re-imported or re-synced
  without creating duplicate rows, while still preserving genuinely repeated same-day charges.
- **Categorize** transactions (manually, via keyword rules, or via a suggestion engine based on
  historical categorization of similar descriptions).
- **Reconcile** credit-card statements against the payment transaction that settles them, link
  transfers between the user's own accounts, link reimbursable expenses to their reimbursements,
  and detect/group installment ("parcelado") purchases.
- **Report** monthly balances per account (a chained/rolling balance model) and produce a
  forward-looking cash-flow **forecast** from recurring income/expense items.

The intended user is the app's own owner/developer, managing their personal (Brazilian) bank and
credit-card accounts — hence Portuguese terms appearing throughout the domain model (e.g.
`competencia`, `fatura`, `parcelas`).

## High-level Architecture

CashLens is a **monolithic Phoenix 1.8 + LiveView application** — no separate frontend SPA, no
microservices. Server-rendered LiveViews handle nearly all interactive UI; a small JSON API
exists alongside for programmatic/read access.

```
Browser (LiveView sockets + minimal JS hooks)
        │
        ▼
Phoenix Endpoint (Bandit adapter)
        │
        ├── Router: browser pipeline → LiveViews (primary UI)
        ├── Router: api pipeline     → JSON REST controllers (read-mostly)
        │
        ▼
Context layer (lib/cash_lens/*.ex — Phoenix "contexts")
   Accounts · Transactions · Categories · Accounting · CreditCards ·
   Installments · Forecast · ExchangeRates · Pluggy · Parsers · Settings
        │
        ▼
Ecto schemas + Repo → PostgreSQL
        │
        ├── Oban (async job queue) — e.g. RecalculateBalanceWorker
        └── Req (HTTP client) — outbound calls to the Pluggy API
```

Key architectural facts:

- **Contexts own business logic**; LiveViews and controllers are kept thin and delegate to
  context modules (`CashLens.Transactions`, `CashLens.Accounting`, etc.) — the standard Phoenix
  "context" pattern.
- **The `Transactions` context is the largest and most central** (~1500+ lines): filtering,
  bulk-ignore rules, auto-categorization, transfer matching/rules, installment linking,
  reimbursement linking, and the dedup fingerprinting scheme all live here or in its
  sibling modules under `lib/cash_lens/transactions/`.
- **Balances are a chained/rolling model** (`CashLens.Accounting`): each month's balance is
  derived from the prior month's, not recomputed from full history each time — noted in
  `BACKLOG.md` as a deliberate but performance-sensitive design choice, with snapshot support
  (`is_snapshot`) as the mitigation.
- **Ingestion is format-agnostic at the boundary**: `CashLens.Parsers.Ingestor` detects/dispatches
  to a format-specific parser (CSV, OFX, PDF, Ourocard TXT) implementing the
  `CashLens.Parsers.Parser` behaviour, normalizes the output, then feeds it through the same
  dedup/auto-categorize/transfer-match pipeline regardless of source.
- **Pluggy sync is a second ingestion path** parallel to file import: `CashLens.Pluggy` manages
  registered "items" (bank connections) and account links; `CashLens.Pluggy.Sync` pulls
  transactions via `CashLens.Pluggy.Client` (a thin `Req`-based wrapper around the Pluggy REST
  API) and feeds them through the same transaction pipeline, tagged with `source: "pluggy"`.
- **Background work** goes through Oban (e.g. balance recalculation after bulk changes) rather
  than blocking request/LiveView processes.
- **No separate frontend build framework** — assets are plain JS/CSS bundled with `esbuild` and
  `tailwind` (v4) via Phoenix's asset pipeline; DaisyUI supplies the component/theme layer on top
  of Tailwind.
- **Settings** (small UI preferences like "last import folder") are persisted to a flat
  `settings.json` file via `CashLens.Settings`, not the database — intentionally lightweight,
  not a general-purpose config store.

## Key Technologies & Stack

| Layer | Technology |
|---|---|
| Language | Elixir ~> 1.15 (repo pinned via `.tool-versions`) |
| Web framework | Phoenix ~> 1.8.3, LiveView ~> 1.1 |
| HTTP server | Bandit |
| Database | PostgreSQL via Ecto + `ecto_sql` / `postgrex` |
| Background jobs | Oban ~> 2.19 |
| Outbound HTTP | Req ~> 0.5 (used for the Pluggy API client and the Anthropic Messages API client) |
| CSV parsing | NimbleCSV |
| Markdown | MDEx (comrak + ammonia sanitizer, precompiled NIF) — assistant replies only |
| Mailer | Swoosh (local adapter in dev) |
| Frontend build | esbuild + Tailwind CSS v4 + DaisyUI (no JS framework/SPA) |
| Icons | Heroicons (vendored via git dependency) |
| i18n | Gettext |
| JSON | Jason |
| Testing | ExUnit, ExCoveralls (coverage), Mox (mocking), LazyHTML (LiveView test helper) |
| Linting/static analysis | Credo (`--strict`), Dialyxir, SonarCloud, DeepSource |
| CI | GitHub Actions (`.github/workflows/`) |
| Containerization | Docker (`Dockerfile`, `docker-compose.yml`) |

### Running the app and the tests — read this before running either

There are two ways to reach the database, and **they must never overlap**:

- `docker compose exec app mix test` — the container suite. Needs the compose
  stack up, which means the compose `db` is running on the `cash_lens_pgdata`
  volume.
- `./run` — the app natively on the host. It stops the compose `db` and starts
  its own Postgres on **that same volume**, publishing port 5432.

Starting the second while the first is live puts **two postmasters on one data
directory**. Postgres cannot defend itself here: its `postmaster.pid` lock
stores a PID, and each container has its own PID namespace, so the second
instance decides the lock is stale and starts anyway. The two then recycle each
other's WAL segments while both write `pg_control`, and the cluster dies with
`PANIC: could not locate a valid checkpoint record`.

This happened on 2026-09-22 and required a `pg_resetwal` recovery. `./run` now
refuses to start when another running container holds the volume, but **nothing
guards the other direction**: bringing the compose stack up while `./run` is
live is still silently destructive.

So: **before running the container suite, check for a live `./run`** —
`docker ps --filter name=cash_lens-db-native` — and stop it first. Note that a
`./run` whose terminal was closed leaves an orphan: the script traps INT/TERM
and EXIT but not HUP, so it can survive as a child of init with its Postgres
still holding the volume. `pgrep -f 'bash ./run'` finds it.

**Per-query SQL logs are off in dev by default** (`CashLens.Repo` has `log: false`,
`stacktrace: false`), so the `./run` terminal shows request logs only. Set
`CASH_LENS_SQL_LOG=1` (or `true`) — in the shell (`CASH_LENS_SQL_LOG=1 ./run`) or in
`.env` — to print every query with its stacktrace again. It is read at boot; no
recompile needed.

### Two database roles (CL-53)

The app never connects as the table owner. `CashLens.Repo` connects as the unprivileged
`cash_lens_app` role (no superuser/createdb/createrole/bypassrls, no DDL, owns nothing), so
row-level security applies to everything the app and the test suite do.
`CashLens.MigrationRepo` connects as the owner (dev default `postgres`) and is the only entry in
`ecto_repos`: `mix ecto.create`/`ecto.migrate` go through it. After migrating, run
`mix cash_lens.db.provision` (applies `priv/repo/roles.sql`; `mix test`, `mix quality_check`,
`mix ecto.setup`, the compose `app` command and `./run` already do) and check it with
`mix cash_lens.db.verify_role`. Dev/test env vars: owner `DATABASE_USER`/`DATABASE_PASSWORD`,
app role `DATABASE_APP_USER`/`DATABASE_APP_PASSWORD` (default `cash_lens_app`). In prod:
`DATABASE_URL` (app role) and `MIGRATION_DATABASE_URL` (owner), with verified TLS.

**Every Repo operation runs for a pinned user.** Web requests and LiveViews pin the logged-in
user (`CashLensWeb.UserAuth`); anything else (Oban workers, new processes/tasks) must pin one with
`Repo.put_current_user_id/1` or `Repo.with_user/2`, otherwise it sees no rows and cannot insert.
Mix tasks and seeds take `--user <email>` (seeds: `CASH_LENS_OPERATOR_EMAIL`) and resolve it with
`CashLens.Operator.user!/1`, which also pins that user.

**Ownership conventions.** The first argument of context functions is the `%User{}` they act for.
Reads filter through `Ownership.scope/2`, creates set `user_id` from that user, and references
to other rows are checked with `Ownership.validate_owned/3`. There is no fallback owner:
an insert without `user_id` fails. `test/cash_lens/user_scoping_audit_test.exs` fails for any
function under `lib/` that queries without `Ownership.scope(` or a `user_id` filter. Raw SQL goes
through `Repo.scoped_query/2`. Tests get a pinned user from `DataCase`/`ConnCase`
(`@tag :no_current_user` opts out). New tables with a `user_id` need RLS: see
`docs/migration-checklist.md`.

Mix aliases worth knowing (`mix.exs`):
- `mix setup` — deps, DB, assets, all in one.
- `mix precommit` / `mix quality_check` — DB setup + compile with warnings-as-errors +
  `deps.unlock --unused` + `mix format --check-formatted` + `credo --strict` + full test suite.
  This is the canonical "is this change safe to commit" command.
- `mix cash_lens.import [--user <email>] <path>` — bulk-import statement files from account folders marked with a
  `.account` file (see README.md for the full folder-convention rules).
- `mix cash_lens.import_mercado_livre [--user <email>] [--reference-date YYYY-MM-DD] [<path>]` — import
  scraped Mercado Livre purchases (`statements/mercado_livre_compras.json` by default) as one transaction per
  order id on the user's `Mercado Livre` order-ledger account. Two-step refresh: first run
  `npm --prefix assets run scrape:mercado-livre` (Playwright scraper in
  `assets/scrapers/mercado_livre_orders.js`, which also saves invoices to `statements/mercado_livre_notas/`,
  fetched by order id from the site's invoice-download endpoint with the logged-in session;
  unit tests: `npm --prefix assets run test:scrapers`), then run `mix cash_lens.import_mercado_livre`. The scraper
  stops at a cutoff date — `SINCE=YYYY-MM-DD npm --prefix assets run scrape:mercado-livre`, else
  1 January of `MIN_YEAR` (default `2025`) — and never reprices older orders. It merges its batch into the
  existing file: orders older than the cutoff (or with an unreadable date) are kept, the batch replaces
  everything from the cutoff on, and every readable date is written with its year. Invoices are downloaded
  only for the orders collected in that run (on or after the cutoff).
  The same refresh runs from `/imports` (CL-92): the "Pedidos do Mercado Livre" card starts
  `CashLens.MercadoLivre.Runner`, which spawns the scraper as an external process **on the machine
  running the server** (the visible Chromium window opens there), streams its output to the card,
  shows when the scraper is waiting for the login in that window (it goes on by itself once the
  purchases list loads), and on exit 0 imports `statements/mercado_livre_compras.json` for the
  logged-in user.
- `mix cash_lens.link_mercado_livre [--user <email>]` — automatically links unlinked Mercado Livre orders
  to their candidate card charges or Pix-to-Mercado-Pago lines of the same amount within 5 days.
- `mix cash_lens.assistant.ask [--user <email>] "<question>"` — asks the financial assistant one
  question in a new saved conversation and prints the answer text; raises naming the reason on
  failure (needs `ANTHROPIC_API_KEY`).

## Directory Structure

```
lib/cash_lens/                     Business logic ("contexts") — framework-agnostic
  accounts.ex / accounts/          Bank/credit-card accounts (Account schema; `currency` BRL/USD/EUR)
  exchange_rates.ex / exchange_rates/ Latest BRL rate per user and currency (ExchangeRate, user-owned,
                                      RLS); `sum_in_brl/3` converts every balance total, leaving out
                                      a currency with no rate; Client fetches Frankfurter (Req).
                                      Refreshed by `RefreshExchangeRatesWorker` at boot, daily (Oban
                                      Cron) and after a non-BRL account is saved (CL-112)
  users.ex / users/                Login users (User schema; `enabled` defaults to false;
                                      `confirmed_at` set by the emailed link), UserToken (hashed
                                      confirm/reset tokens), UserNotifier (Swoosh emails)
  audit.ex / audit/                Login audit log (`login_attempts`: one row per attempt, incl. unknown emails)
  assistant.ex / assistant/        Financial assistant: user-scoped conversations and messages
                                      (Conversation, Message — Anthropic content blocks as jsonb,
                                      ordered by the `seq` identity column); `start_conversation/1`,
                                      `ask/4` (returns the saved final message or a typed
                                      `ask_error` atom, never raises), `retry/2` (re-runs the loop on
                                      the saved history, no new user message), `screen_context/3`
                                      (the text summary of the screen at a path, from
                                      `Assistant.ScreenContext`) and `incomplete?/1`
  privacy.ex                       Owned-data registry (`@owned`) behind `export/1` and `delete_account/2`
  health.ex                        DB check behind `GET /health`
  ownership.ex                     Tenant isolation helpers: `domain_schemas/0`, `scope/2` (the
                                      `user_id` query filter) and `validate_owned/3` (references must
                                      belong to the row's owner). There is no owner fallback: nothing
                                      fills `user_id` in, so every insert names its owner.
  operator.ex                      `CashLens.Operator.user!/1`: picks the user for mix tasks and
                                      seeds only (`--user <email>`, or the only user); raises
                                      `Mix.Error` otherwise. Never called from web or context code.
  transactions.ex / transactions/  Core transaction logic:
                                      transaction.ex          — schema + dedup fingerprinting
                                      transaction_item.ex     — informational line-item schema (`seq` identity order)
                                      items.ex                — user-scoped CRUD and `summarize/2` for line items
                                      auto_categorizer.ex      — rule-based categorization
                                      category_suggester.ex    — history-based category suggestions
                                      transfer_matcher.ex      — auto-links transfer pairs
                                      transfer_rule.ex/_applier.ex — user-defined transfer rules
                                      installment_detector.ex  — detects "parcelado" purchases
                                      bulk_ignore_pattern.ex   — regex rules to skip noise txns
                                      rejected_reimbursement_pair.ex — "don't suggest again" list
  mercado_livre.ex / mercado_livre/ Mercado Livre order import (order_file.ex) and refund links:
                                      refunds.ex — suggestions, manual search, link/unlink/reject of
                                      a refund credit to the order it reverses (`refunded_order_id`)
                                      rejected_refund_order_pair.ex — "don't suggest again" list
  categories.ex / categories/      Hierarchical spending categories (Category schema, parent/child)
  accounting.ex / accounting/      Monthly balance calculation (Balance schema)
  credit_cards.ex / credit_cards/  Credit-card statement ("fatura") tracking + payment matching
  installments.ex / installments/  Installment groups spanning multiple months
  forecast.ex / forecast/          Recurring income/expense items → cash-flow forecast
  mercado_livre.ex / mercado_livre/ Mercado Livre order import (CL-84), manual link/unlink (`order_links.ex`), and automatic matcher (`order_matcher.ex`) (CL-87)
                                      runner.ex — scrape+import run for one user under
                                      `CashLens.MercadoLivre.TaskSupervisor` (not linked), at most
                                      one per user via `CashLens.MercadoLivre.Registry`; the scraper
                                      is a Port (stderr merged, line mode); a line containing
                                      "Pressione [ENTER]" moves the run to `:awaiting_login` until
                                      `confirm_login/1` writes a newline to its stdin; a non-zero
                                      exit imports nothing; the import runs under `Repo.with_user/2`.
                                      Events `{:mercado_livre, {:line | :status | :finished, _}}` on
                                      `"mercado_livre:<user_id>"`. Command, `cd`, order file and
                                      import options come from
                                      `config :cash_lens, CashLens.MercadoLivre.Runner` (tests use a
                                      shell stub) (CL-92)
  pluggy.ex / pluggy/              Open Finance integration (items, account links, API client, sync)
  parsers/                         File-format parsers + the Ingestor dispatch/pipeline
    parser.ex        — behaviour all format parsers implement
    csv_parser.ex, ofx_parser.ex, pdf_parser.ex, ourocard_txt_parser.ex
    account_file.ex  — reads `.account` marker files for directory import
    pdf_converter.ex — PDF → text conversion (pluggable, see `:pdf_converter` config)
    ingestor.ex       — main import entry point: parse → dedup → categorize → transfer-match
    directory_importer.ex — bulk folder import used by the `cash_lens.import` mix task
  assistant/                       Financial assistant:
                                      client.ex           — behaviour + facade (`:assistant_client`
                                                            config; `ClientMock` in test); failures
                                                            are a closed set of reason atoms
                                      anthropic_client.ex — Req client for the Anthropic Messages API
                                                            (retry policy, warning logs without
                                                            key/content, Sentry for unexpected only)
                                      tools.ex            — read-only tool catalogue: `definitions/0`
                                                            (seven tools, JSON input schemas) and
                                                            `execute/4`, which runs one call for a
                                                            user over the context functions above and
                                                            returns `{:ok, map}` or
                                                            `{:error, %{"error" => msg}}`
                                      prompt.ex           — request building: system prompt embedded
                                                            from docs/tasks/assistant-system-prompt.md,
                                                            `cache_control` on it and the last tool,
                                                            history with same-role turns merged,
                                                            `<tela_atual>` screen-context block
                                      conversation_loop.ex — the tool-use loop behind `ask/4`: saves
                                                            each message as it happens, runs tools,
                                                            caps requests at `max_iterations`, marks
                                                            `max_tokens` replies incomplete (config
                                                            `:cash_lens, CashLens.Assistant`)
                                      runner.ex           — runs `ask/4`/`retry/2` off the LiveView
                                                            under `CashLens.Assistant.TaskSupervisor`
                                                            (not linked), one run per conversation via
                                                            `CashLens.Assistant.Registry`; a crash
                                                            becomes `{:error, :unexpected}`; the result
                                                            is broadcast on
                                                            `"assistant:<user_id>:<conversation_id>"`
                                      screen_context.ex   — `screen_context/3`: plain-text summary of
                                                            the screen at a path, the `<tela_atual>`
                                                            block. Route resolved by
                                                            `Phoenix.Router.route_info/4`, one clause
                                                            per route pattern (`/`,
                                                            `/months/:year/:month`, `/forecast`, the
                                                            four `/transactions` routes,
                                                            `/categories/:id`, `/accounts/:id`,
                                                            `/recurring_items` and its modals,
                                                            `/installments`, `/statements`,
                                                            `/balances`); formats the screens' own
                                                            data (`DashboardSummary`, `MonthData`,
                                                            `Forecast` + `BankruptcyCard`, the
                                                            `screen_context/` formatters) and issues
                                                            no query; other routes, and a category,
                                                            account, recurring-item or statement id
                                                            the screen turns away, give one
                                                            `Tela: … (<path>)` line; capped at 60
                                                            lines / 4000 bytes; never raises
                                      screen_context/transactions.ex — the `/transactions` summary
                                                            (and its new/detail/edit modals): the
                                                            filters read with `TransactionLive.Filters`,
                                                            count, `get_filtered_summary/2` totals,
                                                            health line when unfiltered and the first
                                                            15 rows, all through the user-scoped
                                                            `Transactions` context functions
                                      screen_context/     — one formatter per detail/list screen
                                                            (category, account, recurring_items,
                                                            installments, statements, balances),
                                                            each over the context calls its screen
                                                            makes; format.ex holds their shared text
                                                            helpers (money, dates, printable, fold)
  settings.ex                      Flat-file (settings.json) key/value UI preferences
  workers/                         Oban workers (e.g. recalculate_balance_worker.ex)
  repo.ex                          Runtime repo (app role); binds the current user for row-level security
  migration_repo.ex                Owner-role repo for DDL (migrations, provisioning); not started with the app
  application.ex, mailer.ex        — standard Phoenix/OTP boilerplate

lib/cash_lens_web/                 Web layer (Phoenix)
  router.ex                        Route table: browser (LiveView) + /api (JSON) pipelines
  user_auth.ex                     Session login/logout, auth + enabled-user plugs, LiveView on_mount
  controllers/user_*               Register, log in/out and pending-approval pages
  live/                            LiveView modules, one folder per resource:
                                      account_live/, transaction_live/, category_live/,
                                      balance_live/, month_live/, reimbursement_live/,
                                      transfer_live/, credit_card_statement_live/, pluggy_live/,
                                      installment_live/, forecast_live/, automation_live/
                                      (bulk_ignore + transfer_rules), admin_database_live.ex,
                                      assistant_panel_live.ex (the assistant's floating button and
                                      side chat panel: a sticky LiveView rendered by the app layout
                                      for a logged-in user; the `AssistantPanel` hook in app.js sends
                                      the screen location and keeps the conversation across reloads)
                                      month_live/month_data.ex — the month screen's period parsing
                                      and its single-month and comparison builders, shared by
                                      `MonthLive.Show` and the assistant's screen summary
                                      transaction_live/filters.ex — the transactions screen's
                                      filters, kept in the URL query string: defaults,
                                      `from_params/1` (whitelisted keys, valid values only, never
                                      raises), `to_query/1` (non-default pairs, alphabetical),
                                      `active?/1`, `map_filters/1` and `sync_period/1`; shared by
                                      `TransactionLive.Index` and the assistant's screen summary
                                      transaction_live/items_component.ex — the "Itens" section of
                                      the transaction detail modal (`/transactions/:id`): lists,
                                      adds, edits and removes a transaction's informational line
                                      items and shows `Items.summarize/2` totals
                                      transaction_live/refund_order_link_component.ex — the
                                      "Pedido Mercado Livre" modal: a credit's suggested orders
                                      (Vincular/Rejeitar), order search, and Desvincular
                                      balance_live/balance_data.ex — the balances screen's URL
                                      filters (`filters_from_params/2`, `to_query/2`) and its rows
                                      and totals (`load/2`), shared with the assistant's summary
                                      installment_live/installment_data.ex — the installments
                                      screen's URL filters and data (`filters_from_params/1`,
                                      `load/2`), shared with the assistant's summary
  controllers/api/                 JSON REST controllers (accounts, categories, transactions,
                                      balances, installment_groups)
  components/                      Shared UI components + app layouts
  assistant_markdown.ex            `AssistantMarkdown.to_html/1`: the assistant's Markdown reply as
                                      sanitized HTML (MDEx: GFM tables/strikethrough/autolinks,
                                      raw HTML escaped, allow-listed tags, no images, http/https/
                                      mailto links opening in a new tab); escaped text on failure.
                                      The only HTML the assistant panel renders unescaped
  dashboard_summary.ex             `DashboardSummary.build/2`: every figure of the dashboard (`/`),
                                      the assigns `PageController.home/2` renders and the
                                      assistant's screen summary reads
  formatters.ex                    Shared view-layer formatting helpers (currency, signed deltas,
                                      dates, etc.)

lib/mix/tasks/                     Custom mix tasks (db.provision, db.verify_role, import, backfill_statements,
                                      assistant.ask, migrate_ourocard_txt, recompute_competencia,
                                      reconcile_pending_statements, migrate_credit_card_transfers)

assets/                            Frontend source: js/app.js, css/app.css, vendor/ (DaisyUI,
                                      Heroicons, topbar), bundled via esbuild + Tailwind
priv/repo/migrations/              Ecto database migrations (schema history / source of truth)
priv/repo/seeds.exs                Seed data
test/                              ExUnit tests, mirrors lib/ structure 1:1
  support/fixtures/                Shared test fixtures/factories
config/                            config.exs (compile-time), dev.exs, prod.exs, runtime.exs
                                      (env-var driven, e.g. DATABASE_URL, SECRET_KEY_BASE), test.exs
BACKLOG.md                         Architectural decisions + prioritized backlog (Portuguese) —
                                      read this for the "why" behind current design and known risks
```

## Security

Auth hardening (CSRF, session cookie, rate limiting, password policy, CSP/HSTS, secrets,
upload validation), the database hardening of CL-53 (least-privilege role, row-level security,
verified TLS to the database, encrypted backups with retention via `scripts/backup.sh`) and the
`mix security` gate are documented in [`docs/security.md`](docs/security.md), including accepted
audit exceptions. Migrations are reviewed against [`docs/migration-checklist.md`](docs/migration-checklist.md).

### Account recovery, audit, health and privacy (CL-54)

- Routes: `GET/POST /users/confirm` (resend), `GET /users/confirm/:token`,
  `GET/POST /users/reset_password`, `GET/PUT /users/reset_password/:token`, `GET /privacy`
  (public), `GET /health` (no pipeline; JSON, 200/503, check injectable with
  `config :cash_lens, :health_check`), `GET /account`, `GET /account/export`,
  `DELETE /account` (logged in and enabled).
- Login is refused for unconfirmed users. Confirm tokens last 7 days, reset tokens 1 hour; both
  are single use and only their SHA-256 is stored.
- Export/delete cover only rows in the `CashLens.Privacy` `@owned` registry (user, tokens, login
  attempts). Shared financial data has no owner and is never exported or deleted. **Any table that
  gains a `user_id` must be added to `@owned`.**
- Env vars (prod, `config/runtime.exs`): `SENTRY_DSN` (optional; without it, or in dev/test,
  nothing is sent to Sentry), `MAILGUN_API_KEY` and `MAILGUN_DOMAIN` (required, Swoosh Mailgun
  adapter), `MAIL_FROM` (optional, defaults to `noreply@PHX_HOST`).
- Env vars (every environment, `config/runtime.exs`): `ANTHROPIC_API_KEY` (optional; unset or
  blank leaves the assistant client disabled, returning `{:error, :disabled}`) and
  `ANTHROPIC_MODEL` (optional, defaults to `claude-opus-5-5`). Tests never use the real key:
  the client's HTTP goes to a `Req.Test` stub and the facade to `CashLens.Assistant.ClientMock`.

## Domain Concepts

- **Account** — a bank account, credit card (`is_credit_card`), or **order ledger**
  (`is_order_ledger`, e.g. `Mercado Livre`) the user owns. Has `closing_day`
  and `due_day` (for statement cycles), `accepts_import`, and a `parser_type` selecting which
  file-format parser handles its statements. An order-ledger account holds per-order records
  of purchases whose money movement already occurred on a bank or card account; its rows
  never count as cash, income, expenses or balance, no `Balance` row is ever created for it,
  and it is excluded from `/accounts` (`list_bank_accounts/2`) and `CashLens.Accounts.Scopes`.
- **Transaction** — a single money movement. Carries a `source` (`"file"`, `"pluggy"`, or
  `"manual"`), an optional `external_id` (unique per `(account_id, external_id)` when non-null,
  used for idempotent order-ledger imports), an optional link to a `Category`, and optional links used for the reconciliation
  features below.
- **Transaction item** — an informational line item (`CashLens.Transactions.TransactionItem`,
  managed by `CashLens.Transactions.Items`) breaking down what one transaction paid for (e.g. a
  Mercado Livre charge or supermarket purchase) into individual `description`, signed `amount`
  (non-zero) and optional `category_id` rows ordered by insertion (`seq`). Shown and edited in
  the transaction detail modal (`TransactionLive.ItemsComponent`) with `remaining = transaction
  amount − Σ items` (`:empty`, `:partial`, `:complete`, `:over`). Items are deleted with their
  transaction and do not affect balances, monthly summaries, category reports or forecasts.
- **Dedup key / fingerprint** — the mechanism preventing duplicate transactions on re-import or
  re-sync. `dedup_key/1` builds a normalized identity string
  (`account_id|date|time|amount_cents|normalized_description`), where time absent/unparseable
  always collapses to a fixed constant so it can't flip between imports. `fingerprint/2` hashes
  that key together with an `occurrence_index` (0-based ordinal among identical rows), so N
  genuinely identical same-day charges are preserved while re-importing the same statement
  produces zero duplicates. See the extensive doc comments in
  `lib/cash_lens/transactions/transaction.ex`.
- **Possible duplicate (pending import row)** — a second dedup stage (CL-65) after the
  fingerprint check. A row of a file import whose account, date and amount equal a transaction
  already stored *before the run began* (description may differ) is not inserted: it is parked in
  `pending_import_rows` (`PendingImportRow`, unique per `(user_id, fingerprint)`, linked to the oldest
  matching transaction). The import summary carries `pending`, a dry run marks such rows
  `:possible_duplicate`, and `/imports` ("Possíveis duplicatas") lets the user resolve each one via
  `Transactions.resolve_pending_row/3` with one of two actions: `:replace` ("É a mesma": the new
  data replaces the stored row's description/fingerprint, keeping its category and links, so a
  re-import does not flag the line again) or `:keep_separate` ("É outra": insert it as its own
  transaction). There is no `:discard` (it is `{:error, :invalid_action}`). When the row's
  fingerprint is already stored on some transaction, `:replace` just deletes the row and returns
  `{:ok, nil}`, while `:keep_separate` answers `{:error, :already_imported}`. Rows of the same file
  never match each other; a pending row whose matched transaction was deleted is inserted as a
  separate charge.
- **Category** — hierarchical (parent/child via `parent_id`) classification of spending, with a
  `type` of `"fixed"` or `"variable"` and an auto-generated hierarchical `slug`. Used for
  reporting, forecasting, and auto-categorization rules.
- **Competência** — the accounting/reference month a credit-card statement or balance belongs to,
  as distinct from the calendar date a transaction posted (Brazilian accounting term; appears as
  a `competencia` field/date on `CreditCards.Statement` and in balance calculations).
- **Fatura** — Portuguese for "credit-card statement/invoice." Modeled as
  `CashLens.CreditCards.Statement`: one per billing cycle per credit-card account, with a
  `due_date`, `total_a_pagar` (amount due), and a link (`payment_transaction_id`) to the bank
  transaction that actually paid it. Statements can be `absorbed_by` another statement (merge
  case, e.g. a corrected re-import).
- **Balance (chained/rolling)** — one row per account per (year, month) in
  `CashLens.Accounting.Balance`: `initial_balance`, `income`, `expenses`, `transfers_in/out`,
  `balance`, `final_balance`. Each month is computed from the previous month's final balance
  rather than from full transaction history, with `is_snapshot` marking a balance recomputed as a
  performance checkpoint.
- **Installment group ("parcelas")** — `CashLens.Installments.InstallmentGroup` ties together the
  individual monthly transactions of a purchase paid in installments (e.g. "12x"), matched by a
  `description_pattern`. `InstallmentDetector` identifies candidate installment purchases from
  incoming transaction descriptions (typically containing a "PARC xx/yy" marker).
- **Transfer** — a movement of money between two of the user's own accounts, which should net out
  of income/expense totals. `transfer_key` links the two transaction rows that make up a
  transfer pair. `TransferRule` lets the user pre-declare source/destination account +
  description-pattern rules so transfers auto-match and can auto-create the "mirror" transaction
  on the other account (`create_mirror`). `TransferMatcher` performs the runtime matching.
- **Reimbursement** — an expense the user expects to be paid back for.
  `reimbursement_status`/`reimbursement_link_key` on `Transaction` track the link between the
  original expense and the incoming reimbursement payment; `RejectedReimbursementPair` remembers
  pairs the user explicitly said are *not* a match, so they aren't suggested again.
- **Refund link (estorno de pedido)** — a credit on a non-ledger account (not a transfer or
  reimbursement) can point at the Mercado Livre order it reverses through
  `refunded_order_id` (an order = a debit on an `is_order_ledger` account). Managed by
  `CashLens.MercadoLivre.Refunds`: credits starting with `Pix-Envio devolvido - MERCADO PAGO`
  get suggestions (same absolute amount, order dated on or up to 180 days before, no refund
  linked yet, not rejected); any credit can be linked by hand. One refund → one order; the refunds
  of an order never exceed its absolute amount (checked with the order row locked). Linking
  gives the refund the order's category and `Transactions` carries later category changes of
  the order to its refunds; unlinking keeps the refund's category.
  `RejectedRefundOrderPair` remembers rejected suggestions.
- **Bulk ignore pattern** — a user-defined regex (`CashLens.Transactions.BulkIgnorePattern`)
  matched against transaction descriptions to bulk-exclude recurring noise (e.g. informational
  bank notices) from import.
- **Auto-categorizer vs. category suggester** — two distinct mechanisms:
  `AutoCategorizer` applies deterministic rule-based classification (e.g. transfer rules) at
  ingestion time; `CategorySuggester` is a virtual, non-persisted suggestion
  (`suggested_category` field) computed on the fly from how identically-described transactions
  were categorized historically, shown as a hint in the UI.
- **Order linking** — ties one or several purchases on an order-ledger account (`Mercado Livre`) to the
  bank transaction (card charge or Pix line) that paid them via `parent_transaction_id`. Managed by
  `CashLens.MercadoLivre.OrderLinks` (manual link/unlink with sum rule validation) and
  `CashLens.MercadoLivre.OrderMatcher` (automatic 1-to-1 matching within 5 days).
- **Pluggy item / account link** — `Pluggy.Item` is one registered Open Finance bank connection
  (`item_id` from the Pluggy API); `Pluggy.AccountLink` maps one Pluggy-reported account within
  that item to a local `Account`, and tracks `pluggy_balance`/`last_synced_at`. `Pluggy.Sync`
  pulls new transactions per linked account through the same ingestion pipeline used for file
  imports, tagged `source: "pluggy"`.
- **Recurring item / forecast** — `CashLens.Forecast.RecurringItem` is a predicted recurring
  income or expense (salary, rent, subscriptions) with a `category`, `day_of_month`, and
  `amount`; `is_salary` flags income items. The Forecast context projects these forward to build
  a cash-flow forecast view.
- **Parser behaviour** — any statement-format parser (`CSVParser`, `OFXParser`, `PDFParser`,
  `OurocardTXTParser`) implements `parse(content, format) :: [transaction_map]`, decoupling the
  `Ingestor` pipeline from format-specific extraction logic. `.account` marker files (bank name +
  account name) determine which parser and account a folder of statement files is routed to.











<!-- MERIDIAN_INSTRUCTIONS_START -->
# Meridian Instructions

> **AI Task Management**: If an AI agent needs to create, update, or read project tasks, it MUST go through the Meridian server first — the server owns the timestamps, so it is the only write path that keeps them consistent. Read the board with `GET http://localhost:3333/api/status?project=<absolute project path>` — this no longer carries `expected_results`. Read one task's `expected_results` with `GET http://localhost:3333/api/projects/tasks/<task id>?project=<absolute project path>`. Create with `POST http://localhost:3333/api/projects/tasks`, update with `PUT http://localhost:3333/api/projects/tasks/<task id>` (both writes take `projectPath` in the JSON body, and both accept `expected_results`). Only when the server is not running — the request fails to connect and `node cli.js start` is not an option — may an agent fall back to hand-editing `.meridian/tasks.jsonl` (and `.meridian/tasks/<task id>.json` for `expected_results`) directly, writing the detail file before the line and applying the timestamp rules below by hand.
> **File Shape**: `.meridian/tasks.jsonl` is one compact JSON object per line, one task per line — NOT an array and NOT an object with a `tasks` key. `expected_results` does not travel on the line: it lives in `.meridian/tasks/<task id>.json` as `{"expected_results": [...]}`, present only when the array is non-empty. A task's line carries `id`, `title`, `status`, `priority`, `justification`, `blockedBy`, `running`, `created_at`, `updated_at`, `moved_at` and `completed_at`. Never delete a task — move it to `nope` instead.
> **Timestamps**: ISO-8601 UTC strings. `created_at` is set once, on creation. `updated_at` is set on every write. `moved_at` is set on every status change. `completed_at` is set when the status enters `done` and set back to `null` when it leaves `done`. The server stamps all four; a hand-edit must reproduce them exactly.
> **Priority (`priority`)**: EXACTLY one of `critical`, `high`, `medium`, `low`. A task without one is read as `medium`.
> **Active Execution (`running`)**: boolean flag (`true`/`false`). Set to `true` when an agent starts actively working on a task, and set to `false` when finished or handed off.
> **Dependencies (`blockedBy`)**: optional array of task IDs that must reach `done` before this task can proceed. A task with a non-empty `blockedBy` whose dependencies aren't all `done` yet should have status `blocked` — that dependency is sufficient justification on its own (e.g. `justification: "Blocked on <task-id>"`). When every task in `blockedBy` reaches `done`, move this task back to `backlog`.
> **Allowed Statuses**: When assigning a status to a task, you MUST use EXACTLY one of the following lowercase strings. They carry no spaces and no slashes. DO NOT invent new statuses or use synonyms like 'pending', 'todo', 'completed', 'in progress' or 'qa/review'.
  - `backlog`: Task is planned but not ready to be worked on yet.
  - `spec_review`: Task needs specification or design review.
  - `ready_todo`: Task is fully specified and ready to be picked up.
  - `in_progress`: Task is currently being worked on by developer.
  - `code_review`: Task code is being reviewed for architecture, security, and test quality.
  - `qa_review`: Task is being verified independently by QA against expected results.
  - `blocked`: Task cannot proceed due to external dependencies.
  - `done`: Task is fully completed.
  - `nope`: Task was cancelled or won't be done.
> **Implementation Rule**: Before starting any implementation work, ask the user if they want to create a task for it in the Meridian system.
<!-- MERIDIAN_INSTRUCTIONS_END -->
