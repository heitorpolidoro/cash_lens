# CL-106 — Developer report

Commit: `59dddbc perf(CL-106): batch transfer pair preloads to remove N+1` on `meridian/CL-106`.

## What changed

`lib/cash_lens/transactions.ex`
- New private `preload_transfer_pairs/3`: flattens the `{a, b}` pairs into one
  list, calls `preload_owned/3` once (Ecto batches a list preload into one query
  per association, still scoped via `owned_query/2`), re-chunks into pairs in
  the original order and orients each with `debit_first/1`.
- New private `debit_first/1`: the single orientation helper (negative amount
  first; `Decimal.negative?/1`, same semantics as the old `Decimal.lt?(amount, 0)`).
- `list_transfer_suggestions/1` uses `preload_transfer_pairs(user, [:account, :category])`;
  `order_transfer_pair/2` removed.
- `list_linked_transfer_pairs/1` uses `preload_transfer_pairs(user, [:account])`.
- Return shape, order (date desc from the query / `pick_disjoint_pairs`) and data unchanged.

`test/cash_lens/transfer_query_budget_test.exs` (new, `async: false`, ConnCase), 5 tests.

`docs/behavior.md`: untouched (spec says "none").

## Measurements (QueryCounter, table queries only)

| Call | Before 1 → 10 | After 1 → 10 |
|---|---|---|
| `list_linked_transfer_pairs/1` | 4 → 22 | constant |
| `list_transfer_suggestions/1` | 7 → 43 | constant |
| `GET /transfers` (dead render) | 17 → 71 | constant (17), < 40 |

(Counts include one `users` query from the test's `user()` helper.)

## Technical criteria

- **TC-1** met — "list_linked_transfer_pairs/1 issues the same number of queries for 1 pair as for 10" passes (failed before the fix: 4 vs 22).
- **TC-2** met — suggestions equivalent passes (failed before: 7 vs 43).
- **TC-3** met — "GET /transfers renders with a query count that does not grow with the pairs": 10+10 total == 1+1 total, and < 40. Note: measured via the dead render (`get/2`), because `QueryCounter` only counts the calling process and the connected LiveView runs in its own process; the dead render executes the same `mount/3` → `load_data/1`.
- **TC-4** met — two tests in "returned pairs" build fixtures where the higher-UUID row is the debit (so the query's `a.id < b.id` returns the credit first and orientation must swap), with two pairs on different dates; assert order `[newer, older]`, debit-first, `account` loaded on both sides (plus `category` for suggestions).
- **TC-5** met — `transactions_transfer_pairing_test.exs`, `transactions_tenancy_test.exs`, `transfer_live_test.exs` unmodified; together with the new file: 53 tests, 0 failures.

## Expected results

All four met (see TC-1..TC-5).

## Quality

- `mix format` applied; `mix credo --strict`: no issues.
- `mix precommit` (exit 0): 2640 tests, 2 failures, 5 excluded, 1 skipped. The 2
  failures are in `test/cash_lens_web/live/installment_live_test.exs` (lines 502
  and 688: "Parcela 81 de 360" got "Parcela 82"; "FINANC AUTO" missing). They
  reproduce when that file runs alone, touch nothing changed here, and are
  clock-dependent (installment counts derived from today's date, 2026-11-19).
- Coverage: new private helpers are exercised by every path through both
  functions (including the empty-list case via existing tests).

## Suggestion (beyond this task)

- `installment_live_test.exs` has two date-dependent tests failing as of
  2026-11-19; worth a task to pin the clock or derive expectations from today.
