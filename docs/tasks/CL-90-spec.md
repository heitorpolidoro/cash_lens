# CL-90 — Break a transaction into line items

Mockup: [`docs/tasks/CL-90-mock.html`](CL-90-mock.html) — the "Detalhes da Transação" modal with the new **Itens** section in five scenarios (no items, partly itemised, fully itemised, items exceeding the transaction, an income), the add/edit form, and the open question on item categories (A or B).

## Scope

A Mercado Livre card charge, a Pix or a supermarket purchase is one transaction that paid for several things. This task lets the user open a transaction and record those items by hand: each has a description, an amount and an optional category, and the screen shows how much of the transaction is still unexplained. Items are **informational**: they are stored and shown, and no balance, report or total is computed from them.

Covered:

- A `transaction_items` table and the `CashLens.Transactions.TransactionItem` schema: `description` (required), `amount` (required, never zero), `category_id` (optional), owned by a user and tied to one transaction. An item is deleted with its transaction; deleting its category keeps the item and clears `category_id`.
- A user-scoped context, `CashLens.Transactions.Items`: list, get, create, update, delete, a form changeset and a pure `summarize/2` for the remaining amount. The later Mercado Livre task will fill items through it.
- An **Itens** section in the transaction detail modal (`/transactions/:id`): the items in the order they were added, an add/edit form, remove, and the totals.
- The sign rule of transactions: negative is money out. Items of an expense are negative, and `remaining = transaction amount − Σ items`; an item of the opposite sign (a discount line) is allowed.
- Registration as an owned table: `CashLens.Ownership` (so `CashLens.Privacy` exports and deletes items), `rls_test.exs`, `user_ownership_test.exs`.

**Decision on the open question — item categories are informational.** Reports keep using the transaction's own category: `get_month_category_breakdown/3`, the category pages, the dashboard, the forecast and the assistant read no item. Making items count would replace a charge by its items in every report that totals by category, decide where the unexplained remainder goes and how a discount line nets out — a cross-cutting change with a double-counting risk, so a task of its own. It also matches the operator's result that category totals stay unchanged. The form says so under the category field. The question is on the card too (mock section 2, A or B); either answer leaves this task as specified, and B only adds a follow-up.

Not covered:

- Filling items from the Mercado Livre scraper (a later task that depends on this one and on CL-84).
- Item categories in any report, total, forecast or balance.
- Items in the statement list (no marker, count, filter or search), the JSON API, the assistant (tools and screen summary), the importer and the dedup fingerprint.
- Splitting a transaction into several; copying items to a transfer's other leg or to installment siblings.
- Reordering, quantity/unit price, bulk entry, per-item date/account/notes, a cap on the number of items.

## Approach

**Data.** One migration, `priv/repo/migrations/20261027150000_create_transaction_items.exs`, new table only, `up` and `down` defined. Columns: `id` UUID; `user_id` NOT NULL → `users` (`RESTRICT`); `transaction_id` NOT NULL → `transactions` (`ON DELETE CASCADE`); `description` string NOT NULL; `amount` decimal NOT NULL; `category_id` nullable → `categories` (`ON DELETE SET NULL`); `seq`, an identity column that orders items by insertion, as `assistant_messages.seq` does; timestamps. Indexes on `user_id`, `(transaction_id, seq)` and `category_id`. Row-level security `ENABLE` + `FORCE` and the `user_isolation` policy copied from `20261019150000_create_pending_import_rows.exs`. The moduledoc gives the outcome of each `docs/migration-checklist.md` item, as that migration does, and says `down` drops the table and discards the items.

**Item rules** (`TransactionItem.changeset/2`). It casts `description`, `amount` and `category_id` only, so `user_id` and `transaction_id` never come from attrs. The description is trimmed, required (blank or whitespace-only is rejected) and at most 255 characters. The amount is required, may have either sign, and zero is rejected whatever its scale (`0`, `0.00`, `-0.0`). The category is optional and must be the user's own (`Ownership.validate_owned/3`, an error on `:category_id`), with a foreign-key constraint.

**Context.** `CashLens.Transactions.Items`, the user first like every context:

- `list_items(user, transaction)` returns the items in `seq` order, and `[]` for a transaction that is not the user's.
- `get_item(user, id)` returns the user's item or `nil` (also for a malformed id).
- `create_item(user, transaction, attrs)` returns `{:ok, item}` or `{:error, changeset}`, and `{:error, :not_found}` when `transaction` is not the user's; owner and transaction come from the arguments.
- `update_item(user, item, attrs)` and `delete_item(user, item)` re-fetch the item as the user's own; anyone else's gives `{:error, :not_found}` and changes nothing.
- `change_item(item, attrs)` feeds the form.
- `summarize(amount, items)` is pure and returns `%{items_total, remaining, status}`. `remaining = amount − items_total`, compared as decimals, never with `==`. Status: `:empty` (no items), `:complete` (remaining is zero), `:partial` (non-zero with the sign of `amount`), `:over` (the opposite sign, or any remainder when `amount` is zero).

An item write touches `transaction_items` only: no balance rebuild, no matcher, no Oban job.

**Screen.** `TransactionLive.ItemsComponent`, a live component whose root is `<section id="transaction-items" data-status=...>`, is rendered in the existing show modal of `index.html.heex`, between the details grid and the Fechar/Editar buttons, with `transaction`, `categories` and `current_user` from the LiveView. It loads its own items, talks to the context only, and keeps an open form (and what was typed) when the parent re-renders — a category created elsewhere re-renders the list. Opening the modal costs one query; the list and `Index` gain none. Money goes through `CashLensWeb.Formatters.format_currency/1`; the amount field parses with `AmountInput` and shows its Despesa/Receita hint, as the transaction form does.

| Element | Hook | Text |
|---|---|---|
| Section | `#transaction-items`, `data-status` = `empty`/`partial`/`complete`/`over` | title "Itens", plus a count once there is one |
| Empty state | — | "Nenhum item registrado. Detalhe o que esta transação pagou." |
| Add button | `#add-transaction-item` (hidden while a form is open) | "Adicionar item" |
| Row | `#transaction-item-<id>` | description, category name or "Sem categoria", signed amount (red out, green in) |
| Row buttons | `#edit-transaction-item-<id>`, `#delete-transaction-item-<id>` | aria-labels "Editar item", "Remover item"; `data-confirm` "Remover este item?" |
| Form | `#transaction-item-form`, params under `item` | "Descrição", "Valor (R$)", "Categoria" (prompt "(Sem categoria)"), help "Informativa: os relatórios continuam usando a categoria da transação.", buttons "Cancelar" and "Salvar item" |
| Totals (only with ≥ 1 item) | `#transaction-items-sum`, `#transaction-items-remaining`, `#transaction-items-status` | "Soma dos itens", "Restante"; status "Falta detalhar" / "Totalmente detalhada" / "Itens excedem a transação em R$ X" (X is the excess, unsigned) |

Add opens a blank form with the amount pre-filled by the remaining amount when the status is `empty` or `partial` (blank otherwise); edit opens the item's values; one form is open at a time, and edit replaces the row. A failed save keeps the form with its errors (an unparseable amount reads "Valor inválido"); a good one closes it and reloads items and totals. Item ids sent by the browser are resolved through `Items.get_item/2`; an id that is not the user's sends `{:component_error, "Item não encontrado."}` to the LiveView and changes nothing.

**Files touched**

- `priv/repo/migrations/20261027150000_create_transaction_items.exs` (new) — table, indexes, RLS and policy.
- `lib/cash_lens/transactions/transaction_item.ex` (new) — schema and changeset.
- `lib/cash_lens/transactions/items.ex` (new) — the context.
- `lib/cash_lens/ownership.ex` — `TransactionItem` joins `@domain_schemas` ahead of `Transaction` (dependents first); `Privacy` follows from it.
- `lib/cash_lens_web/live/transaction_live/items_component.ex` (new) — the component.
- `lib/cash_lens_web/live/transaction_live/index.html.heex` — renders the component in the show modal.
- `test/support/fixtures/transactions_fixtures.ex` — `transaction_item_fixture/1`.
- Tests: new files below, and updates to `rls_test.exs`, `user_ownership_test.exs` and `privacy_test.exs`.
- `AGENTS.md` — file map and a "Transaction item" domain concept; `docs/behavior.md` — the lines below.

**Test criteria**

- `test/cash_lens/transactions/transaction_item_test.exs` (changeset): blank and whitespace-only descriptions, a 256-character one, and zero amounts (`0`, `0.00`) are rejected; a negative and a positive amount with and without a category are accepted; the description is stored trimmed; `user_id` and `transaction_id` in attrs are ignored; another user's category is an error on `:category_id`.
- `test/cash_lens/transaction_items_test.exs` (context and schema): CRUD; `list_items/2` follows insertion order; `summarize/2` gives the four statuses (including a discount line and a zero written as `Decimal.new("0.00")`); the catalog shows `transaction_id` NOT NULL with `CASCADE`, `category_id` nullable with `SET NULL`; `delete_transaction/2` and `delete_all_transactions/1` remove the items; deleting a category keeps the item with a nil category.
- `test/cash_lens/transaction_items_totals_test.exs`: for a month with an income and two categorised expenses, one of them itemised, the account's balance rows (ids and figures, from `Accounting.list_balances/4`), `get_monthly_summary/4`, `get_month_category_breakdown/3` and `get_filtered_summary/2` are captured, then an item is added with a category different from its transaction's, one without a category, one edited (amount and category) and one removed; after each step the captured values are equal.
- `test/cash_lens/transaction_items_tenancy_test.exs`, in the style of `transactions_tenancy_test.exs` (calls for B run pinned to A, so only `Ownership.scope/2` can keep A's rows out): B's `list_items`/`get_item` see nothing of A's; `create_item`, `update_item` and `delete_item` on A's transaction or item return `{:error, :not_found}` and leave the rows unchanged; B cannot give an item A's category.
- Registry: `rls_test.exs` lists `transaction_items` in `@tables` and seeds one item per user; `user_ownership_test.exs` lists the table, counts 16 domain schemas (was 15) and checks items come before transactions; `privacy_test.exs` checks the export holds only the user's items and `delete_account/2` removes them.
- `test/cash_lens_web/live/transaction_live/items_component_test.exs` (through `live(conn, ~p"/transactions/#{tx}")`): the empty state with no totals; add (the amount pre-filled with the remaining) shows the row, `R$ -180,00` sum and `R$ -120,00` remaining on a `-300,00` expense; the last item gives `data-status="complete"` and "Totalmente detalhada"; an excess gives `over` and its amount; a positive item on an income works the same; edit and cancel; remove, back to `empty` when none is left; blank description, `0` and `abc` show errors and save nothing; a forged item id of another user changes nothing and shows the error flash.
- `user_scoping_audit_test.exs` and `mix precommit` pass.

## Behavior changes

- added: Transactions — A transaction's detail screen lists the items it paid for (description, signed amount, optional category), lets the user add, edit and remove them, and shows the amount still to itemise: the transaction amount minus the items. (`lib/cash_lens_web/live/transaction_live/items_component.ex`) (CL-90)
- added: Transactions — Transaction items are informational: they change no balance, monthly summary, category total or forecast, and are deleted with their transaction. (`lib/cash_lens/transactions/items.ex`) (CL-90)
- added: Transactions — Another user's transaction items are never read or changed; writes return `{:error, :not_found}`. (`test/cash_lens/transaction_items_tenancy_test.exs`) (CL-90)

## Expected Results

- [ ] A schema test and `rls_test.exs` show `transaction_items` exists with NOT NULL `user_id`, `transaction_id`, `description` and `amount`, a nullable `category_id`, and forced row-level security with one `user_isolation` policy.
- [ ] Deleting a transaction, with `delete_transaction/2` or `delete_all_transactions/1`, deletes its items (schema test).
- [ ] The item changeset rejects a blank or whitespace-only description and a zero amount, and accepts a signed non-zero amount with or without a category (changeset test).
- [ ] Opening `/transactions/:id` lists the transaction's items, and the user can add, edit and remove an item there, the list updating after each action (LiveView test).
- [ ] The detail screen shows the transaction amount minus the sum of its items as "Restante", "Totalmente detalhada" when that is zero, and the excess when the items exceed the transaction (LiveView test).
- [ ] Adding, editing and removing items, with and without item categories, leaves the account's balances, `get_monthly_summary/4`, `get_month_category_breakdown/3` and `get_filtered_summary/2` unchanged (test comparing values before and after).
- [ ] User A cannot read, create, edit or delete user B's items, and `user_scoping_audit_test.exs` passes (ownership test).
- [ ] `Privacy.export/1` includes the user's `transaction_items` rows and `Privacy.delete_account/2` removes them (privacy test).

## Operator Results Coverage

| Original result | Spec section | Returned result |
|---|---|---|
| Migration creates `transaction_items` with the `transactions` RLS policy shape, and deleting a transaction deletes its items | Approach — Data; Test criteria — context and schema, registry | 1 (table and RLS), 2 (cascade) |
| Item changeset rejects a blank description and a zero amount | Approach — Item rules; Test criteria — changeset | 3 |
| Detail screen lists items and lets the user add, edit and remove one | Approach — Screen; Test criteria — LiveView | 4 |
| Remaining amount, and "fully itemised" at zero | Approach — Context (`summarize/2`), Screen; Test criteria — LiveView | 5 (extended with the excess state) |
| Items leave balances, monthly summary and category totals unchanged | Scope — decision on item categories; Test criteria — totals | 6 |
| User A cannot touch user B's items; `user_scoping_audit_test.exs` passes | Approach — Context; Test criteria — tenancy, audit | 7 |
| *(added)* Items are part of the account export and deletion | Approach — Files touched (`ownership.ex`); Test criteria — registry | 8 |

## Out of Scope

Follow-ups, each its own task: items filled from the Mercado Livre scraper; item categories counting in reports; a marker or filter for itemised transactions in the statement list; items in the assistant's tools and screen summary.
