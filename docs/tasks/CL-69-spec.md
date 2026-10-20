# CL-69 — Open the card bill into purchase categories on Fechamento do Mês

## Scope
On `/months` (single and comparison mode), the Despesas breakdown replaces each
card-bill payment that has card-account children with those children, grouped
into their root category beside the cash spend of the same category. The
difference between payment and children lands in one row,
"Cartão de Crédito (não detalhado)".

Not covered: accrual mode (purchase date), dashboard, `get_historical_category_summary/1`,
`get_monthly_summary`, statement reconciliation rules, income (the
`cartao-de-credito` subtree stays excluded from Receitas), and any new UI
element — only a row label and row contents change, so the mock is illustrative only: `docs/tasks/CL-69-mock.html`.

## Approach
**Behavior** (all in `Transactions.get_month_category_breakdown/3`; the LiveView
keeps consuming its rows unchanged):
- A "detailed payment" is a negative, cash-account transaction dated in the month, in the
  `cartao-de-credito` subtree, with at least one child (`parent_transaction_id`)
  on a credit-card account. Its children are the transactions `link_payment/3`
  stamped, including those of absorbed statements.
- Each detailed payment is removed from the rows; each child adds its signed
  amount to its root category (same root resolution as today: grandparent →
  parent → category), dated by the **payment's** month, not the purchase date.
  Children are spending when negative; positive children (refunds) reduce the
  category. Children with no category go to "Uncategorized".
- Children that carry a `reimbursement_link_key`, or whose category is in the
  transfer / initial-value / `cartao-de-credito` subtrees (e.g. the card-side
  mirror credit of the payment), are not distributed; their value stays in the residual.
- Residual per payment = |payment| − net spending of distributed children. All
  residuals plus payments with no card children (unreconciled) form one row
  "Cartão de Crédito (não detalhado)" keyed on the `cartao-de-credito` root
  category id (as the current "Cartão de Crédito" row is). The residual may be
  negative on a payment smaller than its children; the row keeps the sign so the
  month total is preserved.
- Invariants: per payment, nothing counts twice; total Despesas and `% do total`
  equal today's for the same data (provided no category nets to ≤ 0 after refunds —
  such a category is dropped as today's `having` rule already does for any category).
  Comparison mode is unchanged code: it reads the same function per month.
- Drill-down (`MonthLive.Show.load_row_transactions/3`): a category row lists its
  cash transactions plus the distributed card children whose payment falls in the
  month and whose root category matches (Uncategorized: children without category);
  the "não detalhado" row lists the payments in the `cartao-de-credito` subtree
  in the month (as it does now). Listed rows must sum to the row header. Implement through a new
  `list_all_transactions` filter (or a dedicated Transactions function), reusing
  the same selection predicate as the breakdown so the two cannot drift.

**Files touched**
- `lib/cash_lens/transactions.ex`: breakdown merges card children and the residual; shared
  predicate/helper for "detailed payment children"; drill-down filter.
- `lib/cash_lens_web/live/month_live/show.ex`: `load_row_transactions/3` uses the new
  drill-down; update the cash-basis comments that say card purchases never appear.
- `lib/cash_lens_web/live/month_live/month_panel.ex`: only if a label/key tweak is needed.
- `test/cash_lens/transactions_test.exs`, `test/cash_lens_web/live/month_live/*`: new cases.
- `docs/behavior.md`: month-screen line.

**Test criteria** (ExUnit): payment R$1000 with children Alimentação −600, Transporte −300,
refund +50 → Alimentação includes 600 beside cash food spend, Transporte 300, Alimentação
net of refund per its category, residual 150; total Despesas equal to
the pre-change total; unreconciled payment → whole amount in "não detalhado";
uncategorized child → "Uncategorized"; purchase made in the previous month appears in the
payment month; no double count; reimbursement-keyed child stays in the residual; tenancy
(other user's children ignored); comparison mode shows the new rows; expanding a
category row and the "não detalhado" row lists transactions summing to the header.

## Behavior changes
- changed: Month closing — the month screen's Despesas show card-bill payments opened into their purchase categories, with an undetailed remainder row (CL-69)

## Expected Results
- [ ] For a month with a reconciled bill payment, `get_month_category_breakdown/3` returns each card child's amount inside its root category (summed with cash spend) and no row for the payment itself.
- [ ] The row "Cartão de Crédito (não detalhado)" equals |payment| minus net distributed children; a payment with no reconciled bill appears there in full.
- [ ] Total Despesas and each row's `% do total` match the pre-change values for the same data (test comparing totals).
- [ ] A card purchase dated in an earlier month is counted in the month of the bill payment, not its purchase month.
- [ ] Refund children reduce their category and uncategorized children land in "Uncategorized".
- [ ] Expanding a category row on `/months` lists the cash and card transactions summing to the row total; expanding "não detalhado" lists the payments.
- [ ] Comparison mode shows the new category rows for both months with correct deltas (LiveView test).
- [ ] Receitas are unchanged and `mix test` passes.

## Out of Scope
Accrual mode, dashboard, historical summary, monthly summary, reconciliation rules.
