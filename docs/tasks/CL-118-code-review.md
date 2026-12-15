VERDICT: APPROVED

## Blocking Findings
None.

## Suggestions
- `test/cash_lens_web/live/forecast_live_test.exs:15` — `alias CashLensWeb.ForecastLive.Index` is unused and emits a compile warning in the test run. It was already there on `master`, so this task did not cause it, but the file was touched and the alias could be dropped.
- `lib/cash_lens/forecast.ex` `dominant_day/1` — `Enum.max_by/3` over the day-sorted list with a `Decimal.compare` sorter would read more directly than the sort+reduce. The current code is correct (strict `gt?` keeps the earliest day on a tie).

## Scope reviewed
`git diff master...HEAD`: 5 files, +419/-19 (`lib/cash_lens/forecast.ex` +62/-9, `test/cash_lens/forecast_test.exs` +260/-8, `test/cash_lens_web/live/forecast_live_test.exs` +6/-2, `docs/behavior.md` +1, spec). Nothing uncommitted.

## Technical criteria
- **TC-1**: met. `suggest_for_category/3` (with `today \\ Date.utc_today()`, so `/2` still works) groups rows by `{year, month}` in `nonzero_months/1` and drops net-zero months with `Decimal.equal?/2`. `select_complete_months/2` keeps months `< {today.year, today.month}` and falls back to all months only when none are complete. Sums are sorted with `Decimal.compare/2`, and the existing lower-middle `median/1` picks the value. The window starts at `complete_months_before(today, 6) |> List.first()`, which is the 1st of the month 6 months back.
- **TC-2**: met. "sums each month and takes the median of the complete months" uses IPTU plus IOFs with a current month that holds only an IOF, and expects -216.64 on day 10. "a month that nets to zero…" expects `:insufficient_history`.
- **TC-3**: met. `window_rows/3` has `where: is_nil(t.installment_group_id)`. Three tests cover it: parcels left out of the sum and the day, parcels not counted as months, and parcels not making a stopped bill recent. A `sync_all` test also checks that an item is deactivated even with recent parcels.
- **TC-4**: met. `dominant_day/1` takes the largest `Decimal.abs` of each day's net, with the earliest day winning a tie. The per-month results go into `typical_day/1`. Tests cover IOFs on day 20 against IPTU on days 10/11/12, and the tie case.
- **TC-5**: met. Tests cover a single month with two transactions (`:insufficient_history`), credit-card accounts, order-ledger accounts (new test), the existing staleness and `sync_all` deactivation tests, and `manually_edited` protection (existing test, still passing).
- **TC-6**: met for what I could run. `mix test` on forecast_test, forecast_tenancy_test, forecast_scope_guard_test and forecast_live_test gave 223 tests, 0 failures. The lib compiled with no warnings; the only warning is the pre-existing test alias above. `mix format --check-formatted` passed. `mix credo --strict` on the changed files found no issues. I also started a full `mix quality_check` in the background, but it had not finished when I wrote this report.

## Behavior registry
`docs/behavior.md` adds one line under "Recurring items and forecast". It matches the spec's single `added:` Behavior change word for word, and the spec lists no other change. No mismatch.

## Architecture / quality / security
- The changes reuse existing helpers (`complete_months_before/2`, `median/1`, `sum_amounts/1`, `typical_day/1`) and stay inside the Forecast context. Ownership scope and `Scopes.cash_accounts_only/2` are still applied. The query uses only pinned parameters, so there is no injection risk.
- Comparing `{year, month}` integer tuples gives correct month ordering.
- `stale?/2` still runs on all window rows (installment rows excluded), as the spec requires, so `sync_existing/4` deactivates correctly.
- Existing tests were updated to fit the new semantics (complete months only) instead of being weakened. Assertions check exact Decimal amounts and days.
