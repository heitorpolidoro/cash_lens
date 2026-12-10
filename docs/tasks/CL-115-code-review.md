# Code Review — CL-115

VERDICT: APPROVED

## Summary

Reviewed the changes on branch `meridian/CL-115` against `docs/tasks/CL-115-spec.md` (`3 files changed, 97 insertions(+), 7 deletions(-)` across `docs/tasks/CL-115-spec.md`, `lib/cash_lens_web/dashboard_summary.ex`, and `test/cash_lens_web/controllers/page_controller_test.exs`, plus untracked `docs/tasks/CL-115-spec-review.md`).

## Technical Criteria Verification

- **TC-1 → AC-1**: Verified in `lib/cash_lens_web/dashboard_summary.ex:82-95`. `DashboardSummary.build/2` now computes `monthly_balance: Decimal.sub(summary.income, summary.expenses)` and removes the unused `balance_account_ids` and `initial_balance_total` bindings. A concise comment explains why active-account balance delta is not used.
- **TC-2 → AC-1**: Verified in `test/cash_lens_web/controllers/page_controller_test.exs:178-228`. The new regression test sets up an active account and a closed account, current-month income (`1000.00`), expense (`-300.00`), and a `transfer`-categorized transfer (`-500.00` from closed to `+500.00` active), then asserts `conn.assigns.monthly_balance == Decimal.sub(income, expenses)` (`700.00`), `"R$ 700,00"` (and not `"R$ 1.200,00"`) in the Balanço card, and `"R$ 700,00"` in the current-month row of `#monthly-balance-table`.
- **TC-3 → AC-1**: Static check via `rg` confirms `lib/cash_lens/assistant/screen_context.ex:163` and `test/cash_lens/assistant/screen_context_test.exs:62` read `data.monthly_balance` directly from `DashboardSummary.build/2`. Note: `mix test` could not run in this environment because PostgreSQL is not running on port 5432 (`DBConnection.ConnectionError` on `CashLens.MigrationRepo`); runtime test execution is deferred to QA review.
- **TC-4 → AC-1**: Ran `mix compile --warnings-as-errors && mix format --check-formatted && mix credo --strict`; all three passed with exit code 0 (`4015 mods/funs, found no issues`).

## Architecture, Security & Behavior Registry

- Out-of-scope modules (`CashLens.Accounting`, `Transactions.get_monthly_summary/4`, `Transactions.get_historical_summary/2`, `home.html.heex`, `CashLens.Assistant.ScreenContext`) are untouched.
- `docs/behavior.md` is untouched, matching `## Behavior changes: none` in `docs/tasks/CL-115-spec.md`.
- No security, scoping, or lint issues introduced.

## Blocking Findings

None.

## Suggestions

None.
