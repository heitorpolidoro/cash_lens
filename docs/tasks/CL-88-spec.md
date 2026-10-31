# CL-88 — Link and unlink Mercado Livre orders by hand from the transactions screen

Part 2 of CL-85. Builds on CL-87 (`CashLens.MercadoLivre.link_orders/3`, `unlink_order/2`, the
"eligible line" rules) and CL-84 (the order-ledger account and its orders). Mock:
[`CL-88-mock.html`](CL-88-mock.html).

## Scope

Covers a **"Pedidos Mercado Livre"** section inside the transaction detail modal
(`#transaction-show-modal`, opened at `/transactions/:id`) of a Mercado Livre paying line, from
which the user:

- sees the orders already linked to the line and how much of the line they explain;
- ticks one or several unlinked orders from a candidate list and links them with one
  **Vincular** button;
- unlinks a linked order with its own **Desvincular** button.

Adds the read functions the section needs to `CashLens.MercadoLivre` (CL-87 exposes only writes).

Does **not** cover:

- Any change to `link_orders/3`, `unlink_order/2`, the sum rule or the matcher (CL-87).
- The month-screen expansion of a linked line into its orders' categories (CL-85 part 3).
- Showing, on an order's own modal, which line paid it; a link entry point from the list rows;
  a text search over orders; categorizing orders from the section; refunds (CL-86).
- Refreshing the statement list after a link (a link changes no list row).

## Approach

### When the section appears

The section renders only when the modal's transaction is a **paying line**: it is an *eligible
line* by CL-87's rules (not on an order-ledger account, `amount < 0`, no `transfer_key`, not in
the `transfer` or `cartao-de-credito` subtrees, no child that is not an order) **and** either its
description matches CL-87's Mercado Livre pattern without an installment marker, or it already
has at least one linked order (so a line linked by hand stays reachable). Every other transaction —
an order itself, a supermarket line, a transfer, a credit — renders the modal exactly as today.
The predicate reuses CL-87's eligibility and pattern code rather than restating it.

### What the section shows

- **Header**: the line amount, the sum of linked orders, and the remainder still unexplained
  ("Restante").
- **Linked orders** (`#ml-linked-orders`): each with date, description, amount and a
  **Desvincular** button. Empty state: "Nenhum pedido vinculado."
- **Candidates** (`#ml-candidate-orders`): the user's unlinked orders dated within 30 days either
  side of the line date, sorted with orders whose amount equals the remainder first, then by
  distance in days to the line date; at most 50 rows. Each row has a checkbox, date, description
  and amount. A footer shows the running total of the ticked orders against the remainder, and
  **Vincular** is enabled whenever at least one order is ticked. When the remainder is zero the
  candidate list is replaced by "Todos os pedidos desta linha já estão vinculados." Empty state:
  "Nenhum pedido sem vínculo perto desta data."
- Every read goes through `Ownership.scope/2`; another user's orders never appear.

### Linking and unlinking

- **Vincular** calls `MercadoLivre.link_orders(user, line.id, ticked_ids)`. On `{:ok, _}` the
  section reloads (ticked orders move to the linked list, ticks clear) and the screen shows the
  flash "Pedidos vinculados." On `{:error, :amount_mismatch}` the section shows, inside the modal,
  `#ml-link-error` with "A soma dos pedidos selecionados (R$ X) não fecha com o restante da linha
  (R$ Y)." and keeps the ticks; no row changes. Any other error shows a generic message in the
  same element.
- **Desvincular** calls `MercadoLivre.unlink_order(user, order_id)`; the section reloads, the
  order is back among the candidates, and the flash reads "Pedido desvinculado."
- Ids come from the client, so each event resolves them for the current user; CL-87's
  `{:error, :not_found}` is shown as the generic error.

### Files touched

- `lib/cash_lens/mercado_livre.ex` — public reads: `paying_line?/2` (user, transaction),
  `list_linked_orders/2` (user, line), `list_candidate_orders/2` (user, line, applying the window,
  order and cap above).
- `lib/cash_lens/mercado_livre/order_links.ex` — expose its eligibility check so `paying_line?/2`
  reuses it (no rule change).
- `lib/cash_lens/mercado_livre/order_matcher.ex` — expose `ml_description?/1` (true when the description
  matches the pattern and has no installment marker), with no rule change, so `paying_line?/2`
  reuses it.
- `lib/cash_lens_web/live/transaction_live/mercado_livre_link_component.ex` (new) — the section:
  loads its data on `update/2`, holds the ticked ids, handles tick, link and unlink events.
- `lib/cash_lens_web/live/transaction_live/index.html.heex` — render the component inside
  `#transaction-show-modal`, between the details and the action buttons, when
  `paying_line?/2` is true.
- `lib/cash_lens_web/live/transaction_live/index.ex` — compute `paying_line?` when the show
  modal opens; `handle_info` for the component's flash message.
- `docs/behavior.md` — the line under Behavior changes.
- Tests: `test/cash_lens_web/live/mercado_livre_link_component_test.exs` (new),
  `test/cash_lens/mercado_livre/order_reads_test.exs` (new).

### Test criteria

`MercadoLivreLinkComponentTest` (LiveView, `/transactions/:id`), with an order-ledger account,
orders and paying lines built through fixtures:

- "shows candidate orders for a paying line": rows for the unlinked orders in the window, none for
  an order 31 days away.
- "links one order" and "links several orders that sum to the line": after ticking and clicking
  Vincular, each order read back from the database has `parent_transaction_id == line.id` and is in
  `#ml-linked-orders`.
- "mismatched selection shows an error": `#ml-link-error` is rendered inside the modal and every
  ticked order still has `parent_transaction_id == nil`.
- "unlink returns the order to the candidates": after Desvincular the order's
  `parent_transaction_id` is `nil` and its row is in `#ml-candidate-orders`.
- "no section for other transactions": a `SUPERMERCADO` line, a transfer, a credit and an order
  render the modal without `#ml-link-section`.
- "never lists another user's orders": user B's identical order in the window is absent from user
  A's candidate list.

`OrderReadsTest`: `paying_line?/2` true/false cases above; `list_candidate_orders/2` excludes linked
orders, applies the window, ordering and cap of 50; both reads ignore another user's rows.

`mix precommit` passes, including `user_scoping_audit_test.exs`.

## Behavior changes

- added: Transactions — The detail modal of a Mercado Livre paying line lists its linked orders and nearby unlinked ones, links a selection whose amounts sum to the line's remainder, and unlinks an order. (`lib/cash_lens_web/live/transaction_live/mercado_livre_link_component.ex`) (CL-88)

## Expected Results

- [ ] The detail modal of a Mercado Livre paying line renders `#ml-link-section` listing the user's unlinked orders within 30 days of the line (`MercadoLivreLinkComponentTest` "shows candidate orders for a paying line").
- [ ] Ticking one or several orders that sum to the line and clicking Vincular sets each order's `parent_transaction_id` to the line id (`MercadoLivreLinkComponentTest` "links one order", "links several orders that sum to the line").
- [ ] Clicking Vincular with a selection that does not sum to the remainder renders `#ml-link-error` in the modal and leaves every order unlinked (`MercadoLivreLinkComponentTest` "mismatched selection shows an error").
- [ ] Desvincular sets the order's `parent_transaction_id` to `nil` and the order reappears in `#ml-candidate-orders` (`MercadoLivreLinkComponentTest` "unlink returns the order to the candidates").
- [ ] The modal of a non-paying transaction (supermarket line, transfer, credit, order) has no `#ml-link-section` (`MercadoLivreLinkComponentTest` "no section for other transactions").
- [ ] User B's orders never appear in user A's candidate list (`MercadoLivreLinkComponentTest` "never lists another user's orders").
- [ ] `docs/tasks/CL-88-mock.html` exists and `mix test test/cash_lens_web/live/mercado_livre_link_component_test.exs test/cash_lens/mercado_livre/order_reads_test.exs` passes.

## Operator Results Coverage

The task arrived with seven results (written at the CL-85 split); each is kept:

1. Section lists unlinked candidate orders → "What the section shows" → result 1.
2. Select one or several and link → "Linking and unlinking" → result 2.
3. Mismatched sum shows an error, changes nothing → "Linking and unlinking" → result 3.
4. Unlink sets `nil`, order reappears → "Linking and unlinking" → result 4.
5. No section on a non-paying line → "When the section appears" → result 5.
6. Never another user's orders → "What the section shows" → result 6.
7. Mock exists and the component test passes → Files touched, mock → result 7.

## Out of Scope

Changes to CL-87's link rules or matcher, the month-screen expansion (CL-85 part 3), refunds
(CL-86), a "paid by" view on an order's modal, a link entry point from list rows, text search over
orders, categorizing orders from the section.
