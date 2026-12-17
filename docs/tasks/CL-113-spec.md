# CL-113 — Display foreign-currency accounts in the UI

![Mockup](CL-113-mock.html)

## Scope

CL-112 adds `accounts.currency` (`BRL`, `USD`, `EUR`), stores the latest BRL exchange rate and quote date per currency, and converts non-BRL accounts when computing every BRL balance total, leaving out any currency with no stored rate. However, every screen still formats numbers with a hard-coded `R$`, shows no BRL equivalent or rate/date on foreign accounts, gives no currency cue on balance inputs, and does not indicate when a BRL total includes converted foreign accounts (or excludes one whose rate is missing).

Covered:

1. **Currency-aware formatting (`CashLensWeb.Formatters`).** `format_currency/2` (and `format_delta/2`) formats an amount according to its currency code (`"BRL"` → `R$ 1.234,50`, `"USD"` → `US$ 1.234,50`, `"EUR"` → `€ 1.234,50`, with `-` after the symbol for negative amounts, e.g. `US$ -45,00`). The existing 1-arity `format_currency/1` and `format_delta/1` remain as BRL defaults (`"BRL"`), and `format_currency(nil, currency)` renders zero in that currency. It also gains the two caption builders defined in "Conversion notes — exact wording" below, so every screen prints the same strings.
2. **Account form (`AccountLive.FormComponent`, `/accounts/new`, `/accounts/:id/edit`).** Builds on CL-112's `Moeda` select:
   - Shows the selected currency code (`BRL`, `USD`, `EUR`) as a badge next to **both** the `Saldo Inicial (Base)` and `Saldo Atual (Ajustar)` labels, updating live on `phx-change="validate"`.
   - Under the `Moeda` select, shows the form hint (wording table, rows F1–F3).
3. **Accounts screen (`/accounts`, `AccountLive.Index`) and Account detail (`/accounts/:id`, `AccountLive.Show`).**
   - Non-BRL account cards display a currency badge (`USD` / `EUR`) next to the account name.
   - `Saldo Atual` and `Saldo inicial` on the card (and `Saldo` on `/accounts/:id`) are formatted in the account's currency via `format_currency/2`.
   - Directly below `Saldo Atual` on non-BRL cards and below `Saldo` on `/accounts/:id` (Option A in `docs/tasks/CL-113-mock.html`, chosen by the operator on 2026-12-10), show the account caption (rows P1/P2).
   - The "Atualizar com Rendimentos" modal formats its current balance in the account's currency and appends the currency code to its input label (`Novo saldo atual (USD)`).
   - Section totals (`#bank-accounts-total`, `#investment-accounts-total`) show the total note (rows T1–T3) for the currencies of that section, whenever it contains at least one non-BRL account.
4. **Dashboard (`/`, `DashboardSummary`, `PageHTML`).**
   - Non-BRL rows in "Minhas Contas" (`account_row`) show a currency badge (`USD` / `EUR`), the balance in the account's currency, and below it the short caption (rows R1/R2).
   - Linked-account group rows (`account-group-row-*`) whose members include a non-BRL account show the group note (rows G1–G3).
   - The "Saldo Atual" KPI (`#kpi-saldo-atual`) and the "Total em Contas" footer show the total note (rows T1–T3) for the user's active accounts, whenever at least one is non-BRL.
5. **Balances screen (`/balances`, `BalanceLive.Index`, `BalanceData`).**
   - Per-account rows format all columns (`initial_balance`, `income`, `expenses`, `transfers_in`, `transfers_out`, `final_balance`) in the row's account currency, with a currency badge on non-BRL accounts and the short caption (rows R1/R2) under `final_balance`.
   - The totals footer (`#balances-totals-*`) shows the total note (rows T1–T3) for the currencies of the displayed rows, when non-BRL rows are present.
   - The "Ajustar Saldo Final" modal formats `current_balance` and `adjust_diff` in the account's currency and appends the code to the real-balance input label (`Saldo real (USD)`).
6. **Transactions screen (`/transactions`, `TransactionLive.Index`, `TransactionLive.FormComponent`).**
   - Transaction rows, the detail modal (`show_transaction`), and the confirmation modal format `transaction.amount` in the transaction's account currency (`format_currency(amount, currency)`).
   - In the detail modal for a non-BRL transaction, show the transaction caption (rows X1/X2).
   - In the new/edit transaction modal, show the selected account's currency code as a badge next to the `Valor` label, updating when the account select changes (`BRL` when no account is selected).
7. **Month (`/months/:year/:month`, `MonthLive.MonthPanel`) and Forecast (`/forecast`, `ForecastLive.Index`).**
   - When the user has active non-BRL accounts, the consolidated opening and final balance cards on `/months/:year/:month` and `Saldo Atual em Contas` on `/forecast` show the total note (rows T1–T3).

### Conversion notes — exact wording

Rates are shown as `1 <CODE> = R$ <rate with 2 decimals> (<DD/MM/YYYY>)`, e.g. `1 USD = R$ 5,33 (27/11/2026)`: this is the **rate caption**. Currency lists are sorted alphabetically by code (`EUR` before `USD`). "Converted" means currencies of the covered accounts that have a stored rate; "missing" means those that do not (CL-112 leaves them out of the total). Every note containing a missing currency is rendered amber; the others muted grey.

| Row | Where | Condition | Exact text |
|---|---|---|---|
| T1 | Total note (KPI, dashboard footer, `/accounts` sections, `/balances` footer, month cards, forecast) | all converted | `em R$ · inclui conversão: 1 EUR = R$ 6,20 (27/11/2026), 1 USD = R$ 5,33 (27/11/2026)` |
| T2 | same | mixed | `em R$ · inclui conversão: 1 USD = R$ 5,33 (27/11/2026) · sem cotação: EUR (fora do total)` |
| T3 | same | all missing | `em R$ · sem cotação: EUR, USD (fora do total)` |
| G1 | Dashboard group row | all converted | `(em R$, inclui conversão)` |
| G2 | same | mixed | `(em R$, inclui conversão · sem cotação: EUR)` |
| G3 | same | all missing | `(em R$, sem cotação: USD)` |
| P1 | `/accounts` card, `/accounts/:id` | rate stored | `≈ R$ 6.662,50 · 1 USD = R$ 5,33 (27/11/2026)` |
| P2 | same | no rate | `Cotação indisponível — fora dos totais em R$` |
| R1 | Dashboard row, `/balances` row | rate stored | `≈ R$ 6.662,50` |
| R2 | same | no rate | `sem cotação` |
| X1 | Transaction detail modal | rate stored | `Equivalente atual: ≈ R$ -239,85 · 1 USD = R$ 5,33 (27/11/2026)` |
| X2 | same | no rate | `Equivalente atual: sem cotação de USD` |
| F1 | Account form hint | `BRL` selected | `Conta em reais. Nenhuma conversão é aplicada.` |
| F2 | same | non-BRL, rate stored | `O saldo e os lançamentos ficam em USD. Os totais em R$ usam 1 USD = R$ 5,33 (27/11/2026).` |
| F3 | same | non-BRL, no rate | `O saldo e os lançamentos ficam em USD. Ainda não há cotação de USD — a conta fica fora dos totais em R$.` |

T1–T3 come from one function, `CashLensWeb.Formatters.conversion_note(converted, missing)` (converted = list of `{code, rate, date}`, missing = list of codes), which returns `nil` when both lists are empty, so BRL-only users see no note anywhere. G1–G3 come from its short variant `conversion_note_short/2`.

Not covered (explicit):

- Converting transaction-flow reports (monthly income, expenses, category breakdowns, spend rate) — those remain in raw numbers as decided in CL-112.
- Historical per-transaction exchange rates or multi-currency transaction entry with automatic conversion.
- Credit-card statement screens (`credit_card_statement_live`) and installment screens (`installment_live`), which remain BRL-only.

## Approach

**Currency formatting helper.** Extend `CashLensWeb.Formatters` with `format_currency(amount, currency)` and `format_delta(value, currency)` using a currency-symbol map (`"BRL" => "R$"`, `"USD" => "US$"`, `"EUR" => "€"`), keeping Portuguese number formatting (`.` thousands, `,` decimals) and delegating `format_currency/1` and `format_delta/1` to `"BRL"`. Also add the rate-caption helper and `conversion_note/2` / `conversion_note_short/2`, which produce exactly the strings in the wording table; screens never assemble these strings themselves.

```mermaid
flowchart TD
  A["Accounts covered by the total"] --> B{"Any non-BRL?"}
  B -- no --> N["No note (BRL-only)"]
  B -- yes --> C{"Every non-BRL currency has a rate?"}
  C -- yes --> T1["T1: inclui conversão (grey)"]
  C -- some --> T2["T2: inclui conversão · sem cotação (amber)"]
  C -- none --> T3["T3: sem cotação (amber)"]
```

**View-model data.** `DashboardSummary`, `AccountLive.Index`, `AccountLive.Show`, `BalanceLive.Index`, `TransactionLive.Index`, `MonthLive.Show`, and `ForecastLive.Index` read the user's latest stored rates via `CashLens.ExchangeRates` (already introduced by CL-112) so templates receive precomputed BRL equivalents, rate/date metadata, and a list of any active non-BRL currencies missing a stored rate — no queries inside HEEx templates.

**Consistent visual pattern (Option A, operator decision 2026-12-10).** Option B (side-by-side pill with the rate in the card footer) is not implemented. Foreign-currency accounts use a subtle uppercase currency pill (`USD` / `EUR`) next to the account name, render their primary balance in their own currency, and place the BRL equivalent + rate/date directly underneath in muted text (or amber text when the rate is missing). Aggregate BRL totals remain unchanged in layout for BRL-only users and only add the `inclui conversão` caption when at least one non-BRL account is present.

**Files touched**

- `lib/cash_lens_web/formatters.ex` — `format_currency/2`, `format_delta/2`, currency symbol/rate-caption helpers.
- `lib/cash_lens_web/live/account_live/form_component.ex` — dynamic currency code badge on balance labels and rate helper under `Moeda`.
- `lib/cash_lens_web/live/account_live/index.ex` — currency badge, native formatting, BRL equivalent + rate/date (or missing-rate warning) on cards, update-balance modal currency, section total conversion note.
- `lib/cash_lens_web/live/account_live/show.ex` — currency field, formatted balance, BRL equivalent + rate/date.
- `lib/cash_lens_web/dashboard_summary.ex`, `lib/cash_lens_web/controllers/page_html.ex`, `lib/cash_lens_web/controllers/page_html/home.html.heex` — non-BRL `account_row` display, group conversion note, KPI & footer conversion/missing-rate notes.
- `lib/cash_lens_web/live/balance_live/balance_data.ex`, `lib/cash_lens_web/live/balance_live/index.ex` — per-row currency formatting + BRL equivalent, totals conversion note, adjust modal currency.
- `lib/cash_lens_web/live/transaction_live/index.ex`, `lib/cash_lens_web/live/transaction_live/index.html.heex`, `lib/cash_lens_web/live/transaction_live/form_component.ex` — per-transaction currency formatting, detail modal BRL equivalent, form currency label.
- `lib/cash_lens_web/live/month_live/month_data.ex`, `lib/cash_lens_web/live/month_live/month_panel.ex`, `lib/cash_lens_web/live/forecast_live/index.ex` — `inclui conversão` note on consolidated/starting BRL totals when non-BRL accounts exist.
- `docs/behavior.md` — updated UI behavior lines for foreign-currency display.
- Tests: `test/cash_lens_web/formatters_test.exs`, `test/cash_lens_web/live/account_live/index_test.exs`, `test/cash_lens_web/live/account_live/show_test.exs`, `test/cash_lens_web/controllers/page_controller_test.exs`, `test/cash_lens_web/live/balance_live/index_test.exs`, `test/cash_lens_web/live/transaction_live/index_test.exs`, `test/cash_lens_web/live/month_live/show_test.exs`, `test/cash_lens_web/live/forecast_live/index_test.exs`.

**Test criteria.** Unit tests for `Formatters.format_currency/2` (`BRL`, `USD`, `EUR`, negative, nil) and for `conversion_note/2` / `conversion_note_short/2` covering T1–T3, G1–G3 and the `nil` case. LiveView/controller tests with a BRL account and a USD account, run once with a stored USD rate (5.33, 27/11/2026) and once without, asserting the exact wording-table strings: native `US$` formatting on `/accounts`, `/accounts/:id`, `/`, `/balances`, and `/transactions`; P1/R1/X1 with a rate and P2/R2/X2 without; the currency badge on the account form (both labels), the update-balance and adjust modals, and the transaction form; T1 with a rate and T3 without on every total; and no `em R$ ·` text at all for a BRL-only user.

## Behavior changes

- added: Accounts — Non-BRL accounts display their balances in their native currency (`US$`, `€`) alongside the BRL equivalent, exchange rate and quote date (or an unavailable-rate warning) on `/accounts`, `/accounts/:id` and the dashboard. (CL-113)
- added: Balances and accounting — Balance rows on `/balances` and transactions on `/transactions` format amounts in their account's currency, and BRL-converted totals indicate when foreign-currency conversion is included. (CL-113)

## Acceptance Criteria

- [ ] **AC-1** — Currency formatting supports `BRL` (`R$`), `USD` (`US$`), and `EUR` (`€`) without breaking existing `R$` callers.
- [ ] **AC-2** — Foreign-currency accounts show their balance in their own currency alongside the BRL equivalent and rate/date (or a missing-rate warning) on `/accounts`, `/accounts/:id`, `/`, and `/balances`.
- [ ] **AC-3** — Account, balance-adjustment, and transaction forms clearly indicate the account's currency on amount inputs.
- [ ] **AC-4** — Transactions belonging to a foreign-currency account display in that currency, with a current BRL equivalent in the detail modal.
- [ ] **AC-5** — Consolidated BRL totals across `/`, `/accounts`, `/balances`, `/months/:year/:month`, and `/forecast` state when foreign-currency conversion is included (or when a rate is missing).

## Technical Criteria

- [ ] **TC-1** → AC-1 — `test/cash_lens_web/formatters_test.exs` passes for `format_currency/2` and `format_delta/2` across `BRL`, `USD`, `EUR`, negative values, and `nil`.
- [ ] **TC-2** → AC-2 — `account_live/index_test.exs`, `account_live/show_test.exs`, and `page_controller_test.exs` pass, verifying `US$` formatting, `≈ R$` equivalent with rate/date when stored, and the missing-rate warning when absent.
- [ ] **TC-3** → AC-2 — `balance_live/index_test.exs` passes, verifying per-row `US$` formatting and `≈ R$` under `final_balance` for a USD account while BRL rows stay `R$`.
- [ ] **TC-4** → AC-3 — `account_live/index_test.exs`, `balance_live/index_test.exs`, and `transaction_live/index_test.exs` pass, verifying the currency code badge renders on both account-form balance labels (and changes when `Moeda` changes), on the "Atualizar com Rendimentos" and "Ajustar Saldo Final" input labels with `US$`-formatted balances, and next to `Valor` on the transaction form (changing with the account select).
- [ ] **TC-5** → AC-4 — `transaction_live/index_test.exs` passes, verifying `US$` formatting on transaction rows and the current BRL equivalent in the detail modal.
- [ ] **TC-6** → AC-5 — `page_controller_test.exs`, `account_live/index_test.exs`, `balance_live/index_test.exs`, `month_live/show_test.exs`, and `forecast_live/index_test.exs` pass, each asserting T1 (`em R$ · inclui conversão: 1 USD = R$ 5,33 (27/11/2026)`) with a stored USD rate, T3 (`em R$ · sem cotação: USD (fora do total)`) with no USD rate stored, and no `em R$ ·` text for a BRL-only user.
- [ ] **TC-7** → AC-5 — `formatters_test.exs` passes for `conversion_note/2` and `conversion_note_short/2`: all-converted (T1, G1), mixed USD-with-rate + EUR-without (T2, G2), all-missing (T3, G3), and `nil` for empty lists.
- [ ] **TC-8** → AC-1 — `mix quality_check` passes.

## Expected Results

- [ ] `CashLensWeb.Formatters.format_currency/2` formats `BRL` as `R$`, `USD` as `US$`, and `EUR` as `€`, with `formatters_test.exs` passing.
- [ ] On `/accounts`, `/accounts/:id`, and `/`, a USD account renders its balance in `US$` with its `≈ R$` equivalent, rate, and quote date (or an unavailable-rate warning when no rate is stored).
- [ ] The account form, balance-adjustment modal, and transaction form display the selected account's currency code next to their balance/amount input labels.
- [ ] On `/balances` and `/transactions`, rows for a USD account render amounts in `US$`, and the transaction detail modal shows the current BRL equivalent.
- [ ] BRL totals on `/`, `/accounts`, `/balances`, `/months/:year/:month`, and `/forecast` show a conversion note when non-BRL accounts exist (T1 with a rate, T3 `em R$ · sem cotação: USD (fora do total)` without one) and omit it for BRL-only users.
- [ ] `mix quality_check` passes.

## Operator Results Coverage

| Original result | Covered by |
|---|---|
| `format_currency/2` BRL/USD/EUR | Scope 1, TC-1, ER 1 |
| USD balance + `≈ R$`, rate, date or warning on `/accounts`, `/accounts/:id`, `/` | Scope 3–4, P1/P2/R1/R2, TC-2, ER 2 |
| Currency code on account form, adjust modal, transaction form | Scope 2, 3, 5, 6, TC-4, ER 3 |
| `US$` on `/balances`, `/transactions`; BRL equivalent in detail modal | Scope 5–6, X1/X2, TC-3, TC-5, ER 4 |
| Conversion note on BRL totals, absent for BRL-only | Scope 3–5, 7, T1–T3, TC-6, TC-7, ER 5 |
| `mix quality_check` passes | TC-8, ER 6 |
