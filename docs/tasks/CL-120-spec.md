# CL-120 — Make closing an account neutral to dashboard, forecast, and accounting calculations

## Scope

Part 2 of CL-116. Make `Account.is_closed` strictly a display/active-list visibility flag with zero effect on cash balances, totals, forecasts, or balance-chain maintenance.

Included:
- `CashLensWeb.DashboardSummary`: compute `total_balance`, `initial_balance_total`, and `monthly_balance` over all non-credit-card, non-order-ledger accounts regardless of `is_closed`, while continuing to hide closed accounts from the visible dashboard account list (`:accounts` and `:account_entries`).
- `CashLens.Forecast`: compute `current_balance/3` (the forecast starting balance) over all non-credit-card, non-order-ledger accounts regardless of `is_closed`.
- `CashLensWeb.AccountLive.Index`: include closed non-credit-card, non-order-ledger accounts in `:bank_total` and `:investment_total` (via `bank_total/2` and `load_accounts/1`), regardless of the `show_closed` toggle, while keeping closed account cards hidden unless `show_closed` is enabled.
- `CashLens.Accounting`: make `rebuild_end_period/3` and `heal_active_balances/1` treat closed accounts the same as open accounts so every non-order-ledger account maintains a balance chain through the current month and totals never diverge across `DashboardSummary`, `Forecast`, `AccountLive.Index`, and `Accounting.get_historical_balances/2`.
- Automated tests covering the neutrality invariant and updating existing tests that asserted the old exclusion behavior.

Explicitly out of scope:
- Blocking closure of accounts with a non-zero balance (Part 1 of CL-116).
- Prompting to reactivate a closed account when a transaction, transfer, or balance adjustment changes its balance (Part 3 of CL-116).
- Prompting to reactivate a closed account on import (`CashLens.Imports.importable_for?/2`, Part 4 of CL-116).
- Filtering active credit cards for future synthetic statement due dates in `Forecast` (`is_credit_card and not is_closed`) or for `CreditCards.closed_without_statement/1` alerts.
- Visibility of closed accounts in active lists (`DashboardSummary` "Minhas Contas", `/accounts` when `show_closed` is `false`, `Accounts.list_bank_accounts/2` and `Accounts.list_credit_cards/2` default `include_closed: false`).

## Approach

### Behavior

1. **Dashboard totals (`CashLensWeb.DashboardSummary`)**
   - Separate the cash-account set used for totals from the visible account list:
     - `cash_accounts` includes every account in `all_accounts` where `not is_credit_card and not is_order_ledger` (both open and closed).
     - Each cash account's balance is its `latest_balances` `final_balance`, falling back to `account.balance` if no balance row exists.
     - `total_balance` sums those balances across all `cash_accounts`.
     - `balance_account_ids` and `initial_balance_total` (and therefore `monthly_balance = total_balance - initial_balance_total`) use the same `cash_accounts` set. Because every non-order-ledger account has a current-month balance row, a closed account with no transactions in the current month has `initial_balance == final_balance` and contributes `0` to `monthly_balance` even if it carries a legacy non-zero balance.
     - `:accounts` and `:account_entries` continue to reject `is_closed` accounts so closed accounts stay hidden from "Minhas Contas".

2. **Forecast starting balance (`CashLens.Forecast`)**
   - `current_balance/3` rejects only `is_credit_card` and `is_order_ledger` accounts, no longer rejecting `is_closed`.
   - Future credit-card billing projections (`is_credit_card and not is_closed`) remain unchanged so closed credit cards do not emit future synthetic due dates.

3. **Accounts screen totals (`CashLensWeb.AccountLive.Index`)**
   - `load_accounts/1` fetches all non-card, non-order-ledger accounts once via `Accounts.list_bank_accounts(user, include_closed: true)` and partitions them by `is_investment` into all investment accounts and all bank accounts.
   - `bank_total/2` removes `Enum.reject(& &1.is_closed)` and sums the current balance of every account passed to it.
   - `:bank_total` is computed from all non-investment bank accounts (open and closed), and `:investment_total` is computed from all investment accounts (open and closed). Thus `bank_total + investment_total` agrees with `DashboardSummary.total_balance`, `Forecast.current_balance/3`, and the latest `final_balance` of `Accounting.get_historical_balances/2`, regardless of whether `show_closed` is `true` or `false`.
   - `:bank_accounts` and `:investment_accounts` assigned to the template still hide closed accounts when `socket.assigns.show_closed` is `false`, so toggling `show_closed` changes only card visibility and never changes the totals.

4. **Balance rebuild and self-healing (`CashLens.Accounting`)**
   - `rebuild_end_period` always ends at the current month `{today.year, today.month}` (clamped to `max(end_period, start_period)`), removing the `if account.is_closed` branch that previously stopped at the newest transaction month. Rebuilding a closed account therefore preserves its chain through the current month, matching open accounts.
   - `heal_active_balances/1` removes `a.is_closed == false` from its query (retaining `a.is_order_ledger == false`) so any non-order-ledger account missing a balance row for `{today.year, today.month}` is healed in the same single set-based probe. Update its `@doc` comment accordingly.
   - Together, these ensure that every non-card, non-order-ledger account (open or closed) has a current-month balance row, so `Accounting.get_historical_balances/2` (which already sums all non-credit-card balance rows without filtering `is_closed`) always agrees with `DashboardSummary.total_balance`, `Forecast.current_balance/3`, and `AccountLive.Index` (`bank_total + investment_total`) for both zero-balance and legacy non-zero closed accounts.

### Files Touched

- `lib/cash_lens_web/dashboard_summary.ex` — Compute `total_balance`, `balance_account_ids`, `initial_balance_total`, and `monthly_balance` from all non-card, non-order-ledger accounts (including `is_closed`), while keeping `:accounts` and `:account_entries` filtered to open accounts.
- `lib/cash_lens/forecast.ex` — Remove `is_closed` exclusion from `current_balance/3`.
- `lib/cash_lens_web/live/account_live/index.ex` — Load all bank/investment accounts once with `include_closed: true`, compute `:bank_total` and `:investment_total` over all of them (removing `Enum.reject(& &1.is_closed)` from `bank_total/2`), and filter only the displayed `:bank_accounts` and `:investment_accounts` lists by `show_closed`.
- `lib/cash_lens/accounting.ex` — Remove the `is_closed` branch from `rebuild_end_period` so closed accounts rebuild through the current month, and remove `a.is_closed == false` from `heal_active_balances/1` (updating its docstring).
- `test/cash_lens/accounting_test.exs` — Update the two tests asserting the old closed-account exclusion in `heal_active_balances/1` and `rebuild_account_balances/2` to assert consistent healing and rebuilding through the current month.
- `test/cash_lens/forecast_test.exs` — Update the `starting_balance` test to assert that closed non-card accounts are included while credit cards remain excluded.
- `test/cash_lens_web/controllers/dashboard_limit_test.exs` — Pass `heal: false` to `Accounting.get_historical_balances/2` in the 12-month window limit test so the 15-month fixture window (`2025-01`..`2026-03`) is tested without healing up to today.
- `test/cash_lens_web/controllers/dashboard_query_budget_test.exs` — Ensure the closed fixture account has a current-month balance row before measuring steady-state `/` query budget (and update the comment explaining that closed accounts are still excluded from "Minhas Contas").
- `test/cash_lens_web/live/account_live_test.exs` — Add tests confirming `#bank-accounts-total` and `#investment-accounts-total` include closed accounts regardless of `show_closed`, and that toggling `is_closed` on a zero-balance account leaves totals unchanged.
- `test/cash_lens/closed_account_neutrality_test.exs` — Add cross-module tests confirming that (a) `DashboardSummary`, `Forecast.project/4` (`starting_balance`), `AccountLive.Index` (`bank_total + investment_total`), and `Accounting.get_historical_balances/2` agree when a closed account has a balance, and (b) toggling `is_closed` on a zero-balance account leaves all four calculations unchanged while hiding the account from `DashboardSummary.accounts`.

### Test Criteria

- Cross-module neutrality test in `test/cash_lens/closed_account_neutrality_test.exs`:
  - With an open cash account and a closed cash account (both with balances), `DashboardSummary.build/2` `:total_balance`, `Forecast.project/4` `:starting_balance`, and the latest `final_balance` from `Accounting.get_historical_balances/2` are equal, while `DashboardSummary.build/2` `:accounts` omits the closed account.
  - Toggling `is_closed` between `false` and `true` on a zero-balance account (and rebuilding balances) leaves `DashboardSummary.build/2` (`:total_balance`, `:monthly_balance`), `Forecast.project/4` (`:starting_balance`), `Accounting.get_historical_balances/2`, and `/accounts` `#bank-accounts-total` unchanged.
- `test/cash_lens/accounting_test.exs`:
  - `rebuild_account_balances/2` on a closed account with historical transactions generates balance rows through the current month `{today.year, today.month}`.
  - `heal_active_balances/1` rebuilds a closed non-order-ledger account that is missing its current-month balance row, while keeping the probe at 1 SQL query when all accounts are healthy.
- `test/cash_lens/forecast_test.exs`:
  - `Forecast.project/1` `:starting_balance` includes closed non-card accounts and still excludes credit-card accounts.
- `test/cash_lens_web/live/account_live_test.exs`:
  - `#bank-accounts-total` includes closed non-investment bank accounts both when `show_closed` is `false` and when `show_closed` is `true`, and toggling `is_closed` on a zero-balance account leaves `#bank-accounts-total` unchanged.
- `test/cash_lens_web/controllers/dashboard_limit_test.exs` and `test/cash_lens_web/controllers/dashboard_query_budget_test.exs` pass with no regressions.
- Full `mix quality_check` passes.

## Behavior changes

- added: Balances and accounting — Closing an account only hides it from active lists; dashboard totals, forecast starting balance, account totals, balance rebuilds, and balance healing include closed non-card, non-order-ledger accounts identically to open ones. (CL-120)

## Acceptance Criteria

- [ ] **AC-1** — The dashboard current balance ("Saldo Atual") and monthly balance include closed non-card accounts so they always match the latest total in the historical balances table/chart, while closed accounts remain hidden from "Minhas Contas".
- [ ] **AC-2** — The cash-flow forecast starts from the same cash balance as the dashboard and historical balances, without excluding closed non-card accounts.
- [ ] **AC-3** — The `/accounts` screen's bank and investment section totals include closed non-card accounts regardless of whether closed accounts are shown, so they agree with the dashboard and historical balances.
- [ ] **AC-4** — Rebuilding and healing monthly balances handle closed accounts identically to open accounts through the current month so totals never diverge across dashboard, forecast, and historical balances.
- [ ] **AC-5** — Closing or reopening a zero-balance account leaves dashboard, forecast, `/accounts` totals, and historical balances completely unchanged.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `test/cash_lens/closed_account_neutrality_test.exs` passes asserting `DashboardSummary.build/2` `:total_balance` includes closed non-card accounts, equals the latest `final_balance` from `Accounting.get_historical_balances/2`, and omits closed accounts from `:accounts`.
- [ ] **TC-2** → AC-2 — `test/cash_lens/forecast_test.exs` passes asserting `Forecast.project/1` `:starting_balance` includes closed non-card accounts and excludes credit-card accounts, and `test/cash_lens/closed_account_neutrality_test.exs` confirms it matches `DashboardSummary.build/2` `:total_balance` and `Accounting.get_historical_balances/2`.
- [ ] **TC-3** → AC-3 — `test/cash_lens_web/live/account_live_test.exs` passes asserting `/accounts` `#bank-accounts-total` (and `#investment-accounts-total`) includes closed accounts whether `show_closed` is `false` or `true`, agreeing with `DashboardSummary.build/2` `:total_balance` and `Accounting.get_historical_balances/2`.
- [ ] **TC-4** → AC-4 — `test/cash_lens/accounting_test.exs` passes asserting `Accounting.rebuild_account_balances/2` generates balance rows through the current month for a closed account and `Accounting.heal_active_balances/1` heals a closed non-order-ledger account missing its current-month balance row.
- [ ] **TC-5** → AC-5 — `test/cash_lens/closed_account_neutrality_test.exs` and `test/cash_lens_web/live/account_live_test.exs` pass asserting that toggling `is_closed` on a zero-balance account leaves `DashboardSummary.build/2`, `Forecast.project/4` (`:starting_balance`), `/accounts` totals (`bank_total/2`), and `Accounting.get_historical_balances/2` unchanged.
- [ ] **TC-6** → AC-4 — `test/cash_lens_web/controllers/dashboard_limit_test.exs`, `test/cash_lens_web/controllers/dashboard_query_budget_test.exs`, and `mix quality_check` pass with zero failures or warnings.

## Expected Results

- [ ] `DashboardSummary` computes current balance without filtering out `is_closed` accounts, matching the latest total returned by `Accounting.get_historical_balances/2` for the same set of accounts.
- [ ] `Forecast.current_balance/3` computes the starting cash balance without filtering out `is_closed` accounts, matching `DashboardSummary` and `Accounting.get_historical_balances/2`.
- [ ] `AccountLive.Index` `bank_total/2` includes closed non-card accounts in the total calculation so it agrees with `DashboardSummary` and `Accounting.get_historical_balances/2`.
- [ ] `Accounting.rebuild_end_period/3` and `heal_active_balances/1` handle closed accounts consistently so balance rows for closed accounts are preserved or updated without causing totals to diverge across dashboard, forecast, and historical balances.
- [ ] Automated tests confirm that toggling `is_closed` on a zero-balance account leaves `DashboardSummary`, `Forecast.current_balance/3`, `AccountLive.Index` `bank_total/2`, and `Accounting.get_historical_balances/2` unchanged.

## Operator Results Coverage

| Original operator result | Spec section | Returned expected result |
|---|---|---|
| `DashboardSummary` computes current balance without filtering out `is_closed` accounts, matching the latest total returned by `Accounting.get_historical_balances/2` for the same set of accounts. | Approach §1, AC-1, TC-1 | Result 1 |
| `Forecast.current_balance/3` computes the starting cash balance without filtering out `is_closed` accounts, matching `DashboardSummary` and `Accounting.get_historical_balances/2`. | Approach §2, AC-2, TC-2 | Result 2 |
| `AccountLive.Index` `bank_total/2` includes closed non-card accounts in the total calculation so it agrees with `DashboardSummary` and `Accounting.get_historical_balances/2`. | Approach §3, AC-3, TC-3 | Result 3 |
| `Accounting.rebuild_end_period/3` and `heal_active_balances/1` handle closed accounts consistently so balance rows for closed accounts are preserved or updated without causing totals to diverge across dashboard, forecast, and historical balances. | Approach §4, AC-4, TC-4, TC-6 | Result 4 |
| Automated tests confirm that toggling `is_closed` on a zero-balance account leaves `DashboardSummary`, `Forecast.current_balance/3`, `AccountLive.Index` `bank_total/2`, and `Accounting.get_historical_balances/2` unchanged. | Test Criteria, AC-5, TC-5 | Result 5 |

## Out of Scope

- Enforcing a zero-balance precondition before closing an account (CL-116 Part 1).
- Reactivation prompts when transactions, transfers, or balance adjustments leave a closed account with a non-zero balance (CL-116 Part 3).
- Reactivation prompts during statement imports for closed accounts (CL-116 Part 4).
- Active credit card filters for future synthetic statement due dates or unclosed-statement alerts.
