# CL-86 — Link Mercado Pago refunds to the order they reverse

Part 3 of CL-82, blocked on CL-84 (which creates the order-ledger account, `is_order_ledger`,
and one transaction per Mercado Livre order). Mock: [`CL-86-mock.html`](CL-86-mock.html).

## Scope

Covers:

- A **refund link**: a credit on one of the user's non-ledger accounts can point at the
  Mercado Livre order it reverses (an order = a transaction on an `is_order_ledger` account).
  One refund links to at most one order; one order may carry several refunds (partial refunds)
  whose amounts together never exceed the order's absolute amount.
- **Suggestions**: a credit whose description starts with `Pix-Envio devolvido - MERCADO PAGO`
  (case-insensitive) is suggested against orders of the same absolute amount.
- **Accept / reject / link by hand / unlink**, from a "Pedido Mercado Livre" modal opened from the
  credit's row on `/transactions`. A rejected pair is stored and never suggested again.
- **Category follows the order**: linking sets the refund's category to the order's, and a later
  category change on the order is carried to its linked refunds, so the refund books as the
  reversal of the order's category.
- The two Conta Corrente refunds parked in `Compras` (R$ 1.588,90 on 2025-02-06, R$ 65,94 on
  2025-02-13) are covered by a fixture test with those amounts; linking the real rows is the
  operator's click once CL-84's import has run.

Does **not** cover:

- Linking orders to the card charge / Pix that paid them (CL-85).
- Any change to how the month screen, summaries or balances treat a credit in an expense
  category: the refund is counted wherever a credit in that category is counted today. Netting
  refunds against expense rows is a separate decision.
- Refund patterns other than `Pix-Envio devolvido - MERCADO PAGO` for *suggestions* (card
  "estornos", etc.); any credit can still be linked by hand.
- A bulk or automatic (no-click) linking pass, a dedicated refunds screen, and showing refunds on
  the order's own row.
- Restoring the refund's previous category on unlink.

## Approach

**Storage.** Transactions gain a nullable `refunded_order_id` referencing `transactions`
(`ON DELETE SET NULL`, indexed), set on the refund row. Rejections live in a new table
`rejected_refund_order_pairs` (`user_id`, `refund_id`, `order_id`, unique on the pair, both FKs
`ON DELETE CASCADE`), with RLS per `docs/migration-checklist.md` item 5.

**What can be linked.** The refund must be the user's, have `amount > 0`, sit on a
non-ledger account, carry no `transfer_key` and no `reimbursement_link_key`, and not already be
linked. The order must be the user's, sit on an `is_order_ledger` account, and have
`amount < 0`. The link is refused (`{:error, reason}`, nothing written) when the refund plus the
refunds already linked to that order exceed the order's absolute amount. The capacity check and
the write run in one DB transaction with the order row locked, so two concurrent links cannot
overshoot. Either id belonging to another user gives `{:error, :not_found}`.

**Suggestions** for one refund (computed when its modal opens; no stored suggestions): only when
the refund is linkable, unlinked, and its description matches the pattern. Candidates are orders
with exactly the refund's absolute amount, no refund linked yet, date on or before the refund's
and at most 180 days earlier, not in a rejected pair with this refund — closest date first, at
most 5.

**Manual link.** The same modal has a search (description or amount) over the user's orders
whose remaining capacity covers the refund, regardless of pattern, date window or rejection.

**Category.** Linking writes the refund's `category_id` = the order's `category_id` (nil when
the order is uncategorized) through the normal update path, so balances rebuild. When an order's
category changes through `update_transaction/3` or `update_transaction_category/3`, every
refund linked to it gets the same category. Unlink clears `refunded_order_id` only; the refund
keeps its current category.

**UI** (`/transactions`, see mock). A credit row on a non-ledger account gets a
"Pedido Mercado Livre" action (shopping-bag icon). A linked refund row shows an
"Estorno de pedido" badge that opens the same modal. The modal shows: the refund; if linked,
the order (date, description, amount, category) with **Desvincular**; otherwise a
"Sugestões" list with **Vincular** and **Rejeitar** per order, then the search with
**Vincular** per result, and empty states for both. A refused link shows an error flash and
keeps the modal open.

### Files touched

- `priv/repo/migrations/<ts>_add_refund_order_links.exs` — `transactions.refunded_order_id`, its
  index and FK; `rejected_refund_order_pairs` with RLS; checklist outcome recorded in the PR.
- `lib/cash_lens/transactions/transaction.ex` — `refunded_order_id` field, cast, `validate_owned`,
  FK constraint.
- `lib/cash_lens/mercado_livre/rejected_refund_order_pair.ex` (new) — schema + changeset.
- `lib/cash_lens/mercado_livre/refunds.ex` (new) — suggestions, manual candidates, link, unlink,
  reject; all reads through `Ownership.scope/2`.
- `lib/cash_lens/transactions.ex` — the two category-update functions carry an order's new
  category to its linked refunds.
- `lib/cash_lens/ownership.ex`, `lib/cash_lens/privacy.ex` — register the new schema.
- `lib/cash_lens_web/live/transaction_live/refund_order_link_component.ex` (new) — the modal.
- `lib/cash_lens_web/live/transaction_live/index.ex`, `index.html.heex` — row action, badge,
  open/close and result messages.
- `AGENTS.md` — the refund link under Domain Concepts and the new files in the directory map.
- `docs/behavior.md` — the lines under Behavior changes.
- Tests: `test/cash_lens/mercado_livre/refunds_test.exs`,
  `test/cash_lens/mercado_livre/refunds_tenancy_test.exs`,
  `test/cash_lens_web/live/transaction_live/refund_order_link_test.exs`, and the new table in
  `@tables` of `test/cash_lens/rls_test.exs`.

### Test criteria

- `RefundsTest` "suggests same-amount order": a `Pix-Envio devolvido - MERCADO PAGO INSTITUICAO D`
  credit gets the same-amount order and not a different-amount, later-dated, >180-day-old or
  other-account order; a credit with another description gets no suggestion.
- `RefundsTest` "rejected pair is not suggested again": after reject, the order is absent from
  the refund's suggestions and a `rejected_refund_order_pairs` row exists.
- `RefundsTest` "linked refund and full order": a linked refund has no suggestions; an order with
  a refund linked is not suggested for another; a link that would exceed the order's amount
  returns an error and writes nothing; two partial refunds summing to the amount both link.
- `RefundsTest` "CL-82 refunds": a Conta Corrente fixture with credits 1588.90 (2025-02-06) and
  65.94 (2025-02-13), both in `Compras`, and orders −1588.90 and −65.94 in other categories:
  each refund's first suggestion is its order; after accepting, `refunded_order_id` points at it
  and the refund's category is the order's, not `Compras`.
- `RefundsTest` "category follows the order": changing a linked order's category through either
  update function changes the refund's; unlink clears the link and keeps the category.
- `RefundsTenancyTest`: user B's orders never appear in user A's suggestions or search; linking,
  unlinking or rejecting with an id of user B returns `{:error, :not_found}` and changes nothing.
- `RefundOrderLinkTest` (LiveView): open the modal from a refund row, accept a suggestion (badge
  appears, link stored), unlink (link removed), link by hand through the search, reject (the
  suggestion disappears).
- `mix precommit` passes, including `user_scoping_audit_test.exs` and `rls_test.exs`.

## Behavior changes

- added: Transactions — A credit whose description starts with "Pix-Envio devolvido - MERCADO PAGO" is suggested against Mercado Livre orders of the same absolute amount; any credit can be linked to an order by hand and unlinked, and a rejected suggestion is not offered again. (`lib/cash_lens/mercado_livre/refunds.ex`) (CL-86)
- added: Transactions — A refund linked to an order takes the order's category and follows later changes to it, and the refunds linked to one order never exceed its amount. (`lib/cash_lens/mercado_livre/refunds.ex`) (CL-86)

## Expected Results

- [ ] A `Pix-Envio devolvido - MERCADO PAGO` credit is suggested only against same-absolute-amount orders inside the 180-day window (`RefundsTest` "suggests same-amount order").
- [ ] Accepting a suggestion, linking by hand and unlinking set and clear `refunded_order_id` from the modal on `/transactions` (`RefundOrderLinkTest`).
- [ ] A rejected pair is stored and absent from later suggestions (`RefundsTest` "rejected pair is not suggested again").
- [ ] A linked refund gets no suggestions, and a link that would exceed the order's amount is refused with nothing written (`RefundsTest` "linked refund and full order").
- [ ] With fixture refunds of 1588.90 (2025-02-06) and 65.94 (2025-02-13), each is linked to its same-amount order (`RefundsTest` "CL-82 refunds").
- [ ] After linking, each of those refunds has its order's category instead of `Compras`, and follows the order's category changes (`RefundsTest` "CL-82 refunds", "category follows the order").
- [ ] User B's orders and refunds are never suggested to, listed for, or linked by user A (`RefundsTenancyTest`).
- [ ] [operator] After CL-84's import, the two real Conta Corrente refunds of 2025-02 each show their order under "Sugestões", and once accepted they no longer appear in `Compras`.

## Operator Results Coverage

The task arrived with seven results (`operator_expected_results` is empty; they came from the
CL-82 split). All seven are kept, refined; an eighth `[operator]` line covers the real rows.

| Task result | Spec section | Returned result |
|---|---|---|
| Pattern credits suggested against same-amount order, named test | Approach "Suggestions" | 1 |
| Accept, link by hand, unlink; LiveView test | Approach "Manual link", "UI" | 2 |
| Rejected suggestion stored, not suggested again | Approach "Storage", "Suggestions" | 3 |
| Linked refund not suggested again; order not over-refunded | Approach "What can be linked" | 4 |
| The two 2025-02 refunds linked to their order, test/fixture with those amounts | Test criteria "CL-82 refunds" | 5, 8 |
| Linked refunds leave `Compras` for the order's category | Approach "Category" | 6, 8 |
| Another user's data never read, suggested or linked | Approach "What can be linked", Test criteria | 7 |

## Out of Scope

Order-to-payment linking (CL-85), month-screen netting of refunds, other suggestion patterns,
automatic linking, a refunds screen, refunds shown on order rows, restoring the category on
unlink.
