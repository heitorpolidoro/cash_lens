# CL-89 — Open linked Mercado Livre paying lines into their orders categories on the month screen

Part 3 of CL-85. Builds on CL-84 (order-ledger account `accounts.is_order_ledger`, one transaction
per order) and CL-87 (an order is linked when its `parent_transaction_id` points at the line that
paid it; links obey an exact-sum rule, unlinking may leave a line partly explained).
Mock: [`CL-89-mock.html`](CL-89-mock.html).

## Scope

Covers, on `/months` (single and comparison mode, which reads the same function per month):

- **Cash line shape** — a Pix-to-Mercado-Pago line on a cash account that has linked orders is no
  longer counted in its own category: it is replaced by its orders, each in its root category.
- **Card charge shape** — a card charge that is itself a distributed child of a detailed bill
  payment (CL-69) and has linked orders is replaced, inside that payment, by its orders: a
  second level of opening (payment → charge → orders).
- **Remainder** — what a line's orders do not explain goes to one new row,
  "Mercado Livre (não detalhado)".
- **Drill-down** — expanding a row lists the orders it now holds and no longer lists the opened
  lines.
- **Historical category summary** — the check the task asked for, recorded below. Its fix is
  not part of this task (see "Historical category summary (the check)").

Does **not** cover: the link/unlink UI (CL-88) and the matcher (CL-87); categorizing orders;
refunds (CL-86); accrual mode, the dashboard, `get_monthly_summary`, Receitas (orders are
negative and never income); opening linked lines anywhere but the month breakdown; changing
`get_historical_category_summary/2`.

## Approach

### Vocabulary

- **Order** — a transaction on an order-ledger account. **Linked line** — a transaction with at
  least one order child.
- **Opened line** — a linked line the breakdown counts as spending today, and only that:
  - cash shape: a row `get_month_category_breakdown/3` counts today in a category row or in
    Uncategorized (cash account, dated in the month, negative, no `reimbursement_link_key`, not
    in the transfer/initial-value subtrees, not a detailed payment, not hidden by the
    cash-children rule);
  - card shape: a child that `detailed_children_query/4` selects today for a detailed payment of
    the month.
  A linked line the breakdown does not count today (e.g. a reimbursement-linked charge, whose
  value already sits in the card residual) is not opened, so no total can move.
- **Distributed order** — an order of an opened line that has no `reimbursement_link_key` and is
  not in the transfer / initial-value / `cartao-de-credito` subtrees (the same exclusion CL-69
  applies to card children). Other orders stay in the remainder.

### Breakdown (`Transactions.get_month_category_breakdown/3`)

- Every opened line leaves the row it is counted in today (its category row, Uncategorized, or —
  card shape — its root category among the distributed card children).
- Each distributed order adds its signed amount to its root category (grandparent → parent →
  category, as today), counted in the month of the opened line (card shape: the month of the
  bill payment), not the order's own date. An order without a category adds to "Uncategorized";
  orders arrive uncategorized, so until categorized they show there.
- Per opened line, remainder = |line| − net spending of its distributed orders. All remainders
  form one row named "Mercado Livre (não detalhado)", `type: nil`, keyed on the fixed
  `category_id` string `"mercado-livre-nao-detalhado"` (no such category exists; the key exists
  only so the row can be compared across months and expanded). A zero remainder adds no row (the
  existing `> 0` filter). The remainder keeps its sign, so the month total is preserved.
- Invariant: for the same data, Despesas total, Receitas total and the net are identical with and
  without the opening, and the CL-69 "Cartão de Crédito (não detalhado)" row is unchanged (a card
  charge's remainder goes to the Mercado Livre row, not to the card row). CL-87's sum rule means
  orders never exceed their line.
- One shared predicate selects opened lines and distributed orders for the breakdown and the
  drill-down, so the two cannot drift (CL-69 already does this with `detailed_children_query/4`).

### Drill-down (`MonthLive.Show.load_row_transactions/3`)

Each listing has one named owner, all in `Transactions`, all sharing the breakdown's predicate:

- **Card shape — `list_month_card_children/4`** (existing, same arity). For root category
  `category_id` (`"nil"` for uncategorized) it returns the distributed card children of the
  month's detailed payments **minus the opened charges, plus the distributed orders of those
  opened charges** whose root category matches. An opened card charge is therefore replaced by
  its orders in this function's result, exactly as in the breakdown. Its doc comment says so.
- **Cash shape — `list_month_line_orders/4`** (new, `(user, year, month, category_id)`). Returns
  the distributed orders of the month's opened cash lines whose root category matches
  (`"nil"` for uncategorized orders). The opened cash lines themselves leave the cash listing
  through a new `list_all_transactions/2` filter, `"exclude_opened_lines" => true`, which
  `load_row_transactions/3` passes for expense rows.
- **Remainder — `list_month_order_remainder_lines/3`** (new, `(user, year, month)`). Returns the
  opened lines of both shapes with a non-zero remainder, at their full amount (like the CL-69
  undetailed row, which lists the payments). `load_row_transactions/3` calls it for the
  `"mercado-livre-nao-detalhado"` key; it is the one row whose listing is not expected to add
  up to its header.
- For every other expense row, `load_row_transactions/3` lists the cash listing (opened lines
  excluded) ++ `list_month_card_children/4` ++ `list_month_line_orders/4`, sorted by date. The
  listed amounts add up to the row header.

### Historical category summary (the check)

Finding: after CL-84, `get_historical_category_summary/2` has no cash scope and inner-joins
categories. An uncategorized order is not counted, but an order the user categorizes is counted
next to its paying line (which CL-87 keeps visible) — whether linked or not — so its amount
counts twice. The defect comes from CL-84's order rows, not from linking, and lives in a report
this task does not open lines in, so this task does **not** change it. The fix (leave every row
on an order-ledger account out of `historical_category_totals/1`) belongs in its own follow-up
task; it affects only orders a user has categorized.

### Files touched

- `lib/cash_lens/transactions.ex` — opened-line and distributed-order predicates; breakdown and
  uncategorized total exclude opened lines; a merge step adding orders and the Mercado Livre
  remainder row; `detailed_children_rows/3` drops opened charges and adds their orders;
  `list_month_card_children/4` returns opened charges' orders in place of the charges; new
  `list_month_line_orders/4` and `list_month_order_remainder_lines/3`; the
  `"exclude_opened_lines"` filter of `list_all_transactions/2`; doc comments.
- `lib/cash_lens_web/live/month_live/show.ex` — `load_row_transactions/3` passes
  `"exclude_opened_lines"`, appends `list_month_line_orders/4`, and sends the
  `"mercado-livre-nao-detalhado"` key to `list_month_order_remainder_lines/3`.
- `lib/cash_lens_web/live/month_live/month_data.ex` — only the comment at ~183 if it names the
  undetailed rows.
- `docs/behavior.md` — the lines under Behavior changes.
- Tests: `test/cash_lens/transactions/order_linked_breakdown_test.exs` (new),
  `test/cash_lens_web/live/month_live_test.exs`.

### Test criteria

`OrderLinkedBreakdownTest` (seed a ledger account and orders directly, as CL-84 stores them):

- "opens a linked Pix line" — Pix −389,90 in Compras with orders −249,90 (Casa) and −140,00
  (uncategorized): no Compras row from the Pix, Casa +249,90, Uncategorized +140,00;
  `list_month_line_orders/4` returns the −249,90 order for Casa and the −140,00 order for `"nil"`.
- "opens a linked card charge inside its bill" — payment −1000 with charges Transporte −300 and
  a Mercado Livre charge −450 in Compras with one order −320 (Casa): Casa 320, no Compras from the
  charge, Mercado Livre remainder 130, card undetailed row unchanged;
  `list_month_card_children/4` returns the −320 order for Casa and does not return the −450
  charge for Compras.
- "remainder row" — a line −500 with one remaining order −300: Mercado Livre row 200;
  `list_month_order_remainder_lines/3` returns the −500 line.
- "uncategorized orders" — all orders uncategorized: their sum is in Uncategorized.
- "totals are unchanged" — the same month computed with the orders linked and with them unlinked
  gives equal Despesas, Receitas and net.
- "unlinked line unchanged" — a line with no orders yields exactly today's rows and listings.
- "other user's orders" — user B's orders linked to B's line, and B's orders pointing at nothing
  of A, leave user A's breakdown and all three listings unchanged.

`MonthLiveTest` "expanded rows add up with linked orders": expanding Casa, Uncategorized and the
Mercado Livre row on `/months/2026/10` lists the expected transactions, and Casa's and
Uncategorized's listed amounts sum to their headers; comparison mode shows the Mercado Livre row
in both columns. The existing tests in `transactions_test.exs` and `month_live_test.exs`,
CL-69's card-bill tests included, pass unmodified (they seed no orders). `mix precommit` passes,
including `user_scoping_audit_test.exs`.

## Behavior changes

- changed: Balances and accounting — The month screen's Despesas show card-bill payments opened into their purchase categories (counted in the month of the payment), with the part the purchases do not explain in a "Cartão de Crédito (não detalhado)" row; a Pix line or card charge with linked Mercado Livre orders is opened again into its orders' categories, with what they do not explain in a "Mercado Livre (não detalhado)" row. (`lib/cash_lens/transactions.ex`) (CL-89)
- changed: Transactions — A Mercado Livre order can be linked by hand to the card charge or Pix line that paid it, alone or with other orders whose amounts sum exactly to that line, and unlinked; a link changes no total, and only the month screen's Despesas category rows reflect it (the line is opened into its orders' categories). (`lib/cash_lens/mercado_livre/order_links.ex`) (CL-87, CL-89)

## Expected Results

- [ ] `get_month_category_breakdown/3` replaces a linked Pix line with its orders' root categories (`OrderLinkedBreakdownTest` "opens a linked Pix line").
- [ ] A linked card charge inside a bill payment is replaced by its orders' root categories both in `get_month_category_breakdown/3` and in what `list_month_card_children/4` returns (`OrderLinkedBreakdownTest` "opens a linked card charge inside its bill").
- [ ] Each expanded expense row on `/months` lists transactions whose amounts add up to its header, linked orders included (`MonthLiveTest` "expanded rows add up with linked orders").
- [ ] What a line's orders do not explain appears in a "Mercado Livre (não detalhado)" row (`OrderLinkedBreakdownTest` "remainder row").
- [ ] Linked orders without a category are counted in "Uncategorized" (`OrderLinkedBreakdownTest` "uncategorized orders").
- [ ] Despesas, Receitas and net are equal with the orders linked and unlinked (`OrderLinkedBreakdownTest` "totals are unchanged").
- [ ] A line with no linked orders renders exactly as before: `OrderLinkedBreakdownTest` "unlinked line unchanged" and the existing `transactions_test.exs` and `month_live_test.exs` tests, CL-69's included, pass unmodified.
- [ ] Another user's linked orders leave the user's breakdown and listings unchanged (`OrderLinkedBreakdownTest` "other user's orders").

## Operator Results Coverage

The task arrived with seven results (written at the CL-85 split). All are kept; none changes
meaning.

| Original result | Spec section | Returned result |
|---|---|---|
| Pix-to-Mercado-Pago line replaced by its orders' root categories, named test | Breakdown | 1 |
| Linked card charge replaced, in the breakdown and in `list_month_card_children/4`, by its orders' root categories; drill-down rows add up to the header | Breakdown, Drill-down (`list_month_card_children/4` returns the orders itself) | 2 (replacement), 3 (adds up) |
| Remainder in its own row, line total unchanged | Breakdown (remainder, invariant) | 4 (row), 6 (no total moves) |
| Uncategorized orders under Uncategorized | Breakdown | 5 |
| Grand total and every group total identical before and after | Breakdown (invariant) | 6 — "group totals" read as Despesas, Receitas and net, the month screen's totals |
| No-orders line and other user's line unchanged, regression and tenancy tests | Test criteria | 7 (regression), 8 (tenancy) |
| `mix test` passes for the month screen expansion tests and the CL-69 tests | Test criteria | 3 (new expansion test), 7 (existing month screen and CL-69 tests) |

The historical-summary check the justification asked for is answered under "Historical category
summary (the check)"; its fix is left to a follow-up task, so it has no result here.

## Out of Scope

Link/unlink UI, the matcher, categorizing orders, refunds, accrual mode, dashboard, monthly
summary, Receitas, opening linked lines in any report other than the month breakdown, and the
fix to `get_historical_category_summary/2` double-counting categorized orders (follow-up task).
