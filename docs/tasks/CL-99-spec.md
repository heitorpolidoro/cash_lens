# CL-99 — Fix sign of statement amount when total_a_pagar is empty

## Scope

A statement's displayed amount uses the **bill convention**: `total_a_pagar` is
positive when money is owed and negative when the card carries a credit
(`settled?/1`, the "Crédito levado para a próxima fatura" block and the forecast's
`statement_amount/2` all read it that way). Card lines use the opposite
**transaction convention**: a purchase is a negative amount, a credit a positive
one.

When `total_a_pagar` is `nil`, `CreditCards` falls back to the raw sum of the
lines without converting between the two conventions
(`amount: s.total_a_pagar || line_total` in `list_statements/1` and
`get_statement_detail/2`; `absorbed_groups/2` returns `nil` and the template falls
back to `group.line_total`). So a still-open bill whose only line is a `+46.70`
refund shows `R$ 46,70` on `/statements` — which reads as 46.70 owed — and a
bill of purchases summing `-46.70` shows `R$ -46,70`, which reads as a credit.

This task makes the fallback the negated line sum, so the amount means the same
thing whether or not a total was typed or imported.

Covered:
- the `amount` of every entry returned by `CreditCards.list_statements/1`
  (list row "Total" column, search, the "Vencida sem pagamento" gap line);
- the `amount` of `CreditCards.get_statement_detail/2` (the detail header);
- the `amount` of each group of `CreditCards.absorbed_groups/2` (the
  "Incorporada · <month>" header on the absorbing statement's detail).

The assistant's `/statements` screen summary reads the same `amount` fields, so it
follows automatically; it needs no code change.

Not covered:
- `total_a_pagar` itself, and any statement that has one — shown unchanged.
- "Soma dos lançamentos" in the detail and each line's own amount: they stay in
  the transaction convention (raw signed sum / raw amount).
- Payment matching (`statement_status/2`, `CreditCards.Matcher`): it already
  compares against both signs, so it is unaffected.
- `hub_metrics/2`: it only counts `:closed` statements, which always have a total.
- The forecast: `Forecast.statement_amount/2` computes its own value from the lines.
- Changing how imports or the manual-statement form sign lines.

## Approach

**Behavior.** For a statement without `total_a_pagar`, the amount shown is the
negated sum of its own lines. Purchases summing `-46.70` show `R$ 46,70`. A single
`+46.70` credit shows `R$ -46,70`. No lines shows `R$ 0,00` (not `R$ -0,00`;
`Formatters.format_currency/1` already prints a negative zero this way, and the
existing screen-summary assertion `"R$ 0,00 — Aberta"` must keep passing). With
`total_a_pagar` set, the amount is exactly that value, as today.

**Files touched.**
- `lib/cash_lens/credit_cards.ex` — one private helper gives the bill-convention
  amount (`total_a_pagar`, or else the negated line total). `list_statements/1`,
  `get_statement_detail/2` and `absorbed_groups/2` use it for `amount`, so an
  absorbed group always has a non-nil amount.
- `lib/cash_lens_web/live/credit_card_statement_live/index.ex` — the absorbed
  group header shows `group.amount`, dropping the `|| group.line_total` fallback,
  which is no longer reachable and has the wrong sign.
- `test/cash_lens/credit_cards_test.exs` — new tests (see below).
- `test/cash_lens_web/live/credit_card_statement_live_test.exs` — the "groups
  statements per card and badges Open, Closed and Paid" test models a purchase on
  the open statement as `+80.00` and asserts `R$ 80,00`. That passed only because
  of this bug. Write the purchase as `-80.00` so the assertion holds under the fix.
  In the `describe "absorbed cycles on the absorbing statement"` setup, create
  `setembro` with `total_a_pagar: nil`; `agosto` keeps the fixture default. The
  three existing tests in that block assert no amounts, so they are unaffected.
  Also add the new LiveView tests below.

**Test criteria.**

`statement_fixture/1` defaults `total_a_pagar` to `100.00`
(`test/support/fixtures/credit_cards_fixtures.ex`), and `absorb_into/3` does not
clear it. So every "nil-total" statement below is built with an explicit
`total_a_pagar: nil`. Without it, the test exercises the "total set" path.

- `credit_cards_test.exs`: `list_statements/1` and `get_statement_detail/2` return
  `amount == -46.70` for a nil-total statement whose only line is `+46.70`, and
  `46.70` for one whose lines sum to `-46.70`. Each also returns `line_total`
  unchanged, in the transaction convention. A statement with
  `total_a_pagar: 500.00` and lines summing to `+10.00` returns `amount == 500.00`.
  A new test in `describe "absorbed_groups/1"` absorbs a cycle created with
  `total_a_pagar: nil` and one `-66.28` line into a boleto. `absorbed_groups/2`
  returns that group with `amount == 66.28` and `line_total == -66.28`.
- `credit_card_statement_live_test.exs`: on `/statements`, a nil-total statement
  with one `+46.70` credit renders `R$ -46,70` in its row (`#statement-row-<id>`).
  The same statement's detail (`/statements?id=<id>`) shows `R$ -46,70` as the
  header amount and `Soma dos lançamentos: R$ 46,70`. A new test in
  `describe "absorbed cycles on the absorbing statement"` uses that block's shared
  setup, with `setembro` now nil-total (see Files touched). It opens the boleto's
  detail. `#absorbed-group-<setembro id>` shows `R$ 66,28`, and
  `#absorbed-group-<agosto id>` (total `100.00`, line `-120.00`) shows `R$ 100,00`.
- `screen_context_screens_test.exs` passes unchanged.
- `mix precommit` passes.

## Behavior changes

- added: Credit-card statements — A statement without a total shows the negated sum of its lines as its amount (positive = owed, negative = credit), the same convention as a typed or imported total. (`lib/cash_lens/credit_cards.ex`) (CL-99)

## Expected Results

- [ ] On `/statements`, a statement with no `total_a_pagar` whose only line is a `+46.70` credit shows `R$ -46,70` in its list row and in its detail header.
- [ ] A statement with no `total_a_pagar` whose lines sum to `-46.70` (purchases) shows `R$ 46,70` in its list row and detail header.
- [ ] A statement with `total_a_pagar` set shows exactly that value on `/statements` (`500.00` → `R$ 500,00`), whatever its lines sum to.
- [ ] On an absorbing statement's detail, a nil-total absorbed cycle with a `-66.28` line shows `R$ 66,28` in its "Incorporada" header.
- [ ] The detail's "Soma dos lançamentos" still shows the raw signed line sum (`R$ 46,70` for the single `+46.70` credit).
- [ ] `mix precommit` passes, including the new nil-total tests in `test/cash_lens/credit_cards_test.exs` and `test/cash_lens_web/live/credit_card_statement_live_test.exs`.

## Operator Results Coverage

| Original result | Spec section | Returned result |
|---|---|---|
| No `total_a_pagar` → amount on /statements is the negated line sum; a single `+46.70` credit shows as a 46.70 credit, not a debit | Scope; Approach → Behavior, Test criteria | 1, 2, 4 |
| Statements with `total_a_pagar` set keep showing that value unchanged | Scope → Not covered; Approach → Behavior | 3 |

## Out of Scope

- Re-signing stored transactions or statement totals; no migration.
- Any change to payment matching, statement status, hub metrics or the forecast.

Mock: [`docs/tasks/CL-99-mock.html`](CL-99-mock.html) — before/after of the list row,
detail header and absorbed-cycle header.
