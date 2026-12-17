VERDICT: APPROVED

## Blocking Findings
None.

## Suggestions
- `lib/cash_lens_web/live/account_live/index.ex:482` / `lib/cash_lens_web/live/balance_live/index.ex:689-699`: the spec's Scope 3/5 wording shows the code in parentheses in the label (`Novo saldo atual (USD)`, `Saldo real (USD)`). The implementation shows a currency pill after the label instead, and the adjust modal keeps its old label text `Saldo Real no Banco (Extrato Oficial)`. TC-4 and the mock both describe a badge, so this is acceptable. Worth confirming with the operator in QA.
- `lib/cash_lens_web/live/balance_live/index.ex:694-699` and `transaction_live/form_component.ex:1017-1022` hand-roll the same badge markup as `CoreComponents.input`'s new `currency` badge (`badge badge-ghost badge-sm text-[10px] font-black uppercase`). A small shared `label_currency_badge` component in `CurrencyComponents` would remove the three copies.
- `Formatters.short_caption/3` takes a `currency` argument and never uses it. That keeps the API uniform with the other caption functions, but it could be dropped.
- `AccountLive.FormComponent.update/2` calls `ExchangeRates.rate_details_for/2` with every supported currency, so every form update runs a rate query, even for BRL-only users. This is harmless at this scale.
- The 2 full-suite failures (`test/cash_lens_web/live/installment_live_test.exs:528` and `:749`) depend on the calendar date and have nothing to do with this branch, which does not touch installment code. Master has no newer changes to those files either. Open a follow-up task to pin `today` in those tests.

## What was reviewed
- Diff `master...HEAD`: 3 commits, 32 files, +2010/-75 (20 lib/doc files at about +700/-75, 9 test files at +626, plus spec, mock and review docs). Working tree clean apart from this report.
- Spec `docs/tasks/CL-113-spec.md`: Scope, wording table T/G/P/R/X/F, TC-1..TC-8, Behavior changes.

## Architecture
- The formatting strings live only in `CashLensWeb.Formatters` (`conversion_note/2`, `conversion_note_short/2`, `account_caption/3`, `short_caption/3`, `transaction_caption/3`, `currency_form_hint/2`), as the spec requires. Screens never build them.
- The new `CashLensWeb.CurrencyComponents` (imported via `html_helpers`) only places the strings and colours them: grey normally, amber `text-warning` when a rate is missing.
- `ExchangeRates.rate_details_for/2` returns `%{}` without a query when every currency is BRL. `rates_of/1` derives the existing `rates()` map, so each screen reads rates once for both totals and captions. No queries run inside HEEx. Data is precomputed in `DashboardSummary`, `BalanceData`, `MonthData`, and in each LiveView's mount/load.
- Ownership scoping (`Ownership.scope(user)`) is kept in the new query.
- `ForecastLive.Index` now passes `accounts:` and `rates:` to `Forecast.project/4`, an option that already exists. The note's currencies (non-card, non-order-ledger accounts) match what `current_balance` sums.
- `TransactionLive.Index` maps `account_id => currency` from `Accounts.list_accounts/1`. That list includes closed accounts by default (`include_closed: true`), so transactions on closed USD accounts still format correctly. The map is refreshed on `:account_reactivated`.
- `format_currency/1` and `format_delta/1` delegate to `"BRL"` and give the same output as before for existing callers.

## Technical criteria
- TC-1: `formatters_test.exs` covers `format_currency/2` (BRL/USD/EUR, negative, nil amount, nil currency) and `format_delta/2` (+, -, 0). Met.
- TC-2: `account_live/index_test.exs` (US$ card, badge, P1, P2), `account_live/show_test.exs` (new: P1, P2, BRL with no caption), `page_controller_test.exs` (row US$ + R1, R2). Met.
- TC-3: `balance_live/index_test.exs` (new): USD row in US$ with `≈ R$ 533,00`, BRL row stays R$ with no `≈`. Met.
- TC-4: account form badges `["BRL","BRL"]` change to `["USD","USD"]` on `render_change`, with hints F1/F2/F3. The update-balance modal shows a USD badge and US$ balance. The adjust modal shows a USD badge, US$ balance and `+US$ 50,00` diff. The transaction form badge follows the account select (USD → BRL → USD). Met.
- TC-5: `transaction_live/index_test.exs`: rows in US$ and R$, detail modal in US$ with X1 `≈ R$ -239,85 · 1 USD = R$ 5,33 (27/11/2026)`, X2, no equivalent for BRL, confirm modal in US$. Met.
- TC-6: T1, T3 and the no-note case are asserted in page_controller (KPI and footer), account index (bank section; the investment section without USD shows no note), balance index (cash totals), month show (opening/final) and forecast (starting balance). Met.
- TC-7: `conversion_note/2` covers T1/T2/T3/nil and `conversion_note_short/2` covers G1/G2/G3/nil. Met.
- TC-8: I ran `mix quality_check`. It got through compile/format/credo to the test suite: 2950 tests, 2 failures, both in `installment_live_test.exs` (calendar date dependent, pre-existing, out of scope, files untouched). No failure is in code or tests touched by this branch.

## Behavior registry
`docs/behavior.md` gains exactly two lines, both tagged (CL-113), under Accounts and under Balances and accounting. They match the spec's two `## Behavior changes` entries. The registry lines add a little detail (form badges; the "currency without a rate is left out / BRL-only sees no note" clause), which is consistent with the spec's Scope. No mismatch in either direction.

## Security
These are display-only changes. Currency codes come from the stored account (validated by the CL-112 changeset) and are rendered through HEEx escaping. The new rate query is user-scoped. No new inputs, no injection surface, no secrets.
