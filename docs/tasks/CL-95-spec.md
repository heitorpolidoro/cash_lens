# CL-95 — Allow expanding categories in the month comparison view

## Scope

The month screen's comparison mode (`/months/:year/:month?compare_year=&compare_month=`)
prints the union of both months' category rows in two panels, base (left) and analysis
(right), but its rows are inert. The single-month view already expands a row into the
transactions behind it (`toggle_category`, `MonthLive.Show.load_row_transactions/3`).
This task brings the same drill-down to comparison mode, for both the Receitas and the
Gastos tables, so the operator sees what makes up each category's difference.

Rows on this screen are root categories (sub-categories are rolled up by
`Transactions.get_month_category_breakdown/3` and `get_month_income_breakdown/3`), so
"the underlying detail" is the list of transactions that produced the row — each line
already shows its own (sub-)category name, exactly as the single view does. No
sub-category grouping level is added.

Not included: any change to the single-month view, to the breakdown queries, to the
totals, deltas or percentages, to the financial assistant's screen summary, or a
per-transaction delta. No new query is written: the comparison reuses the single view's
loader.

## Approach

**Behavior**

- One expansion state per comparison, keyed by the row key the single view already uses
  (`"<credit|debit>:<category_id or nil>"`). Expanding a category opens it in **both**
  panels at once, and collapsing it closes both: the operator clicks either panel's row.
  The base panel lists the base month's transactions for that category, the analysis
  panel the analysis month's, each loaded with the same rules as the single view
  (cash accounts only, reimbursement pairs dropped, card purchases of bills paid that
  month, Mercado Livre orders replacing their opened lines, the two "(não detalhado)"
  rows listing their payments/lines). Lists are loaded on first expand and cached for
  the life of the current comparison.
- The expand control (the `›` / `⌄` chevron, and the row's click handler) appears on a
  panel's row only when that side's amount is non-zero. A row that is R$ 0,00 on one side
  (already rendered at 40% opacity) has no control on that side; when the category is
  opened from the other panel, the zero side shows a single muted line
  "Sem lançamentos neste mês." under the row so the two panels stay paired.
- Expanding or collapsing never changes a row value, a section total, a percentage or a
  delta.
- For every row except "Cartão de Crédito (não detalhado)" and
  "Mercado Livre (não detalhado)", the listed amounts on each side sum to that side's row
  amount (sign aside — expense lines are negative). Those two rows list whole payments /
  lines, as the single view already does; this task does not change that.
- The expansion state resets — every row collapsed — whenever the compared pair changes
  (navigation arrows, year/month selects, or toggling comparison off and on). This is
  the consistent choice: the cached lists belong to specific months, and `handle_params`
  already rebuilds the comparison from scratch on every patch.

**Files touched**

- `lib/cash_lens_web/live/month_live/month_data.ex` — `build_comparison/3` also returns an
  empty expansion set and an empty per-side transactions cache.
- `lib/cash_lens_web/live/month_live/show.ex` — `toggle_category` handles comparison mode
  (toggles the shared key, loads both months' lists on first open); the row loader takes
  a `{year, month}` period instead of the single-view map so both modes share it.
- `lib/cash_lens_web/live/month_live/month_panel.ex` — `compare_table` renders the
  chevron and click handler on non-zero side rows, and a detail row under each expanded
  row with id `"<side>-<section>-detail-<category_id or nil>"` (the empty-side message
  when that side is zero); the existing `transactions_row` is reused with a colspan that
  fits the 3-column (base) and 4-column (analysis) tables.
- `test/cash_lens_web/live/month_live_test.exs` — new comparison-mode tests (below).
- `docs/behavior.md` — the line under Behavior changes.

**Test criteria** (LiveView, `month_live_test.exs`, in a `describe "comparison drill-down"`)

- Clicking `#analysis-expense-row-<id>` shows `#analysis-expense-detail-<id>` and
  `#base-expense-detail-<id>` with each month's transaction descriptions; clicking it
  again (or the base row) removes both.
- Row amounts, section totals and the "Diferença" cell render identically before,
  during and after expansion.
- With a cash expense and a card-bill purchase in the same category, each side's
  listed amounts sum to that side's row amount (reuse the `expanded_sum` helper idea,
  per side).
- An income row expands the same way (`#base-income-row-<id>`).
- A category present only in the analysis month has no chevron/click handler on
  `#base-expense-row-<id>`; opening it from the analysis panel shows
  "Sem lançamentos neste mês." in the base detail row.
- After expanding a row, clicking `#base-prev-month` (or patching to another pair)
  leaves no `*-detail-*` element on screen.

## Behavior changes

- added: Balances and accounting — In the month screen's comparison, a category row with an amount expands, in both panels at once, into each compared month's transactions behind it, and changing the compared months collapses every row. (`lib/cash_lens_web/live/month_live/show.ex`) (CL-95)

## Expected Results

- [ ] In comparison mode, each category row with a non-zero amount on a side has an expand/collapse chevron and click handler on that side.
- [ ] Clicking a category row in either panel shows `#base-<section>-detail-<id>` and `#analysis-<section>-detail-<id>`, each listing that month's transactions with their amounts.
- [ ] Clicking the row again removes both detail rows, and row amounts, section totals and deltas render unchanged throughout.
- [ ] For every row other than the two "(não detalhado)" rows, each side's listed amounts sum to that side's row amount.
- [ ] A side whose row amount is R$ 0,00 renders no expand control, and shows "Sem lançamentos neste mês." when the category is opened from the other panel.
- [ ] Changing either compared month (arrows, selects or toggling comparison) leaves every row collapsed.
- [ ] A `describe "comparison drill-down"` block in `test/cash_lens_web/live/month_live_test.exs` covering expand and collapse passes under `mix test`.

## Operator Results Coverage

| Task result | Covered by (spec) | Returned result |
|---|---|---|
| Each category row has an expand/collapse control | Behavior §2, `compare_table` | 1 |
| Expanding shows children or transactions with the amount for both months | Behavior §1 (rows are root categories; detail is transactions, each tagged with its sub-category) | 2 |
| Collapsing hides the detail; totals unchanged | Behavior §1, §3 | 3 |
| Detail sums to the category total for each month | Behavior §4 (the two "(não detalhado)" rows excepted, as in the single view today) | 4 |
| Categories without children/transactions show no control | Behavior §2 (per side: a zero side has nothing to list) | 5 |
| Expanded state survives or resets consistently; LiveView test | Behavior §5 (reset chosen), Test criteria | 6, 7 |

## Out of Scope

- Grouping the detail by sub-category, or a per-line base-vs-analysis delta.
- Making the "(não detalhado)" rows' listings add up to their row amount.
- Persisting the expansion in the URL or keeping it across month changes.

Mock: [`docs/tasks/CL-95-mock.html`](CL-95-mock.html)
