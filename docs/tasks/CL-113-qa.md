VERDICT: APPROVED

# CL-113 — QA report (independent verification)

Worktree `/Users/heitor/workspace/cash_lens/.meridian/worktrees/CL-113`, branch head `4ddc39f feat(CL-113): display foreign-currency accounts in the UI`.

## How the system was exercised

The user's dev database has not yet received the CL-112 migration (`accounts.currency` is absent), so the running app was not pointed at it. Instead a throwaway Phoenix instance was booted from the worktree against an isolated database `cash_lens_cl113` (created, migrated and role-provisioned by a QA-only script, bound to `127.0.0.1:4567`, boot rate refresh disabled, dev auto-login as `qa-cl113@example.com`). Seed: `Conta Real` (BRL, initial 1000.00, one −80.00 transaction) and `Conta Dólar` (USD, initial 1250.00, one −45.00 transaction), USD rate 5.33 quoted 27/11/2026. The same data was then driven through three states: rate stored → rate deleted → USD account deleted (BRL-only). Every screen was opened with Playwright; the quoted strings below are read from the accessibility snapshots. Screenshots were taken of `/accounts` (both states), `/`, `/accounts/:id`, `/balances`, the transaction detail modal, the USD account form, `/months/2026/12` and `/forecast` (`tmp_qa_cl113/*.png`).

**Leftovers to clean up (this headless run could not get approval for `kill`/`rm`):** the QA server is still running (`mix run --no-start --no-halt tmp_qa_cl113/serve.exs`, pids 15480/15484, listening on 127.0.0.1:4567) — `kill 15480 15484`; the database `cash_lens_cl113` — `mix run --no-start tmp_qa_cl113/teardown.exs` after the server is down (or `dropdb cash_lens_cl113`); the untracked dirs `tmp_qa_cl113/` and `.playwright-mcp/` in the worktree — delete them before anything stages the worktree wholesale; `assets/node_modules` was installed with `npm ci` (git-ignored, harmless).

`mix quality_check` was run in the worktree (compile with warnings-as-errors, deps.unlock, format check, credo --strict, full ExUnit suite) — see "Test suite" below.

```mermaid
flowchart TD
  S["Seed: BRL 1000 + USD 1250, USD rate 5.33"] --> A["Rate stored"]
  A --> A1["/accounts: US$ 1.205,00 + P1 + T1: pass"]
  A --> A2["/: KPI T1, row R1, footer T1: pass"]
  A --> A3["/balances: US$ cells + R1 + T1, adjust modal USD: pass"]
  A --> A4["/transactions: US$ -45,00 row, modal X1, form badge: pass"]
  A --> A5["/months, /forecast: T1: pass"]
  A --> A6["Account form: USD on both labels + F2: pass"]
  A --> D["Delete USD rate"]
  D --> D1["/accounts: P2 amber + T3, total R$ 920: pass"]
  D --> D2["/, /balances: R2 + T3; modal X2; form F3: pass"]
  D --> D3["/months, /forecast: T3: pass"]
  D --> B["Delete USD account (BRL-only)"]
  B --> B1["/, /accounts, /balances, /months, /forecast: no note: pass"]
```

## Technical Criteria Checked

- [x] TC-1 — verified via `mix quality_check` (full suite, includes `test/cash_lens_web/formatters_test.exs`) and by reading the tests: `format_currency/2` BRL/USD/EUR, minus after the symbol (`US$ -45,00`), `nil` → `US$ 0,00`, `format_delta/2` sign in front; plus a direct read of `lib/cash_lens_web/formatters.ex` (symbol map `BRL→R$`, `USD→US$`, `EUR→€`; 1-arity delegates to `"BRL"`). Suite green.
- [x] TC-2 — verified via the suite (`account_live/index_test.exs`, `account_live/show_test.exs`, `page_controller_test.exs` all green) and in the browser: `/accounts` card `US$ 1.205,00` with badge `USD` and caption `≈ R$ 6.422,65 · 1 USD = R$ 5,33 (27/11/2026)`; `/accounts/:id` `Saldo US$ 1.250,00` with `≈ R$ 6.662,50 · 1 USD = R$ 5,33 (27/11/2026)` (matches the spec's P1 example exactly); dashboard row `US$ 1.205,00` / `≈ R$ 6.422,65`. Without a rate: card and detail show `Cotação indisponível — fora dos totais em R$` in amber, dashboard row shows `sem cotação`.
- [x] TC-3 — verified via the suite (`balance_live/index_test.exs` green) and in the browser: USD row cells `US$ 1.250,00`, `US$ 0,00`, `-US$ 45,00`, `US$ 1.205,00` with `≈ R$ 6.422,65` under the final balance; BRL row stays `R$ 1.000,00` … `R$ 920,00`; without a rate the USD row shows `sem cotação`.
- [x] TC-4 — verified via the suite (`account_live/index_test.exs` "account form shows the currency badge on both balance labels and the hint", `balance_live/index_test.exs` "adjust modal…", `transaction_live/index_test.exs` "transaction form badges Valor…" which drives `render_change` USD→BRL→USD) and in the browser: `/accounts/:usd/edit` shows `USD` next to both `Saldo Inicial (Base)` and `Saldo Atual (Ajustar)` and the F2 hint `O saldo e os lançamentos ficam em USD. Os totais em R$ usam 1 USD = R$ 5,33 (27/11/2026).` (F3 wording after deleting the rate: `… Ainda não há cotação de USD — a conta fica fora dos totais em R$.`); "Atualizar com Rendimentos" modal: `Saldo atual: US$ 1.205,00`, label `Novo saldo atual` + `USD`; "Ajustar Saldo Final" modal: `Saldo Calculado Atual US$ 1.205,00`, `Diferença a Lançar US$ 0,00`, label `Saldo Real no Banco (Extrato Oficial)` + `USD`; `/transactions/:usd/edit` shows `Valor` + `USD`, `/transactions/new` shows `Valor` + `BRL` with no account chosen server-side.
- [x] TC-5 — verified via the suite (`transaction_live/index_test.exs` green) and in the browser: row `US$ -45,00` (BRL row `R$ -80,00`); detail modal `Valor US$ -45,00` + `Equivalente atual: ≈ R$ -239,85 · 1 USD = R$ 5,33 (27/11/2026)`; after deleting the rate: `Equivalente atual: sem cotação de USD`.
- [x] TC-6 — verified via the suite (`page_controller_test.exs`, `account_live/index_test.exs`, `balance_live/index_test.exs`, `month_live/show_test.exs`, `forecast_live/index_test.exs` green) and in the browser, all five screens: with a rate, every total carries `em R$ · inclui conversão: 1 USD = R$ 5,33 (27/11/2026)` (dashboard KPI and "Total em Contas" footer, `/accounts` "Saldo Total" R$ 7.342,65, `/balances` totals footer, `/months/2026/12` opening R$ 7.662,50 and final R$ 7.342,65 cards, `/forecast` "Saldo Atual em Contas"); without a rate every one reads `em R$ · sem cotação: USD (fora do total)` in amber and the totals drop to the BRL-only figures (R$ 920,00 / R$ 1.000,00); BRL-only user: zero occurrences of `em R$`, `sem cotação`, `conversão` or `US$` on `/`, `/accounts`, `/balances`, `/months/2026/12`, `/forecast`.
- [x] TC-7 — verified via the suite (`formatters_test.exs` has `conversion_note/2` and `conversion_note_short/2` cases for T1/G1, T2/G2 mixed, T3/G3 and `nil`) and by reading `Formatters.conversion_note/2` / `conversion_note_short/2`: sorted codes, `nil` for `([], [])`.
- [x] TC-8 — `mix quality_check` run in the worktree: compile (warnings-as-errors), `deps.unlock --unused`, `format --check-formatted`, `credo --strict` (no issues) all pass; the ExUnit step ends `2950 tests, 2 failures, 5 excluded, 1 skipped`. Both failures are in `test/cash_lens_web/live/installment_live_test.exs` (lines 528 and 749), a file — and a feature — the branch does not touch (`git diff master...HEAD -- lib/cash_lens/installments* lib/cash_lens_web/live/installment_live test/.../installment_live_test.exs test/support` is empty), and both are date-drift: the test at 528 anchors "81 paid parcels" on a Sep/2026 statement and now reads `Parcela 83 de 360`; the one at 749 lists a 10-parcel financing started 2026-01-15 that is fully paid by Dec/2026 and no longer listed. They fail identically on master today and are deterministic (re-run in isolation: same two failures). Counted as a pre-existing board-state issue, not a regression of this task — see Suggestions. The eight CL-113 test files plus `exchange_rates_test.exs` were re-run alone: `258 tests, 0 failures`.

## Product Acceptance Criteria

- AC-1 — PASS (TC-1, TC-8)
- AC-2 — PASS (TC-2, TC-3)
- AC-3 — PASS (TC-4)
- AC-4 — PASS (TC-5)
- AC-5 — PASS (TC-6, TC-7)

## Expected Results Checked

- [x] `CashLensWeb.Formatters.format_currency/2` formats BRL as R$, USD as US$, EUR as €, `formatters_test.exs` passing — verified via suite + source read.
- [x] On `/accounts`, `/accounts/:id`, `/` a USD account renders in US$ with ≈ R$ equivalent, rate and quote date stacked below (or the unavailable-rate warning) — verified via Playwright on all three screens in both states (strings quoted under TC-2). Option A layout confirmed (caption directly under "Saldo Atual").
- [x] Account form, balance-adjustment modal and transaction form show the selected account's currency code next to the balance/amount labels — verified via Playwright (details under TC-4).
- [x] On `/balances` and `/transactions` USD rows render in US$; the detail modal shows the current BRL equivalent — verified via Playwright (TC-3, TC-5).
- [x] BRL totals on `/`, `/accounts`, `/balances`, `/months/:year/:month`, `/forecast` show T1 with a rate, `em R$ · sem cotação: USD (fora do total)` without one, and nothing for a BRL-only user — verified via Playwright across the three seeded states (TC-6).
- [x] `mix quality_check` passes — run in the worktree: every static step passes and the suite is green except two pre-existing, date-dependent failures in `installment_live_test.exs`, untouched by this branch and failing identically on master today (details under TC-8). Judged met for this task; the clock-drift fix is a separate follow-up.

## Test suite

`mix quality_check` (background run from the worktree, test DB `cash_lens_test`): credo `4229 mods/funs, found no issues`; ExUnit `Finished in 531.8 seconds — 2950 tests, 2 failures, 5 excluded, 1 skipped` (the two installment date-drift failures described under TC-8; exit code 2 comes from them alone). CL-113 files alone: `258 tests, 0 failures`. Pre-existing warnings in unrelated test files (unused `user` bindings in `categories_test.exs`/`accounts_test.exs`, unused alias in `forecast_live_test.exs`) are not introduced by this branch; the CL-113 `transaction_live/index_test.exs` carries two unused imports (`AccountsFixtures`, `CategoriesFixtures`) — warnings only, the test build does not use `--warnings-as-errors`.

## Registry lines checked

Areas touched (from `## Scope` / `## Behavior changes`): Accounts, Balances and accounting, Transactions.

Accounts (`node scripts/behavior.js area Accounts`):
- Accounts listed as cards, create/edit open as a modal over the list — pass (`/accounts`, `/accounts/:id/edit` modal).
- `is_credit_card` flag; cash-only queries exclude card and order-ledger accounts — not exercised (no card/order-ledger accounts in seed); untouched by the diff.
- Accounts can be linked — not exercised in the browser; covered by `page_controller_test.exs` group-row G1/G3 case, green.
- Account detail page at `/accounts/:id` — pass.
- Reactivate-closed-account modal (CL-121) — not exercised; untouched.
- Another user's account is never read or changed — suite green (`accounts_tenancy_test.exs`); all CL-113 reads go through `Ownership.scope`/`rate_details_for(user, …)`.
- Closing requires zero balance; closed non-zero warning (CL-119) — not exercised; untouched.
- Account has a currency, BRL default, USD/EUR; balance and balance rows stay in that currency (CL-112) — pass (`/balances` USD row stays `US$ 1.250,00 → US$ 1.205,00`).
- (new, CL-113) Non-BRL accounts display native balances alongside BRL equivalent/rate/date or warning on `/accounts`, `/accounts/:id`, dashboard; form, update-balance modal and transaction form show the code — pass (this task).

Balances and accounting:
- Balance row per account and month, chained — pass (seed rebuilt, rows shown).
- Rebuild from scratch; background recalculation; gap booked as rendimento/correção — adjust modal opened and renders; not applied (unchanged by diff).
- `/balances` filters kept in the URL (CL-80) — pass.
- `/months/:year/:month` shows one month's panel — pass.
- Month Despesas card-bill / ML breakdown (CL-89); comparison row expansion (CL-95) — not exercised; untouched.
- Closed-account neutrality (CL-120) — suite green.
- Every balance total converts non-BRL at the latest stored rate and leaves out a currency without one (CL-112) — pass: totals 7.342,65 with rate, 920,00 without.
- Rate fetched at boot/daily/on save (CL-112) — not exercised (boot refresh deliberately disabled in the QA instance); untouched.
- (new, CL-113) `/balances` rows and `/transactions` amounts in account currency; BRL totals indicate conversion / missing rate; BRL-only users see no note — pass (this task).

Transactions (lines touching money formatting):
- Every money input uses the cents mask and shows `1.234,56` (CL-114) — pass (adjust modal input shows `1.205,00`; transaction form placeholder `-150,00`).
- Transaction items are informational — untouched.

## Registry file check

No `package.json` at the project root, so there is no `test:registry` script to run. The two lines the diff adds to `docs/behavior.md` both name CL-113 (this task) and follow the area's line format.

## Blocking Findings

None.

## Suggestions

- Board-state, not this task: `test/cash_lens_web/live/installment_live_test.exs:528` ("parcelas pagas reaches a contract that began before the statement") and `:749` ("listing shows type badges, outstanding balance and payoff month") fail on any run after Nov/2026 because they pin dates relative to a fixed 2026 calendar; they fail on master too. Open a small task to anchor those fixtures on `Date.utc_today()` so `mix quality_check` is green again.
- `/transactions/new` with no account chosen: the `Conta Bancária / Cartão` select has no prompt option, so the browser shows the first account (here `Bank US - Conta Dólar`) as selected while the `Valor` badge reads `BRL` (the spec's "BRL when no account is selected" rule). Submitting untouched would store the amount in the USD account under a BRL-labelled field. Not a spec violation (the implementation follows the wording), but worth a follow-up: add a prompt to the select or derive the default badge from the option the browser will submit.
- `test/cash_lens_web/live/transaction_live/index_test.exs` imports `CashLens.AccountsFixtures` and `CashLens.CategoriesFixtures` without using them (compile warnings in the test run). Drop them.
- On the dashboard "Minhas Contas" row the account name is truncated (`Conta …`) at the card's width once the `USD` pill is added; consider a smaller min-width or placing the pill on its own line.

## Suite output

```
Checking 377 source files ... 4229 mods/funs, found no issues.   (credo --strict)
Finished in 531.8 seconds (30.2s async, 501.5s sync)
2950 tests, 2 failures, 5 excluded, 1 skipped                      (full suite)
  1) installment_live_test.exs:749  assert html =~ "FINANC AUTO"   (paid off by Dec/2026, not listed)
  2) installment_live_test.exs:528  "Parcela 81 de 360" vs rendered "Parcela 83 de 360"
Finished in 49.7 seconds
258 tests, 0 failures                                               (CL-113 files + exchange_rates_test.exs)
```
