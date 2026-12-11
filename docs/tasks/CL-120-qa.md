VERDICT: APPROVED

Task: CL-120 — Make closing an account neutral to dashboard, forecast, and accounting calculations
Branch: `meridian/CL-120` @ `3f8637a` (`test(CL-120): use current month balance fixture in AccountLiveTest warning test`)
Date: 2026-12-10

## What was exercised

1. Targeted test run covering all 6 declared test files:
   `mix test test/cash_lens/closed_account_neutrality_test.exs test/cash_lens/forecast_test.exs test/cash_lens_web/live/account_live_test.exs test/cash_lens/accounting_test.exs test/cash_lens_web/controllers/dashboard_limit_test.exs test/cash_lens_web/controllers/dashboard_query_budget_test.exs`
   → `242 tests, 0 failures` (131.4s).
2. Full `mix quality_check` (`ecto.create --quiet`, `ecto.migrate --quiet`, `cash_lens.db.provision`, `compile --warnings-as-errors`, `deps.unlock --unused`, `format --check-formatted`, `credo --strict`, `mix test`) in the task worktree.
3. Independent code inspection of `git diff master...HEAD` across `lib/`, `test/`, and `docs/behavior.md`, plus a full `grep -rn "is_closed" lib/` audit confirming every remaining `is_closed` filter is strictly display-only or explicitly out of scope.

## Technical Criteria Checked

- [x] **TC-1** — verified via targeted run (`242 tests, 0 failures`), `mix quality_check`, and inspection of `lib/cash_lens_web/dashboard_summary.ex` and `test/cash_lens/closed_account_neutrality_test.exs`: `DashboardSummary.build/2` builds `cash_accounts` excluding only `is_credit_card or is_order_ledger`, computes `total_balance` over `cash_accounts`, and filters `is_closed` only for `accounts_with_data` (`:accounts` / `:account_entries`). Test asserts `summary.total_balance == 1850.00 == latest_historical.final_balance` and refutes closed accounts in `summary.accounts`.
- [x] **TC-2** — verified via targeted run, `mix quality_check`, and inspection of `lib/cash_lens/forecast.ex`, `test/cash_lens/forecast_test.exs`, and `test/cash_lens/closed_account_neutrality_test.exs`: `Forecast.current_balance/3` rejects only `is_credit_card or is_order_ledger`. `forecast_test.exs` asserts `projection.starting_balance == 3000.00` (open `1000.00` + closed `2000.00`, excluding credit card `5000.00`), and `closed_account_neutrality_test.exs` asserts `projection.starting_balance == summary.total_balance == latest_historical.final_balance`.
- [x] **TC-3** — verified via targeted run, `mix quality_check`, and inspection of `lib/cash_lens_web/live/account_live/index.ex` and `test/cash_lens_web/live/account_live_test.exs`: `load_accounts/1` passes `all_bank_accounts` and `all_investment_accounts` to `bank_total/2` (which no longer rejects `is_closed`), while `visible_accounts/2` hides closed cards when `show_closed` is `false`. Test asserts `#bank-accounts-total` (`1.300,00`) and `#investment-accounts-total` (`2.500,00`) include closed accounts both with `show_closed` off and on, matching `DashboardSummary.build/2` and `Accounting.get_historical_balances/2` (`3800.00`).
- [x] **TC-4** — verified via targeted run, `mix quality_check`, and inspection of `lib/cash_lens/accounting.ex` and `test/cash_lens/accounting_test.exs`: `rebuild_end_period/1` always extends to `{today.year, today.month}` (bounded below by `start_period`) regardless of `is_closed`, and `heal_active_balances/1` filters only `a.is_order_ledger == false`. Tests assert `rebuild_account_balances/2` generates balance rows through `{today.year, today.month}` for a closed account and `list_latest_balances/1` heals a closed non-order-ledger account missing its current-month balance row.
- [x] **TC-5** — verified via targeted run, `mix quality_check`, and inspection of `test/cash_lens/closed_account_neutrality_test.exs` and `test/cash_lens_web/live/account_live_test.exs`: toggling `is_closed` (`false → true → false`) on a zero-balance account leaves `DashboardSummary.build/2` (`:total_balance`, `:monthly_balance`), `Forecast.project/4` (`:starting_balance`), `/accounts` `#bank-accounts-total`, and `Accounting.get_historical_balances/2` unchanged while hiding/restoring the account in `summary.accounts`.
- [x] **TC-6** — verified via targeted run (`dashboard_limit_test.exs` and `dashboard_query_budget_test.exs` passed with 0 failures and no ceiling increase) and `mix quality_check`: `compile --warnings-as-errors`, `deps.unlock --unused`, `format --check-formatted`, and `credo --strict` (`4027 mods/funs, found no issues`) all passed with zero warnings. Full `mix test` ran `2727 tests, 3 failures, 5 excluded, 1 skipped` (596.4s): 1 transient DB timeout in `test/cash_lens/credit_cards_test.exs:801` (re-ran alone: passed in 0.8s) and 2 pre-existing calendar-dependent failures in untouched `test/cash_lens_web/live/installment_live_test.exs:467,688` (known base-branch drift in Dec 2026, documented under Suggestions). Zero regressions from CL-120.

## Product Acceptance Criteria

- AC-1 — PASS (TC-1)
- AC-2 — PASS (TC-2)
- AC-3 — PASS (TC-3)
- AC-4 — PASS (TC-4, TC-6)
- AC-5 — PASS (TC-5)

## Expected Results Checked

- [x] `DashboardSummary` computes current balance without filtering out `is_closed` accounts, matching the latest total returned by `Accounting.get_historical_balances/2` for the same set of accounts — verified via `test/cash_lens/closed_account_neutrality_test.exs`, `mix quality_check`, and code inspection of `lib/cash_lens_web/dashboard_summary.ex`: `total_balance` sums all non-credit-card, non-order-ledger accounts and equals `List.last(historical).final_balance` (`1850.00`).
- [x] `Forecast.current_balance/3` computes the starting cash balance without filtering out `is_closed` accounts, matching `DashboardSummary` and `Accounting.get_historical_balances/2` — verified via `test/cash_lens/forecast_test.exs`, `test/cash_lens/closed_account_neutrality_test.exs`, and code inspection of `lib/cash_lens/forecast.ex`: `starting_balance` includes closed non-card accounts and matches `DashboardSummary` and `Accounting.get_historical_balances/2`.
- [x] `AccountLive.Index` `bank_total/2` includes closed non-card accounts in the total calculation so it agrees with `DashboardSummary` and `Accounting.get_historical_balances/2` — verified via `test/cash_lens_web/live/account_live_test.exs`, `test/cash_lens/closed_account_neutrality_test.exs`, and code inspection of `lib/cash_lens_web/live/account_live/index.ex`: `bank_total/2` sums without rejecting `is_closed` and `load_accounts/1` feeds it all non-card, non-order-ledger bank/investment accounts regardless of `show_closed`.
- [x] `Accounting.rebuild_end_period/3` and `heal_active_balances/1` handle closed accounts consistently so balance rows for closed accounts are preserved or updated without causing totals to diverge across dashboard, forecast, and historical balances — verified via `test/cash_lens/accounting_test.exs`, `test/cash_lens_web/controllers/dashboard_limit_test.exs`, `test/cash_lens_web/controllers/dashboard_query_budget_test.exs`, and code inspection of `lib/cash_lens/accounting.ex`: `rebuild_end_period/1` (simplified from `/3`) extends through the current month for closed accounts and `heal_active_balances/1` heals all non-order-ledger accounts.
- [x] Automated tests confirm that toggling `is_closed` on a zero-balance account leaves `DashboardSummary`, `Forecast.current_balance/3`, `AccountLive.Index` `bank_total/2`, and `Accounting.get_historical_balances/2` unchanged — verified via `test/cash_lens/closed_account_neutrality_test.exs` and `test/cash_lens_web/live/account_live_test.exs` passing with 0 failures.

## Registry lines checked

Touched areas read via `node scripts/behavior.js area <name>`: **Accounts**, **Recurring items and forecast**, and **Balances and accounting**.

Accounts:
- Accounts are listed as cards, and create/edit open as a modal over the list — pass (`account_live_test.exs` green).
- `is_credit_card` / `is_order_ledger` exclusion from cash-only queries and `/accounts` — pass (`DashboardSummary`, `Forecast`, `AccountLive.Index`, and `Accounting` all continue to exclude credit cards and order-ledger accounts as appropriate; `closed_account_neutrality_test.exs` verifies both are excluded from totals).
- Accounts can be linked to each other — pass (suite green).
- Account detail page at `/accounts/:id` — pass (untouched, suite green).
- Another user's account is never read or changed — pass (`accounts_tenancy_test.exs` green).
- Closing an account requires a zero current balance, and already-closed accounts with a non-zero balance show a warning on `/accounts` — pass (`account_live_test.exs` and `accounts_test.exs` green).

Recurring items and forecast:
- Recurring items derived from history / created by hand, re-synced in background, listed with modals, flash on sync, tenancy — pass (suite green).
- Forecast projects non-credit-card cash flow forward from today with daily balance curve, screen shows projection/upcoming bills/lowest point — pass (`forecast_test.exs` and `forecast_live_test.exs` green; active credit-card filter for synthetic due dates in `forecast.ex:1132` preserved).

Balances and accounting:
- Balance row per account and month chained from previous month; rebuild from scratch; background recalculation; balance adjustment; `/balances` filters; `/months/:year/:month` panel, card-bill/ML expansion, comparison expansion — pass (suite green).
- New line (CL-120): "Closing an account only hides it from active lists; dashboard totals, forecast starting balance, account totals, balance rebuilds, and balance healing include closed non-card, non-order-ledger accounts identically to open ones." — pass (verified across all 5 expected results and `closed_account_neutrality_test.exs`).

## Registry file check

Skipped: this project has no `package.json` or `test:registry` script. Manual check of `git diff master...HEAD -- docs/behavior.md` confirms the single added line is well formed and matches the spec's `## Behavior changes` section.

## Blocking Findings

None.

## Suggestions

- Pre-existing calendar-dependent failures on the base branch (not touched by CL-120): `test/cash_lens_web/live/installment_live_test.exs:467` (expects `"Parcela 81 de 360"`, renders `"Parcela 83 de 360"` as of Dec 2026) and `:688` (10-month financing starting 2026-01 ended Oct 2026). Worth fixing in a separate maintenance task so `mix quality_check` exits 0 without calendar drift.
