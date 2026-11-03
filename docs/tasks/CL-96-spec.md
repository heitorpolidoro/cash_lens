# CL-96 — Adapt the Mercado Livre scraper to the infinite-scroll purchases list

## Scope

Covers:
- **Infinite scroll navigation**: Replace the legacy pagination loop (which searched for and clicked a "Seguinte" button) in `assets/scrapers/mercado_livre_orders.js` with an infinite-scroll mechanism that scrolls the page until no new purchases load across consecutive scroll attempts.
- **Updated purchase link matching**: Support current Mercado Livre purchase status URLs (`https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/<id>/status?packId=<packId>&orderId=<orderId>`), supporting hyphens in `my-purchases` and extracting `orderId` and `packId` from query parameters or path segments while continuing to match legacy URL patterns.
- **Current list item DOM parsing**: Extract purchase information from `li.andes-list__item` rows where the title link's first `<p>` contains the item title and the second `<p>` contains purchase date and price (e.g. `'Comprado em 31 de out. | R$ 21'`), while explicitly ignoring "Comprar novamente" links to `produto.mercadolivre.com.br`.
- **Loud failure on empty results**: Fail with a descriptive error message and a non-zero exit code (`process.exit(1)`) if no purchases are found on the list page, preventing silent overwriting of `statements/mercado_livre_compras.json` with an empty array `[]`.
- **Automated test suite**: Unit test URL parsing, DOM row extraction, and empty-check error behavior using Node's test runner (`node --test`), wired into `mix test.js`.

Does **not** cover:
- Automated running of Playwright against live Mercado Livre servers in CI (live scraping and authentication remain an `[operator]` step).
- Changes to the Elixir order importer (`CashLens.MercadoLivre.import_orders/3` or `mix cash_lens.import_mercado_livre`).
- Changes to invoice downloading logic (CL-91) or web UI execution of the scraper (CL-92).
- Modifying payment matching (`CashLens.MercadoLivre.OrderMatcher`) or refund linking (`CashLens.MercadoLivre.Refunds`).

## Approach

### Behavior

1. **Infinite scroll loop**:
   - On `https://myaccount.mercadolivre.com.br/purchases/list`, scroll the page downward (e.g. `window.scrollTo(0, document.body.scrollHeight)`) and wait for dynamic content loading.
   - Maintain a running registry of collected purchases by unique order/pack keys.
   - If after scrolling and waiting, no new purchase items or rows are added across multiple consecutive attempts (e.g. 2–3 attempts), terminate the scroll loop. Include a safety maximum scroll limit (e.g. 200 scrolls) to prevent infinite loops.

2. **Purchase URL matching & key extraction**:
   - Support URL patterns matching `/(?:post-purchase\/)?my[-_]purchases\/(\d+)\/status/` as well as legacy `/\/purchases\/(?:pack\/)?(\d+)\/detail/`.
   - Parse `orderId` and `packId` from query parameters (`?orderId=\d+`, `?packId=\d+`) or fall back to the path ID.
   - Set `orderId = orderIdParam || packIdParam || purchaseId` and `packKey = purchaseId || packIdParam || orderId`.
   - Explicitly ignore links to `produto.mercadolivre.com.br` (such as "Comprar novamente") and other non-purchase action links.

3. **List row DOM extraction**:
   - For each purchase row in `li.andes-list__item` (or fallback card containers):
     - Extract title from the title link's first `<p>` tag, `.bf-ui-row-with-ellipsis__title`, or fallback title selectors.
     - Extract purchase date and price text from the second `<p>` tag (e.g. `'Comprado em 31 de out. | R$ 21'`) or row text matching currency and date patterns.
     - When price lacks cents or title is placeholder, the existing detail page resolution (`extractDetailPage`) will be queued to fetch exact cents and item titles.

4. **Empty result guard**:
   - If `listPurchases.length === 0` after completing the scroll phase, log an error to `console.error` explaining that no purchases were found and that selectors or session cookies may need verification.
   - Immediately terminate with `process.exit(1)` without writing to `statements/mercado_livre_compras.json`.

5. **Testability & modularity**:
   - Expose pure helper functions (or extract into a helper module `assets/scrapers/mercado_livre_parser.js`) for URL matching, link filtering, and DOM row extraction so they can be unit-tested without launching Chromium.

### Files touched

- `assets/scrapers/mercado_livre_orders.js`: Replace the "Seguinte" pagination loop with infinite scrolling; support hyphenated URLs and query parameters; extract titles and date/prices from `li.andes-list__item` `<p>` elements; reject empty results with `process.exit(1)`.
- `assets/scrapers/mercado_livre_parser.js` (or exported helpers in scraper): Helper functions for purchase URL matching, parameter parsing, and DOM card extraction.
- `assets/scrapers/mercado_livre_orders.test.mjs`: Node unit tests for URL matching, query parameter parsing, DOM row fixture extraction, and empty list rejection.
- `mix.exs`: Update `test.js` alias to run `cmd node --test "assets/**/*.test.mjs"` so scraper tests run alongside JavaScript hook tests.

### Test criteria

- `node --check assets/scrapers/mercado_livre_orders.js` exits 0 with no syntax errors.
- `node --test assets/scrapers/mercado_livre_orders.test.mjs` (and `mix test.js`) passes all tests:
  - Validates that `https://myaccount.mercadolivre.com.br/post-purchase/my-purchases/123/status?packId=456&orderId=789` is recognized as a purchase link, extracting `orderId="789"` and `packId="456"`.
  - Validates that legacy `/my_purchases/123/status` and `/purchases/pack/456/detail` links continue to match.
  - Validates that `https://produto.mercadolivre.com.br/...` ("Comprar novamente") links are ignored.
  - Validates extraction of item title from first `<p>` and date/price from second `<p>` on mock `li.andes-list__item` DOM fixtures.
  - Validates that attempting to write or finalize an empty purchase list triggers an error and non-zero exit.
- `mix precommit` passes with all checks clean.

## Behavior changes

none

## Expected Results

- [ ] `node --check assets/scrapers/mercado_livre_orders.js` passes syntax check without errors.
- [ ] `mix test.js` passes, including unit tests verifying that `post-purchase/my-purchases/<id>/status?packId=<packId>&orderId=<orderId>` matches and extracts orderId and packId while `produto.mercadolivre.com.br` links are ignored.
- [ ] The scraper's list-parsing logic extracts purchase items from `li.andes-list__item` rows using the first `<p>` for title and the second `<p>` for date and price.
- [ ] The scraper replaces the "Seguinte" pagination loop with an infinite-scroll loop that scrolls until no new purchases load across consecutive attempts.
- [ ] Between scroll attempts the scraper waits a randomized delay (not a fixed constant, roughly 2–4 s), and it only stops scrolling after several (≥ 5) consecutive attempts with no new purchases, so a slow or throttled page does not end collection early.
- [ ] When no purchases are found on the list page, the scraper throws an error and exits with a non-zero exit code without writing `[]` to `statements/mercado_livre_compras.json`.
- [ ] [operator] Run `npm --prefix assets run scrape:mercado-livre` while logged into Mercado Livre, confirming the scraper scrolls the infinite list, logs progress without exiting on empty results, and saves non-empty purchase records to `statements/mercado_livre_compras.json`.

## Out of Scope

- Running live browser scraping against Mercado Livre in automated CI.
- Changes to Elixir import logic in `CashLens.MercadoLivre`.
- Changes to invoice downloading logic (CL-91) or UI-driven scraping (CL-92).
