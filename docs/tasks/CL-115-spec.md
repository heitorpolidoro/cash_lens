# CL-115 — Card Balanço do dashboard = receitas − despesas do mês

## Scope
Fix the `monthly_balance` calculation in `CashLensWeb.DashboardSummary.build/2` (`lib/cash_lens_web/dashboard_summary.ex`) so the dashboard's "Balanço (<mês>)" card reports the month's net income minus expenses (`summary.income - summary.expenses`) instead of the active-account balance delta (`total_balance - initial_balance_total`), and remove the now-unused `balance_account_ids` and `initial_balance_total` bindings. Add a regression test in `test/cash_lens_web/controllers/page_controller_test.exs`.

Explicitly out of scope:
- Changes to `CashLens.Accounting`, `Transactions.get_monthly_summary/4`, or `Transactions.get_historical_summary/2`.
- Changes to the layout, labels, or styling of `lib/cash_lens_web/controllers/page_html/home.html.heex`.
- Changes to `CashLens.Assistant.ScreenContext`, which already reads `monthly_balance` from `DashboardSummary.build/2`.

## Approach
- **Behavior**: In `DashboardSummary.build/2`, compute `monthly_balance` as `Decimal.sub(summary.income, summary.expenses)` using the `summary` map already returned by `Transactions.get_monthly_summary(user, nil, %{}, summary_opts)`. Previously, subtracting the sum of `initial_balance` of active accounts from `total_balance` measured the balance change across active accounts, which miscounted transfers crossing the active-account boundary (e.g., a redemption from a closed account into an active account) as monthly result. With this change, the Balanço card, the Receitas/Despesas cards, the `#monthly-balance-table` current-month row, and `ScreenContext` all report the same net result. Remove `balance_account_ids` and `initial_balance_total` since they have no other consumer.
- **Files touched**:
  - `lib/cash_lens_web/dashboard_summary.ex` — set `monthly_balance: Decimal.sub(summary.income, summary.expenses)` and remove `balance_account_ids` and `initial_balance_total`.
  - `test/cash_lens_web/controllers/page_controller_test.exs` — add a regression test verifying `monthly_balance` equals `monthly_income - monthly_expenses` and matches the rendered Balanço card and `#monthly-balance-table` when a transfer from a closed account to an active account is present in the current month.
- **Test criteria**:
  - The new regression test in `test/cash_lens_web/controllers/page_controller_test.exs` passes.
  - Existing tests in `test/cash_lens_web/controllers/page_controller_test.exs`, `test/cash_lens/assistant/screen_context_test.exs`, and `test/cash_lens/order_ledger_exclusion_test.exs` pass.
  - `mix compile --warnings-as-errors`, `mix format --check-formatted`, and `mix credo --strict` pass.

## Behavior changes
none

## Acceptance Criteria
- [ ] **AC-1** — The dashboard's "Balanço (<mês>)" card displays the month's net result (`Receitas - Despesas`), matching the Receitas/Despesas cards, the month-by-month table, and the assistant's screen context, without counting transfers from closed accounts as monthly result.

## Technical Criteria
- [ ] **TC-1** → AC-1 — `CashLensWeb.DashboardSummary.build/2` in `lib/cash_lens_web/dashboard_summary.ex` computes `monthly_balance` as `Decimal.sub(summary.income, summary.expenses)` and removes `balance_account_ids` and `initial_balance_total`.
- [ ] **TC-2** → AC-1 — A regression test in `test/cash_lens_web/controllers/page_controller_test.exs` with current-month income, expenses, and a transfer from a closed account into an active account passes, asserting `conn.assigns.monthly_balance` equals `Decimal.sub(conn.assigns.monthly_income, conn.assigns.monthly_expenses)` and matches both the Balanço card and the current-month row in `#monthly-balance-table`.
- [ ] **TC-3** → AC-1 — `test/cash_lens/assistant/screen_context_test.exs` passes, confirming `CashLens.Assistant.ScreenContext` reflects the updated `monthly_balance`.
- [ ] **TC-4** → AC-1 — `mix compile --warnings-as-errors`, `mix format --check-formatted`, and `mix credo --strict` pass with zero errors or warnings.

## Expected Results
- [ ] `DashboardSummary.build/2` in `lib/cash_lens_web/dashboard_summary.ex` sets `monthly_balance` to `Decimal.sub(summary.income, summary.expenses)` and removes `balance_account_ids` and `initial_balance_total`.
- [ ] A regression test in `test/cash_lens_web/controllers/page_controller_test.exs` passes, proving that `monthly_balance` equals `monthly_income - monthly_expenses` and matches the Balanço card and `#monthly-balance-table` when a transfer from a closed account enters an active account.
- [ ] `test/cash_lens/assistant/screen_context_test.exs` passes with the updated `DashboardSummary.build/2`.
- [ ] `mix compile --warnings-as-errors`, `mix format --check-formatted`, and `mix credo --strict` pass with zero warnings or errors.

## Out of Scope
- Modifying `CashLens.Accounting`, `Transactions.get_monthly_summary/4`, `Transactions.get_historical_summary/2`, `home.html.heex`, or `CashLens.Assistant.ScreenContext`.
