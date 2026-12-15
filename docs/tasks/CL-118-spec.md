# CL-118 — Derive recurring item amount from monthly category sum instead of latest transaction

## Scope

This task changes how `CashLens.Forecast.suggest_for_category/2` (used by `sync_all/1` and `resync_item/2`) calculates the suggested `amount` and `day_of_month` for a fixed category from its cash-account transaction history.

Included:
- Summing eligible transactions per calendar month (`{year, month}`) in the 6-month detection window and taking the median of complete monthly sums as the suggested `amount`.
- Excluding transactions linked to an `installment_group` (`is_nil(t.installment_group_id)`) so installment commitments are never counted twice.
- Revising `typical_day` to operate on one representative day per month (the day with the largest absolute net movement in that month, earliest day on ties) instead of weighting every raw transaction equally.
- Preserving all existing detection rules: `Scopes.cash_accounts_only/2`, minimum 2 distinct non-zero months, recency cutoff at the 1st of last month, deactivation of stale non-manual items in `sync_all/1`, and leaving `manually_edited` items untouched.

Explicitly out of scope:
- UI changes on `/recurring_items` or `/forecast`.
- Changes to `Forecast.project/4`, `overdue_occurrences/3`, `card_occurrences/4`, `commitment_occurrences/3`, `variable_baseline_rate/1`, or `monthly_volatility/3`.
- Splitting a single category into multiple recurring items by description.
- Filtering out `transfer_key` transactions or changing `fully_grouped_category?/2`.

## Approach

### Behavior

1. **Detection window (`window_rows/3`)**:
   - Accept an optional `today \\ Date.utc_today()` argument on `suggest_for_category/3` (preserving `/2`) for deterministic testing.
   - Align the 6-month window start `since` to the first day of the month 6 months before `today` (reusing `complete_months_before(today, @history_months) |> List.first()`) so the oldest month in the window is always a complete calendar month rather than sliced mid-month.
   - Keep `Ownership.scope(Transaction, user)` and `Scopes.cash_accounts_only(user)`.
   - Add `where: is_nil(t.installment_group_id)` so installment-linked transactions are excluded from monthly totals, month counts, recency checks, and `typical_day`.

2. **Monthly aggregation & validation**:
   - Group eligible rows by `{date.year, date.month}` and compute each month's signed net sum (`Decimal.add/2`). This preserves both expense categories (negative sums, with partial refunds netted) and income categories (positive sums).
   - Drop months whose net sum equals `0` (e.g. a charge and its full reversal in the same month) so `suggest_for_category` never produces a zero amount, which `RecurringItem.changeset/2` rejects.
   - Require at least `@min_occurrences` (2) **distinct non-zero months** in the window; otherwise return `:insufficient_history`. (Multiple transactions in a single month no longer satisfy the minimum.)
   - Keep the existing `stale?/2` check: if the latest eligible transaction date is before the 1st of last month, return `:no_recent_occurrence`. Because `sync_existing/4` also calls `stale?(window_rows(...), today)` on `:insufficient_history`, excluding installment-linked rows in `window_rows/3` ensures an existing item whose unlinked bills stopped is still deactivated.

3. **Selecting complete months & computing `amount`**:
   - Partition the non-zero months into **completed months** (`{year, month} < {today.year, today.month}`) and the current/in-progress month.
   - Use the completed months whenever at least one completed month exists; fall back to all non-zero months in the window only if none are completed. This prevents a partial current month (e.g. only an early-month IOF before IPTU lands) from skewing the estimate.
   - Sort the selected monthly sums ascending using `Decimal.compare/2` (never structural `Enum.sort/1` on `%Decimal{}`) and take the lower-middle median via the existing `median/1` helper. For even-length lists, lower-middle errs conservatively (larger outflow for expenses, smaller inflow for income) and always returns an exact historical monthly sum.

4. **Computing `day_of_month` (`typical_day`)**:
   - Using the same selected months as `amount`, compute one representative day per month: group that month's rows by `date.day`, sum each day's signed `amount`, take `Decimal.abs/1` of each day's net, and pick the day with the largest absolute net (breaking ties by earliest day of month).
   - Feed the resulting per-month days into the existing `typical_day/1` (unique mode, falling back to lower-middle median). Single-transaction months produce the exact same day as before, while multi-transaction months are anchored to the main bill rather than frequent small charges like IOFs.

### Files Touched

- `lib/cash_lens/forecast.ex` — Update `suggest_for_category/2` (with optional `today` arg) and `window_rows/3` to exclude `installment_group_id` rows, align the 6-month window to whole months, aggregate by month, compute the median complete monthly sum, and derive `typical_day` from per-month dominant days.
- `test/cash_lens/forecast_test.exs` — Update existing `suggest_for_category`, `the suggested day`, `sync_all`, and `resync_item` assertions that assumed `latest.amount` or current-month inclusion, and add tests covering multi-transaction monthly sums, partial current month immunity, installment exclusion, zero-net month handling, single-month multiple transactions, and dominant-day selection.

### Test Criteria

- Multi-transaction expense category (e.g. IPTU `-216.58` + IOFs `-0.06`, `-0.04` across 3 completed months) returns the median monthly sum (`-216.64`) and the IPTU day, even when the current month contains only an IOF (`-0.06`) on another day.
- Multi-transaction income category (positive amounts) returns the median positive monthly sum.
- Category with 2+ transactions in a single month and no other months returns `:insufficient_history`.
- Category whose monthly transactions net to `0.00` skips net-zero months and returns `:insufficient_history` when fewer than 2 non-zero months remain.
- Mixed category with both unlinked bills and `installment_group_id`-linked parcels excludes the installment parcels from the suggested amount, day, month count, and recency check.
- Existing `Scopes.cash_accounts_only/2`, staleness deactivation, `manually_edited` protection, tenancy (`forecast_tenancy_test.exs`), and scope guard (`forecast_scope_guard_test.exs`) tests continue to pass.

## Behavior changes

- added: Recurring items and forecast — Recurring item detection sums each complete month's unlinked cash-account transactions in the category, taking the median monthly sum and the typical dominant-spend day. (CL-118)

## Acceptance Criteria

- [ ] **AC-1** — Recurring item detection estimates each fixed category's monthly amount from the median of its complete monthly totals in the 6-month window, so multiple transactions in the same month (such as IPTU plus small IOF charges) are summed rather than overwritten by the latest transaction.
- [ ] **AC-2** — Transactions linked to an installment group are excluded from recurring detection and monthly totals so commitments are never counted twice.
- [ ] **AC-3** — When a category has multiple transactions in a month, the suggested `day_of_month` reflects the day carrying the largest net movement per month rather than being skewed by frequent small charges.
- [ ] **AC-4** — Existing detection safeguards remain intact: only cash accounts are considered, at least 2 distinct non-zero months are required, stale categories still deactivate non-manual items, and `manually_edited` items are left untouched.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `CashLens.Forecast.suggest_for_category/2` sums eligible transactions per `{year, month}` over the 6-month window (aligned to the 1st of the month 6 months prior to `today`), drops net-zero months, selects completed months (`{year, month} < {today.year, today.month}`, falling back to all non-zero months only if none are completed), and returns the lower-middle median of those monthly sums sorted with `Decimal.compare/2`.
- [ ] **TC-2** → AC-1 — In `test/cash_lens/forecast_test.exs`, a category with IPTU (`-216.58`) and small IOFs (`-0.06`, `-0.04`) across completed months plus a partial current month containing only an IOF (`-0.06`) returns the median complete monthly sum (not `-0.06`), and a category whose monthly sums cancel to zero returns `:insufficient_history` rather than `0`.
- [ ] **TC-3** → AC-2 — `window_rows/3` in `lib/cash_lens/forecast.ex` filters `is_nil(t.installment_group_id)`, and tests in `test/cash_lens/forecast_test.exs` verify that installment-linked transactions in a mixed category are excluded from the monthly sum, occurrence count, and recency check.
- [ ] **TC-4** → AC-3 — For each selected month, `suggest_for_category/2` computes the dominant day as the day of month with the greatest `Decimal.abs(sum(amount))` (earliest day breaks ties) and passes those per-month days to `typical_day/1`; a test in `test/cash_lens/forecast_test.exs` verifies that multiple small IOFs on later days do not override the IPTU payment day.
- [ ] **TC-5** → AC-4 — Tests in `test/cash_lens/forecast_test.exs` verify that two transactions in a single month return `:insufficient_history`, credit-card and order-ledger transactions remain excluded via `Scopes.cash_accounts_only/2`, stale categories still return `:no_recent_occurrence` and deactivate non-manual items in `sync_all/1`, and `manually_edited: true` items remain untouched.
- [ ] **TC-6** → AC-4 — `mix test test/cash_lens/forecast_test.exs test/cash_lens/forecast_tenancy_test.exs test/cash_lens/forecast_scope_guard_test.exs` and `mix quality_check` pass with zero failures or warnings.

## Expected Results

- [ ] `CashLens.Forecast.suggest_for_category/2` returns the median of complete monthly transaction sums for a category with multiple charges per month (such as IPTU plus small IOFs) and is not skewed by an incomplete current month.
- [ ] `CashLens.Forecast.suggest_for_category/2` excludes transactions with a non-nil `installment_group_id` from monthly totals, month counts, and recency checks.
- [ ] `CashLens.Forecast.suggest_for_category/2` derives `day_of_month` from each month's dominant-spend day (largest absolute daily net, earliest day on ties) so frequent small charges do not override the main bill's day.
- [ ] `CashLens.Forecast.suggest_for_category/2` requires at least two distinct non-zero months on cash accounts, never returns a zero amount, and preserves staleness deactivation and `manually_edited` protection in `CashLens.Forecast.sync_all/1`.
- [ ] `mix test test/cash_lens/forecast_test.exs test/cash_lens/forecast_tenancy_test.exs test/cash_lens/forecast_scope_guard_test.exs` and `mix quality_check` pass without errors or warnings.

## Out of Scope

- UI or copy changes on `/recurring_items` or `/forecast`.
- Changes to `Forecast.project/4` or other projection functions.
- Splitting a category into multiple recurring items by transaction description.
