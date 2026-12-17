# CL-112 — Account currency (e.g. USD) with automatic BRL exchange rate

## Scope

Today an account has no currency: `accounts.balance`, every `balances` row and every
total are treated as BRL. This task lets an account hold its money in another
currency and makes every **balance total** convert it to BRL at the latest known
exchange rate.

Covered:

1. **Currency on the account.** `accounts.currency`, a three-letter code, NOT NULL,
   default `"BRL"`; allowed values `BRL`, `USD`, `EUR` (one module attribute, so a
   new code is a one-line change). Existing accounts become `BRL`. The account's
   own `balance` and its `balances` rows stay in its currency — nothing is
   converted on write, and changing an account's currency converts no stored value.
2. **Currency select on the account form**, right above "Saldo Inicial (Base)",
   defaulting to BRL. Label exactly `Moeda`; options exactly
   `BRL — Real (R$)`, `USD — Dólar americano (US$)`, `EUR — Euro (€)`. Nothing
   else changes on the form: no helper text under the select, no currency tag
   next to "Saldo Inicial (Base)" or "Saldo Atual (Ajustar)" (how a foreign
   amount reads is CL-113). See the mock, section 1.
3. **Exchange-rate storage.** A new `exchange_rates` table holding, per user and
   currency, the **last known rate** (BRL per 1 unit), the source's quote date and
   when it was fetched. One row per `(user_id, currency)`, replaced on every
   successful fetch. It is a user-owned table under the CL-53 rules (see Approach).
4. **Fetching.** A keyless public source, **Frankfurter** (ECB reference rates,
   `GET https://api.frankfurter.dev/v1/latest?base=USD&symbols=BRL`, answers
   `{"base":"USD","date":"2026-11-27","rates":{"BRL":5.33}}`). Base URL and Req
   options come from config. A refresh runs once at app boot, daily via Oban's
   cron plugin, and right after an account is saved with a non-BRL currency. A
   failed fetch keeps the stored rate untouched, so totals keep working offline.
5. **Conversion in every balance total**, at the latest stored rate:
   - `Accounts.get_total_balance/1`;
   - `Accounting.get_historical_balances/2` (every summed column: income,
     expenses, transfers, balance, final_balance) — the dashboard chart and history;
   - `CashLensWeb.DashboardSummary`: "Saldo Atual" (`total_balance`),
     `monthly_balance` (its `initial_balance_total`) and linked-account group
     totals (`account_entries`);
   - the balances screen totals (`BalanceLive.BalanceData.totals/1`, cash and cards);
   - the accounts screen section totals ("Saldo Total" of "Contas Bancárias e
     Carteiras" and of "Investimentos": `bank_total/2` in
     `AccountLive.Index`, assigns `@bank_total` / `@investment_total`);
   - the month screen's consolidated opening/final balances
     (`MonthLive.MonthData` `consolidated_balances`);
   - the forecast starting balance (`Forecast` `current_balance`, hence every
     projection, the bankruptcy card and the assistant's `forecast` tool).

Not covered (explicit):

- **How a foreign amount is displayed** (per-account cards, "US$" formatting, the
  BRL equivalent next to it, a "rate unknown" hint): CL-113. Per-account figures
  keep rendering their raw number through `format_currency` as today.
- **Transaction-flow reports** — income/expense/category sums built from
  `transactions.amount` (`Transactions.get_monthly_summary`, the month screen's
  category breakdowns, spend rate, historical summary). A USD account's
  transactions are still summed as if BRL there. Converting flows fairly needs the
  rate of each transaction's date, which this task does not store. **Operator
  decision (2026-12-10): CL-112 converts balance totals only; transaction-flow
  reports in another currency stay out, and no follow-up task is opened now.**
- Historical rates: past months are converted at today's rate, not the rate of
  that month.
- Converting recurring-item amounts, installments, credit-card statements,
  Pluggy-synced amounts or import parsing.

## Approach

**Rates context.** A new `CashLens.ExchangeRates` context (schema
`CashLens.ExchangeRates.ExchangeRate`) owns the table and exposes, for a user:
the map of latest rates (always containing `"BRL" => 1`), a conversion of one
amount from a currency to BRL with those rates, and an upsert of a fetched rate.
Conversion multiplies by the rate and rounds half-up to 2 decimal places per
amount, before any summing. **A currency with no stored rate is never counted
as BRL**: its amounts are left out of the converted total and a
`Logger.warning` names the currency (CL-113 will surface it in the UI). A rate
is a positive decimal; anything else is rejected by the changeset.

**Table rules (CL-53, `docs/migration-checklist.md` item 5).** `exchange_rates`
carries `user_id uuid NOT NULL` → `users`, an index on it, a unique index on
`(user_id, currency)`, `ENABLE` + `FORCE ROW LEVEL SECURITY` with the
`user_isolation` policy, and is added to `Ownership.domain_schemas/0`,
`Privacy`'s `@owned` and `@tables` in `test/cash_lens/rls_test.exs`. Reads go
through `Ownership.scope/2`; `user_scoping_audit_test.exs` must pass without
touching its allow-list. The same migration adds `accounts.currency`
(`NOT NULL DEFAULT 'BRL'`, metadata-only on PG ≥ 11). The migration's checklist
outcome is written in the PR / "Completed checks".

**Client.** `CashLens.ExchangeRates.Client` (Req) fetches one currency's
BRL rate and returns `{:ok, %{rate: Decimal, quoted_on: Date}}` or
`{:error, reason}` for a non-200, a timeout or a body without `rates.BRL`. Its
`req_options` come from `config :cash_lens, CashLens.ExchangeRates.Client`; test
config routes them to `Req.Test`, so no test reaches the network.

**Worker.** `CashLens.Workers.RefreshExchangeRatesWorker` (Oban, queue
`default`, `max_attempts: 3`, unique for 1 hour) lists enabled users through a
new `Users.list_enabled_users/0`, and for each one, pinned with
`Repo.with_user/2`, reads the distinct non-BRL currencies of their accounts
(closed ones included). Each distinct currency is fetched **once per run** and
upserted for every user that holds it. A currency whose fetch fails keeps its
stored row and is logged; the job then returns an error so Oban retries. A run
with no foreign-currency account makes no HTTP request.

**Triggers.** `config.exs` adds `Oban.Plugins.Cron` with a daily entry for the
worker (`"0 12 * * *"`, UTC). `Application` enqueues one job at boot when
`config :cash_lens, :refresh_exchange_rates_on_boot` is true (false in test).
`Accounts.create_account/2` and `update_account/3` enqueue one when the saved
account's currency is not BRL.

```mermaid
flowchart TD
  T["Boot / daily cron / account saved in USD"] --> W[RefreshExchangeRatesWorker]
  W --> C{"Any non-BRL account?"}
  C -- no --> D[Done, no request]
  C -- yes --> F["Fetch each currency once (Frankfurter)"]
  F --> OK{"Fetch ok?"}
  OK -- yes --> U["Upsert rate + quote date per user"]
  OK -- no --> K["Keep last known rate, log, Oban retries"]
  U --> S["Totals read latest rate"]
  K --> S
  S --> R{"Rate known?"}
  R -- yes --> V["amount x rate, rounded, summed"]
  R -- no --> X["Left out of the total, warning logged"]
```

**Files touched**

- `priv/repo/migrations/<ts>_add_account_currency_and_exchange_rates.exs` — `accounts.currency`, `exchange_rates` table, indexes, RLS policy.
- `lib/cash_lens/accounts/account.ex` — `currency` field, cast, inclusion validation, list of supported codes.
- `lib/cash_lens/accounts.ex` — converted `get_total_balance/1`; enqueue refresh on non-BRL save; distinct foreign currencies for a user.
- `lib/cash_lens/exchange_rates.ex`, `lib/cash_lens/exchange_rates/exchange_rate.ex`, `lib/cash_lens/exchange_rates/client.ex` — new context, schema, Req client.
- `lib/cash_lens/workers/refresh_exchange_rates_worker.ex` — new worker.
- `lib/cash_lens/users.ex` — `list_enabled_users/0`.
- `lib/cash_lens/ownership.ex`, `lib/cash_lens/privacy.ex` — register the new schema.
- `lib/cash_lens/application.ex` — boot enqueue behind config.
- `lib/cash_lens/accounting.ex` — converted `get_historical_balances/2`.
- `lib/cash_lens/forecast.ex` — converted `current_balance`.
- `lib/cash_lens_web/dashboard_summary.ex` — converted total, monthly balance and group totals.
- `lib/cash_lens_web/live/balance_live/balance_data.ex` — converted totals (rows keep raw values).
- `lib/cash_lens_web/live/month_live/month_data.ex` — converted consolidated balances.
- `lib/cash_lens_web/live/account_live/form_component.ex` — "Moeda" select.
- `lib/cash_lens_web/live/account_live/index.ex` — converted `bank_total/2` (section totals; cards keep raw values).
- `config/config.exs`, `config/test.exs` — Cron plugin, client options, boot flag.
- `test/cash_lens/rls_test.exs` — `exchange_rates` in `@tables`.
- Tests: `test/cash_lens/exchange_rates_test.exs`, `test/cash_lens/exchange_rates/client_test.exs`, `test/cash_lens/workers/refresh_exchange_rates_worker_test.exs`, plus conversion cases in the existing accounts, accounting, forecast, dashboard summary, balance data and month data tests, and form and section-total cases in `test/cash_lens_web/live/account_live/index_test.exs`.
- `AGENTS.md`, `docs/behavior.md` — new context and registry lines.

**Test criteria.** Fixture: a BRL account with final balance 1000.00 and a USD
account with final balance 100.00, rate USD 5.00 stored → every total listed in
Scope reads 1500.00; with no USD rate stored → 1000.00 and a warning is logged.
Client and worker tests stub Frankfurter with `Req.Test` (200 ok, 500, timeout,
malformed body).

## Behavior changes

- added: Accounts — An account has a currency (`BRL` by default; `USD`, `EUR`), and its own balance and balance rows stay in that currency. (CL-112)
- added: Balances and accounting — Every balance total (total balance, dashboard "Saldo Atual" and history, balances-screen totals, accounts-screen section totals, month-screen opening/final balance, forecast starting balance) converts non-BRL accounts to BRL at the latest stored rate, and leaves out a currency with no stored rate. (CL-112)
- added: Balances and accounting — The latest exchange rate per currency is fetched from Frankfurter at boot, daily and when a non-BRL account is saved, and a failed fetch keeps the last known rate. (CL-112)
- changed: Recurring items and forecast — The forecast projects non-credit-card cash flow forward from today, with a daily balance curve, starting from the BRL-converted balance of the accounts. (CL-112)

## Acceptance Criteria

- [ ] **AC-1** — The user can mark an account as USD (or EUR) in the account form; accounts default to BRL and existing ones stay BRL.
- [ ] **AC-2** — The app keeps the latest BRL rate for each currency in use, refreshed at boot and daily, and keeps the last known rate when the source is unreachable.
- [ ] **AC-3** — Every balance total (total balance, dashboard, balance history, balances screen, accounts screen section totals, month screen, forecast) adds a foreign-currency account converted to BRL, never its raw number.
- [ ] **AC-4** — The rates are private per user like every other table.

## Technical Criteria

- [ ] **TC-1** → AC-1 — Account changeset tests: `currency` defaults to `"BRL"`, accepts `"USD"`/`"EUR"`, rejects `"XYZ"`; after migrating, existing rows read `"BRL"`.
- [ ] **TC-2** → AC-1 — A LiveView test in `account_live/index_test.exs` finds a select labelled `Moeda` with the three options of Scope item 2, saves the form with USD, and the reloaded account has `currency == "USD"`; a refresh job is enqueued (`assert_enqueued`).
- [ ] **TC-3** → AC-2 — Client tests with `Req.Test`: a 200 Frankfurter body yields `{:ok, %{rate: 5.33, quoted_on: ~D[2026-11-27]}}`; 500, timeout and a body without `rates.BRL` yield `{:error, _}`.
- [ ] **TC-4** → AC-2 — Worker tests: a run upserts the rate and quote date for each user with a USD account, fetching USD once; a failing fetch leaves the previously stored row unchanged and returns an error; a run with only BRL accounts makes no request.
- [ ] **TC-5** → AC-2 — `config/config.exs` lists `Oban.Plugins.Cron` with `CashLens.Workers.RefreshExchangeRatesWorker`, and `Application` enqueues it at boot only when `:refresh_exchange_rates_on_boot` is true.
- [ ] **TC-6** → AC-3 — With a BRL account at 1000.00 and a USD account at 100.00 with rate 5.00, `Accounts.get_total_balance/1`, `get_historical_balances/2` final_balance, `DashboardSummary.build/2` `total_balance`, `BalanceData.totals/1`, `MonthData.build_single/2` final_balance and `Forecast.project/3` starting_balance all equal 1500.00, and `/accounts` renders `#bank-accounts-total` as R$ 1.500,00 (same fixture with the USD account marked `is_investment`: `#investment-accounts-total` reads R$ 500,00).
- [ ] **TC-7** → AC-3 — The same fixture with no USD rate stored gives 1000.00 in those totals (`#bank-accounts-total` included) and logs a warning naming `USD`.
- [ ] **TC-8** → AC-4 — `rls_test.exs` includes `exchange_rates` and passes; another user's rates are never returned by `ExchangeRates`; `user_scoping_audit_test.exs` passes with its allow-list unchanged.
- [ ] **TC-9** → AC-4 — `mix quality_check` passes.

## Expected Results

- [ ] Saving the account form with "Moeda" = USD persists `currency = "USD"`; existing and new accounts default to `"BRL"`, and an unsupported code is rejected.
- [ ] With a BRL account at 1000.00 and a USD account at 100.00 at rate 5.00, every balance total named in Scope (accounts-screen "Saldo Total" included) equals 1500.00 (TC-6 tests pass).
- [ ] With no USD rate stored, those totals equal 1000.00 and a warning naming USD is logged.
- [ ] `RefreshExchangeRatesWorker` stores the Frankfurter rate and quote date per user, and a failed fetch leaves the last stored rate unchanged (`Req.Test`-stubbed tests pass).
- [ ] The worker is scheduled daily through `Oban.Plugins.Cron` and enqueued at boot outside test.
- [ ] `exchange_rates` has row-level security and is listed in `rls_test.exs`, which passes.
- [ ] `mix quality_check` passes.

## Operator Results Coverage

| Original result | Spec section | Returned result |
|---|---|---|
| Form "Moeda" = USD persists; default BRL; unsupported rejected | Scope 1–2, TC-1, TC-2 | 1 |
| Balance totals = 1500.00 at rate 5.00 | Scope 5, TC-6 | 2 (accounts screen named explicitly) |
| No rate → 1000.00 and warning | Approach "Rates context", TC-7 | 3 |
| Worker stores rate + date; failed fetch keeps rate | Scope 4, Approach "Worker", TC-3, TC-4 | 4 |
| Daily cron + boot enqueue | Approach "Triggers", TC-5 | 5 |
| exchange_rates RLS + rls_test | Approach "Table rules", TC-8 | 6 |
| mix quality_check | TC-9 | 7 |

## Out of Scope

- Display of foreign amounts and BRL equivalents (CL-113).
- Converting transaction-flow reports (income/expense/category/spend rate) — operator decision, no follow-up task for now.
- Per-date historical rates; recurring items, installments, statements, Pluggy.
