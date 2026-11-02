# CL-93 — Fix Mercado Livre pack orders duplicated by the scraper

## Scope

Covers:
- **Deduplication of pack entries in the scraper**: When scraping purchases from Mercado Livre, group or deduplicate multi-item cart purchases by their pack/purchase identifier in the URL (`/my_purchases/<id>/status` or `/purchases/(?:pack/)?<id>/detail`), so that multiple links or items in the same pack do not trigger redundant detail-page fetches that replicate checkout data across orders.
- **Item-level extraction on detail pages**: On order detail pages, extract each purchased product item's own title and individual item price rather than copying the checkout's split payment method rows (e.g. credit card payment rows and Mercado Pago balance rows) across all items.
- **Distinct keys for pack items**: Ensure each extracted order item from a pack is stored with a unique `orderId` key (using the specific item/order identifier or a pack-scoped item suffix).
- **Cleanup of unlinked order transactions**: Add a `--clean` flag to `mix cash_lens.import_mercado_livre` (and a corresponding `clean: true` option in `CashLens.MercadoLivre.import_orders/3`) that deletes unlinked order transactions on the user's order-ledger account (`is_order_ledger: true`) before importing the fresh JSON scrape file, removing cross-order duplicate and mispriced rows while preserving any transactions that have already been linked.
- **Multi-user isolation**: Ensure cleanup and re-import actions are strictly scoped to the target user and never delete or modify other users' transactions.

Does **not** cover:
- Running Playwright against live Mercado Livre servers in automated CI (session cookies and live authentication remain an `[operator]` step).
- Modifying transactions that are already linked to paying lines or refunds (`parent_transaction_id IS NOT NULL`).
- Modifying refund-linking or payment-linking rules (CL-86, CL-87, CL-88).
- Any new web UI screens or components (this is a backend data import and scraper fix).

## Approach

### Behavior

1. **Scraper deduplication & item extraction (`assets/scrapers/mercado_livre_orders.js`)**:
   - During the list-page walk, parse the purchase/pack ID from each purchase link's URL path (`/\/my_purchases\/(\d+)\/status/` or `/\/purchases\/(?:pack\/)?(\d+)\/detail/`).
   - Group entries by this purchase/pack ID before processing detail pages, or avoid queueing duplicate detail-page navigations for the same pack URL.
   - In `extractDetailPage`, detect when a page represents a multi-item purchase. Instead of collecting payment method rows from `.bf-ui-detail-row` (which represent card charges or balance splits for the whole checkout) and concatenating all titles with `" + "`, locate individual product rows or product price elements (`meta[itemprop="price"]`, `.bf-ui-rich-price`, or the price adjacent to each item title).
   - Return one entry per item with its own title, its own price, its date, and its unique order key.

2. **Order ledger cleanup (`lib/cash_lens/mercado_livre.ex` & `lib/mix/tasks/cash_lens.import_mercado_livre.ex`)**:
   - `CashLens.MercadoLivre.import_orders/3` accepts an optional `clean: boolean` option (defaulting to `false`).
   - When `clean: true` is specified, find the user's order-ledger account (`is_order_ledger: true`) and delete all transactions on that account owned by `user` where `is_nil(parent_transaction_id)` (unlinked orders). If an order has been linked to a paying line or refund, it is kept.
   - Returns the count of deleted unlinked orders as part of the result tuple, e.g. `%{cleaned: count, imported: n, existing: n, skipped: n, account_created: bool}`.
   - `Mix.Tasks.CashLens.ImportMercadoLivre` parses `--clean` in its CLI arguments, passes `clean: true` to `import_orders/3`, and prints the number of removed unlinked orders.

### Files touched

- `assets/scrapers/mercado_livre_orders.js`: Deduplicate pack entries by purchase/pack URL ID before detail page navigation; extract per-item titles and item prices instead of checkout payment method rows.
- `lib/cash_lens/mercado_livre.ex`: Add support for `clean: true` option in `import_orders/3` to delete unlinked orders on the user's order-ledger account before inserting new orders.
- `lib/mix/tasks/cash_lens.import_mercado_livre.ex`: Add `--clean` CLI option parsing and report cleaned orders in the command output.
- `docs/behavior.md`: Update the `mix cash_lens.import_mercado_livre` behavior registry item to reflect the `--clean` option.
- `test/cash_lens/mercado_livre_test.exs`: Add unit tests for `import_orders/3` with `clean: true` (verifying unlinked orders are removed, linked orders are preserved, and multi-item pack fixtures import each item with its own amount and title).
- `test/cash_lens/mercado_livre_tenancy_test.exs`: Add a test verifying that user A running import with `clean: true` never deletes user B's order-ledger transactions.
- `test/mix/tasks/cash_lens_import_mercado_livre_test.exs`: Add test asserting that `mix cash_lens.import_mercado_livre --clean` parses the flag, prunes unlinked orders, and prints the summary line.

### Test criteria

- `MercadoLivreTest` "clean: true removes unlinked orders and preserves linked orders": With existing unlinked and linked order transactions, running `import_orders(user, fixture_path, clean: true)` deletes only unlinked orders, leaves linked orders intact, and inserts the new orders.
- `MercadoLivreTest` "imports individual items from pack fixture": Given a JSON fixture with distinct pack items (e.g. Nobreak R$ 1.588,90 and Cabo R$ 65,94 sharing a pack date/context), imports each as a separate transaction with its specific amount and title, creating no cross-order duplicate rows.
- `MercadoLivreTenancyTest` "clean: true does not touch other users' orders": Running `import_orders(user_a, fixture_path, clean: true)` leaves user B's order-ledger transactions completely intact.
- `Mix.Tasks.CashLens.ImportMercadoLivreTest` "accepts --clean flag": Executing the mix task with `--clean` cleans unlinked orders and outputs the count of removed orders alongside imported orders.
- `node --check assets/scrapers/mercado_livre_orders.js` exits 0 with valid JavaScript syntax.
- `mix precommit` passes with zero warnings, credo strict compliance, and full test suite passing.

## Behavior changes

- changed: Imports and parsers — The `mix cash_lens.import_mercado_livre` task imports the Mercado Livre purchase file as one transaction per order id on the user's Mercado Livre order-ledger account; re-importing creates nothing, and `--clean` removes unlinked orders before re-importing. (`lib/cash_lens/mercado_livre.ex`) (CL-93)

## Expected Results

- [ ] `node --check assets/scrapers/mercado_livre_orders.js` passes syntax check and the scraper groups pack entries by their pack/purchase URL identifier.
- [ ] On purchase detail pages, the scraper extracts each product item's own title and price instead of duplicating checkout payment rows.
- [ ] `CashLens.MercadoLivre.import_orders/3` with `clean: true` removes unlinked transactions on the user's order-ledger account before importing, preserving any linked transactions.
- [ ] `mix cash_lens.import_mercado_livre --clean` removes unlinked orders on the ledger account and prints the count of removed and imported orders.
- [ ] In tests with a pack fixture containing distinct items (including 1.588,90 and 65,94), importing with `clean: true` creates individual transactions for each item with its own amount and title.
- [ ] Cleaning unlinked orders for one user never deletes or modifies transactions belonging to another user (`MercadoLivreTenancyTest`).
- [ ] [operator] Re-run `npm --prefix assets run scrape:mercado-livre` followed by `mix cash_lens.import_mercado_livre --clean` to eliminate the 68 cross-order duplicate rows in the Mercado Livre account and restore the 2025-02 orders of R$ 1.588,90 and R$ 65,94.

## Out of Scope

- Live scraping of Mercado Livre web pages during automated CI tests.
- Deleting or modifying orders that are already linked to paying lines or refunds.
- Modifying payment matching (`CashLens.MercadoLivre.OrderMatcher`) or refund linking (`CashLens.MercadoLivre.Refunds`).
- Introducing new web UI screens or components.
