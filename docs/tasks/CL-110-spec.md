# CL-110 — Month closing and Reimbursements: load the category tree once

## Scope

A pure performance fix, found in the 2026-11-19 slowness investigation. No
figure, row, label or ordering on any screen changes.

**Month closing (`/months/:y/:m`).** Every private helper in
`lib/cash_lens/transactions.ex` that needs an excluded-category id set —
`detailed_payments_query/3`, `detailed_children_query/4`,
`opened_lines_query/4`, `distributed_orders_query/4`, `merge_card_bill_rows/4`
and the breakdown functions themselves — today recomputes it through
`category_ids_with_children/2`, which issues one `get_category_by_slug` query
per slug plus one recursive-CTE query per found root. Because those helpers call
each other (`detailed_children_query` → `detailed_payments_query`,
`opened_lines_query(:card)` → `detailed_children_query`, …), one render costs
55–79 category queries.

After this task, each public month entry point loads the user's categories
**once** (a single `categories` query), derives every id set it needs in memory
from that list, and passes the result down to its private helpers. The entry
points covered are `get_month_category_breakdown/3`,
`get_month_income_breakdown/3`, `list_month_card_children/4`,
`list_month_line_orders/4` and `list_month_order_remainder_lines/3`.

**Reimbursements (`/reimbursements`).**
- `ReimbursementLive.Index.load_data/1` computes reimbursement suggestions
  once: `list_unmatched_reimbursements_without_suggestion` gets an arity-2
  form that takes the already-computed suggestions, and `load_data/1` uses it.
  The arity-1 form stays and keeps computing them itself, so other callers
  and the tenancy tests don't change.
- `list_reimbursement_suggestions/1` preloads `:account` and `:category` on all
  pairs at once (one owner-scoped preload over the whole list) instead of once
  per pair in `order_reimbursement_pair/2`. It also derives its excluded ids
  from a single category load.

**Not included:**
- The three `list_all_transactions` calls in `load_data/1` (pending /
  requested / paid). They are a constant 3 queries, not proportional to data.
- `list_linked_reimbursement_pairs/1` and the transfer-pair listing, which
  have the same per-pair preload pattern but are not on these two pages' hot
  paths.
- The per-row expansion (`filter_by_category/3` when a row is opened). It is
  one query per click.
- Process-dictionary or cross-request memoisation. A LiveView process outlives
  category edits, so a cache would go stale. Only explicit pass-down within one
  call is allowed.
- RLS round-trips (BEGIN/set_config/COMMIT per statement), `/transfers` and
  installments N+1. Those belong to other tasks from the same investigation.

## Approach

**Behavior.** Results are byte-for-byte the same as today for any data set. The
only observable change is the number of statements issued.

- **Category id sets from one load.** `lib/cash_lens/categories.ex` gains a
  pure function that takes an already-loaded list of a user's categories and a
  list of slugs, and returns the ids of those slug roots plus all their
  descendants (any depth). It returns the same set as today's
  slug lookup + recursive CTE, and a slug that does not exist contributes
  nothing. `Categories.list_categories/2` (or a lean id/slug/parent_id/type/name
  select) is the single load. The existing `get_category_ids_with_children/2`
  stays for its other callers.
- **Pass-down in Transactions.** A private builder in `transactions.ex` loads
  the categories once and returns the id sets the month and reimbursement code
  use: cash-summary exclusions (`initial_value`, `transfer`), report exclusions
  (+ the `cartao-de-credito` subtree), the card subtree, the reimbursement
  exclusions (`@excluded_reimbursement_slugs`), and the `cartao-de-credito`
  category itself, which `merge_card_bill_rows/4` needs for its id, name and
  type. The private helpers listed in Scope take this value as an argument
  instead of calling `category_ids_with_children/2` or `get_category_by_slug/2`.
  Public signatures of the month functions do not change.
  `get_monthly_summary/4` and the historical summaries can use the builder too.
  They are not required to, but must not regress.
- **Reimbursements.** `order_reimbursement_pair/2` becomes a pure reorder. The
  preload happens once over every struct of the filtered pairs, through the
  existing owner-scoped `preload_owned/3`. Ownership scoping of preloads is
  unchanged.

**Files touched**
- `lib/cash_lens/categories.ex` — new pure subtree-ids-from-list function.
- `lib/cash_lens/transactions.ex` — id-set builder; month helpers take it as an
  argument; batch preload in `list_reimbursement_suggestions/1`; arity-2
  `list_unmatched_reimbursements_without_suggestion/2`.
- `lib/cash_lens_web/live/reimbursement_live/index.ex` — `load_data/1` passes
  its suggestions to the arity-2 function.
- `test/cash_lens/categories_test.exs` — unit tests for the new function.
- `test/cash_lens/query_budget_test.exs` (new, `async: false`) — query budgets
  built on `CashLens.QueryCounter`, plus the suggestion-query count (TC-8).
- `test/support/query_counter.ex` — optional: a SQL-match option, if the
  TC-8 counter is put there rather than in the test file.

**Test criteria.** Query budgets are measured with `CashLens.QueryCounter`
(test/support). It counts only the calling process and skips sourceless
sandbox statements. A budget is checked in two ways. First, the count must not
change when the data grows: run the same call with a small and a larger fixture
and compare. Second, there is an absolute ceiling. The existing month and
reimbursement tests stay green unchanged. They are the regression net for
"same figures".

"Suggestions computed once" is checked by counting statements, not by total.
The suggestion query in `reimbursement_suggestions/2` is the only `SELECT` in
the codebase that references `rejected_reimbursement_pairs` (the only other
use, `reject_reimbursement_pair/3`, is an `INSERT`). So the number of
`[:cash_lens, :repo, :query]` events from the test process whose
`metadata.query` SQL contains `rejected_reimbursement_pairs` and starts with
`SELECT` equals the number of times suggestions were computed. One
`load_data/1` call must produce exactly 1. Today it produces 2, because
`list_unmatched_reimbursements_without_suggestion/1` recomputes them. The
dead render, `get(conn, ~p"/reimbursements")`, runs `mount/3` → `load_data/1`
in the test process. The connected mount runs in the LiveView process, which
`QueryCounter`'s owner filter, and this handler's, exclude. The handler lives
in the new test file, or as a `match` option on `QueryCounter`, and is
detached in an `after`.

## Behavior changes

none

## Acceptance Criteria

- [ ] **AC-1** — The month closing screen shows exactly the same totals, rows and percentages as before, with far fewer database round-trips.
- [ ] **AC-2** — The reimbursements screen shows exactly the same suggestions, unmatched list and totals as before, and loading it no longer gets slower as the number of suggested pairs grows.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `test/cash_lens/query_budget_test.exs` "month build_single loads categories a bounded number of times": `QueryCounter.for_table(counts, "categories")` for `CashLensWeb.MonthLive.MonthData.build_single/2` is `<= 4`. It is the same with 3 and with 25 categories in the user's tree, with a detailed card bill payment and a Mercado Livre opened line in the month.
- [ ] **TC-2** → AC-1 — `test/cash_lens/query_budget_test.exs` "month comparison loads categories a bounded number of times": the same invariance for `build_comparison/3`, with ceiling `<= 8`.
- [ ] **TC-3** → AC-1 — `test/cash_lens/categories_test.exs`: the new subtree function returns the same id set as `get_category_ids_with_children/2` for a 3-level tree. It returns `[]` for an unknown slug and ignores another user's categories in the list it is given.
- [ ] **TC-4** → AC-1 — `mix test test/cash_lens/transactions_test.exs test/cash_lens_web/live/month_live_test.exs test/cash_lens/transactions/order_linked_breakdown_test.exs` passes with no test file modified.
- [ ] **TC-5** → AC-2 — `test/cash_lens/query_budget_test.exs` "reimbursement suggestions query count is independent of pair count": `QueryCounter.count` total for `list_reimbursement_suggestions/1` is equal with 1 and with 6 suggested pairs.
- [ ] **TC-6** → AC-2 — `test/cash_lens/query_budget_test.exs` "reimbursements page computes suggestions once": rendering `/reimbursements` with `live/2` issues the same total query count with 1 and with 6 suggested pairs.
- [ ] **TC-8** → AC-2 — `test/cash_lens/query_budget_test.exs` "reimbursements dead render runs the suggestion query exactly once": during `get(conn, ~p"/reimbursements")` with 6 suggested pairs, exactly 1 `SELECT` statement issued by the test process references `rejected_reimbursement_pairs` (it is 2 before the fix). As a cross-check in the same test, calling `list_reimbursement_suggestions/1` alone issues exactly 1 such statement.
- [ ] **TC-7** → AC-2 — `mix test test/cash_lens_web/live/reimbursement_live_test.exs test/cash_lens/transactions_tenancy_test.exs` passes with no test file modified, and `mix credo --strict` reports no new issues.

## Expected Results

- [ ] `MonthData.build_single/2` issues at most 4 `categories` queries, and the count is the same with 3 or 25 categories (TC-1).
- [ ] `MonthData.build_comparison/3` issues at most 8 `categories` queries, and the count is the same with 3 or 25 categories (TC-2).
- [ ] `list_reimbursement_suggestions/1` and the `/reimbursements` render issue the same query count with 1 or 6 suggested pairs (TC-5, TC-6).
- [ ] A dead render of `/reimbursements` issues exactly 1 `SELECT` referencing `rejected_reimbursement_pairs`, so suggestions are computed once per load (TC-8).
- [ ] The existing month, reimbursement and tenancy test files pass unmodified (TC-4, TC-7).
- [ ] The new categories subtree function matches `get_category_ids_with_children/2` on a 3-level tree (TC-3).

## Operator Results Coverage

The operator's three results (`operator_expected_results`), quoted verbatim,
are kept in meaning and made measurable:

| Operator result | Covered by |
|---|---|
| "Rendering /months/:y/:m issues at most a few category queries (not proportional to the number of categories or breakdown lines)." | Scope "Month closing"; TC-1, TC-2; results 1–2 |
| "/reimbursements computes reimbursement suggestions once per load and its query count does not grow with the number of suggested pairs." | Scope "Reimbursements". "Once per load": TC-8, result 4. "Does not grow with pairs": TC-5, TC-6, result 3 |
| "Month totals, breakdowns and reimbursement suggestions are unchanged; existing tests pass." | TC-3, TC-4, TC-7; results 5–6 |

## Out of Scope

See "Not included" under Scope.
