# CL-87 — Link Mercado Livre orders to the line that paid them (matcher and link API)

Part 1 of CL-85. Depends on CL-84, which creates the order-ledger account
(`accounts.is_order_ledger`) and imports one transaction per Mercado Livre order on it. No UI:
no mock.

## Scope

Covers the domain layer only:

- **Manual link**: link one order, or several orders, to the line that paid them (a card charge,
  or a Pix to Mercado Pago) by setting each order's existing `parent_transaction_id` to the line's
  id. No migration.
- **Unlink**: set one order's `parent_transaction_id` back to `nil`.
- **Automatic matcher**: one-to-one, idempotent, run from a new mix task
  `mix cash_lens.link_mercado_livre [--user <email>]`.
- Keeping every existing report unchanged by a link (see "Existing parent consumers").

Does **not** cover:

- Any UI for linking/unlinking (CL-85 part 2) or the month-screen expansion of a linked line into
  its orders' categories (CL-85 part 3).
- Refunds (CL-86), categorizing orders, or changing the line's category.
- Installment charges ("Parcela 2/6", "PARC 02/06"): a fraction of an order, never a candidate.
- Multi-order linking by the matcher: the matcher only proposes one order ↔ one line; several
  orders summing to one line is done by hand through the link function.
- A dry-run mode for the mix task.

## Approach

### Vocabulary

- **Order** — a transaction on one of the user's order-ledger accounts (`is_order_ledger: true`).
  It is *linked* when its `parent_transaction_id` is set.
- **Eligible line** — a transaction of the same user that: is not on an order-ledger account; has
  `amount < 0`; has no `transfer_key` (a Pix to the user's own Mercado Pago account is a transfer,
  not a purchase); is not categorized in the `transfer` or `cartao-de-credito` subtrees (a bill
  payment is never what paid an order); and has no child that is not an order (a reconciled bill
  payment owns card charges). Card charges themselves may have their own parent (the bill payment
  that settled them): that does not affect eligibility.
- **Candidate line** (matcher only) — an eligible line whose description matches
  `mercado\s*(livre|pago)|mercadolivre|mercadopago` case-insensitively (never plain `mercado`,
  so `SUPERMERCADO X` is not one), carries no installment marker (`parc` or `parcela` followed by
  `n/m`, case-insensitive), and has no linked order yet.

### Link

`CashLens.MercadoLivre.link_orders(user, line_id, order_ids)`, `order_ids` a non-empty list:

- Every id is read through `Ownership.scope/2`. An id that is not the user's, or does not exist,
  returns `{:error, :not_found}`.
- The line must be eligible, else `{:error, :invalid_line}`. Every id in `order_ids` must be an
  order, else `{:error, :not_an_order}`; an order already linked (to this or another line) returns
  `{:error, :already_linked}`.
- **Sum rule**: the amounts of `order_ids` plus the amounts of the orders already linked to that
  line must equal the line's amount exactly (both are negative). Otherwise
  `{:error, :amount_mismatch}`. One order is the case "same amount".
- All or nothing: on any error no row changes. On success returns `{:ok, orders}` with the
  updated orders.

The sum rule makes every link complete: a line can receive orders only up to its amount, in one
call or in several calls whose cumulative sum lands exactly on it.

### Unlink

`CashLens.MercadoLivre.unlink_order(user, order_id)` sets that order's `parent_transaction_id` to
`nil` and returns `{:ok, order}`; an already unlinked order is a no-op `{:ok, order}`. The line and
the line's other orders are not changed (the line may be left partly explained; part 3 shows the
remainder). Not the user's, or not found → `{:error, :not_found}`; not an order →
`{:error, :not_an_order}`.

### Automatic matcher

`CashLens.MercadoLivre.auto_link(user)` considers every unlinked order and every candidate line of
the user. An order *matches* a line when their amounts are equal and their dates are at most 5
days apart (inclusive, either direction). It links an order to a line only when the order matches
exactly one candidate line **and** that line matches exactly one unlinked order; every other order
is skipped, as `ambiguous` (several candidates on either side) or `unmatched` (none). Links go
through the same write path as `link_orders/3`, in one database transaction. It returns
`%{linked: n, ambiguous: a, unmatched: u}`.

Because linked orders and lines with a linked order are excluded from the inputs, a second run
links nothing and never re-proposes a link that already exists. A link the user removed by hand
may be re-made by the next run (that is the automatic match; suppressing it is not in scope).

### Mix task

`mix cash_lens.link_mercado_livre [--user <email>]` parses `--user` with
`Ownership.operator_parse_args/1`, pins the user with `Ownership.operator_user!/1` (as
`mix cash_lens.import` does: `--user` may be omitted only when exactly one user exists), runs
`auto_link/1` and prints one line:
`Linked: <n>, skipped: <a + u> (ambiguous: <a>, unmatched: <u>)`. Exits 0. An unexpected argument
prints the usage and exits with status 2.

### Existing parent consumers

`parent_transaction_id` already means "this card charge was settled by that bill payment", and
`Transactions.exclude_transactions_with_children/2` hides every transaction that has a child from
`get_historical_category_summary/2` (read by the assistant's tools). Linking an order would make
its paying line vanish from that summary while the uncategorized order shows nowhere. In this task
that helper ignores children on order-ledger accounts, so a link changes no existing figure. The
other consumers are already unaffected once CL-84 is in: `exclude_transactions_with_cash_children/2`
counts only cash-account children (ledger accounts are not cash), the month screen's card-bill
detail and the statement payment matching look only at children on credit-card accounts, and
`retry_credit_card_matching` only reads `cartao-de-credito` lines, which are never eligible.
How a linked line opens into its orders is part 3's decision.

### Files touched

- `lib/cash_lens/mercado_livre.ex` (from CL-84) — public `link_orders/3`, `unlink_order/2`,
  `auto_link/1`, delegating to the modules below.
- `lib/cash_lens/mercado_livre/order_links.ex` (new) — eligibility, the sum rule, link/unlink
  writes, all through `Ownership.scope/2`.
- `lib/cash_lens/mercado_livre/order_matcher.ex` (new) — candidate selection, the 5-day
  one-to-one match, counts.
- `lib/mix/tasks/cash_lens.link_mercado_livre.ex` (new) — arg parsing, user pinning, summary line.
- `lib/cash_lens/transactions.ex` — `exclude_transactions_with_children/2` ignores children on
  order-ledger accounts.
- `AGENTS.md` — the task under "Mix aliases" and order linking under Domain Concepts.
- `docs/behavior.md` — the lines under Behavior changes.
- Tests: `test/cash_lens/mercado_livre/order_links_test.exs`,
  `test/cash_lens/mercado_livre/order_matcher_test.exs`,
  `test/cash_lens/mercado_livre_tenancy_test.exs`,
  `test/mix/tasks/cash_lens_link_mercado_livre_test.exs`.

### Test criteria

- `OrderLinksTest`: "links one order of the same amount" (card-charge line and a Pix line on a
  cash account); "links several orders that sum to the line"; "refuses orders that do not sum"
  (`{:error, :amount_mismatch}`, every order's `parent_transaction_id` still `nil`); "refuses an
  ineligible line" (transfer, `cartao-de-credito`, positive, ledger row); "refuses an already
  linked order"; "unlink clears only that order" (line and sibling order unchanged);
  "linking leaves the historical category summary unchanged".
- `OrderMatcherTest`: "links the single candidate within 5 days" (days 5 inclusive and 6 not);
  "skips an order with two candidate lines"; "skips two orders for one line"; "ignores
  SUPERMERCADO and installment lines"; "second run links nothing" (result `linked: 0`, links
  unchanged, a line already linked by hand never gets a second order).
- `MercadoLivreTenancyTest`: with users A and B holding identical orders and lines, `link_orders`
  of A's line with B's order (and the reverse) returns `{:error, :not_found}` and changes no row;
  `unlink_order` of B's order as A returns `{:error, :not_found}`; `auto_link(A)` leaves every row
  of B unlinked.
- The mix task test runs the task with `--user` on seeded data and asserts the summary line.
- `mix precommit` passes, including `user_scoping_audit_test.exs`.

## Behavior changes

- added: Transactions — A Mercado Livre order can be linked by hand to the card charge or Pix line that paid it, alone or with other orders whose amounts sum exactly to that line, and unlinked; a link changes no existing report. (`lib/cash_lens/mercado_livre/order_links.ex`) (CL-87)
- added: Transactions — `mix cash_lens.link_mercado_livre` links each unlinked order to its only Mercado Livre/Mercado Pago line of the same amount within 5 days, skips ambiguous ones, and links nothing new on a re-run. (`lib/cash_lens/mercado_livre/order_matcher.ex`) (CL-87)

## Expected Results

- [ ] `link_orders/3` with one order of the same amount as the line sets the order's `parent_transaction_id` to the line id (`OrderLinksTest` "links one order of the same amount").
- [ ] `link_orders/3` links several orders whose amounts sum exactly to the line, and returns `{:error, :amount_mismatch}` with no row changed when they do not (`OrderLinksTest` "links several orders that sum to the line", "refuses orders that do not sum").
- [ ] `unlink_order/2` sets the order's `parent_transaction_id` to `nil` and leaves the line and its other orders unchanged (`OrderLinksTest` "unlink clears only that order").
- [ ] `auto_link/1` links an order to its single candidate line of equal amount within 5 days and skips it when either side has more than one match (`OrderMatcherTest`).
- [ ] A second `auto_link/1` run returns `linked: 0` and leaves every existing link unchanged (`OrderMatcherTest` "second run links nothing").
- [ ] `mix cash_lens.link_mercado_livre --user <email>` prints `Linked: <n>, skipped: <m> (ambiguous: <a>, unmatched: <u>)` (mix task test).
- [ ] A cross-user link or unlink returns `{:error, :not_found}` and `auto_link/1` for user A leaves user B's rows unlinked (`MercadoLivreTenancyTest`).
- [ ] Linking an order leaves `get_historical_category_summary/2` unchanged (`OrderLinksTest` "linking leaves the historical category summary unchanged").

## Out of Scope

Link/unlink UI, month-screen expansion, refunds, categorizing orders, multi-order automatic
matching, installment charges, suppressing a re-match after a manual unlink, a dry-run mode.
