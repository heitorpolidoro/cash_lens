# CL-84 — Import Mercado Livre orders as individual transactions

Part 1 of CL-82. Mock: [`CL-84-mock.html`](CL-84-mock.html).

## Scope

Covers:

- A repeatable, idempotent import of the scraper output
  (`statements/mercado_livre_compras.json`) that creates one transaction per order on a dedicated
  Mercado Livre account of an explicitly pinned user, run as
  `mix cash_lens.import_mercado_livre [--user <email>] [--reference-date YYYY-MM-DD] [<path>]`
  (path defaults to `statements/mercado_livre_compras.json`).
- A new account kind, the **order ledger** (`accounts.is_order_ledger`, default `false`): an
  account holding per-order records of money that already moved on another account (the card
  charge or the Pix). Its rows never count as cash, income, expenses or balance anywhere.
- **Deleting both loose Mercado Livre scripts**, `scripts/match_mercado_livre.exs` (the
  interactive matcher) and `scripts/extract_mercado_livre.js` (the scraper, which today also
  re-reads the file to merge into it).
- **A write-only replacement scraper**, `assets/scrapers/mercado_livre_orders.js`, run as
  `npm --prefix assets run scrape:mercado-livre`. Every one of the 622 entries in today's file has
  `priceStr: "0,00"` and the placeholder title `"Produto Mercado Livre"`, because the list-page
  selectors no longer match; without a working producer the file the operator named imports
  nothing, and CL-85/CL-86 (blocked on this task) have no amounts to link by. The replacement
  writes the file and never reads it, so the new import is the only code that loads it.

Does **not** cover:

- Linking orders to the card charge / Pix that paid them, or to refunds (CL-85, CL-86).
- Categorizing orders, transfer-matching them, the possible-duplicate stage, an `/imports` upload
  path, an import-history row, and any accounts-page section for ledger accounts.
- Updating an already-imported order whose amount/date changed in a later scrape (it is counted
  as already present).
- The old scraper's single-order detail-page mode and its incremental merge into the existing
  file; a scraper behavior beyond what "Replacing the scraper" below states.

## Approach

**Replacing the scraper.** `assets/scrapers/mercado_livre_orders.js` is a new file built from the
old scraper's session handling, list-page walk and detail-page extraction, and
`assets/package.json` gains the `scrape:mercado-livre` script that runs it. It keeps the visible
browser, the saved-session cookies (`statements/mercado_livre_session.json`) and the ENTER prompt
after login, then always walks the list (no current-page/all-pages question; the list is an infinite scroll, so it scrolls the last `li[id^="list-row-"]` card into view until a scroll adds no new cards), stopping at the first order dated before `SINCE=YYYY-MM-DD` (else before 1 January of `MIN_YEAR`, default 2025); the year of a year-less date is deduced from the list order (newest first). The file then holds only that run's batch; the database is the full history. After the
walk it opens the `url` of every entry whose `priceStr` is `"0,00"` or whose title is the
placeholder and reads it with the detail-page extraction. The detail page's entries replace the
list entry and use its `orderId` as key: one payment keeps `orderId`, N payments become
`orderId`, `orderId-p2` … `orderId-pN`. An entry whose detail page shows no price stays at
`"0,00"`. It prints progress per entry and a final count of entries repriced and left at zero,
then **overwrites** `statements/mercado_livre_compras.json` with the full scrape in one write at
the end. It never opens that file for reading: there is no merge, because dedup lives in the
database (the unique `external_id` below). A later scrape that lacks an already-imported order
removes nothing, since the import never deletes. A run that crashes before the write leaves the
previous file untouched. Selectors cannot be checked against the live site by an agent, so the
real run is an `[operator]` result. The developer's own check is `node --check`.

**Reading the file.** The file is a JSON array of `{orderId, title, priceStr, dateStr, url}`.
Each entry becomes an order with:
- *key* — `orderId` verbatim, including the split-payment suffix (`<id>-p2`, `-p3`); distinct
  suffixed ids are distinct orders, a repeated id is one order;
- *amount* — `priceStr` in Brazilian format (`1.588,90`) negated, since every order is a purchase;
- *date* — `dateStr` in Portuguese (`"12 de dezembro de 2025"`, `"7 de junho"`, `"24 de fev."`).
  A date without a year takes the year of the *reference date*; if that day/month falls after
  the reference date's day/month, the previous year. The reference date is `--reference-date`,
  defaulting to the file's modification date. (580 of the 622 entries carry no year.)
- *description* — `"<title> (#<orderId>)"`, so two same-day, same-amount orders never share a
  fingerprint.
An entry whose amount parses to zero or whose date does not parse is **skipped** and counted, not
imported. A file that is not a JSON array of objects fails the task with a non-zero exit and
creates nothing.

**Writing.** `--user` follows `mix cash_lens.import`: the task pins the user with
`CashLens.Ownership.operator_user!/1`, so `--user` may be omitted only when exactly one user
exists, and the task raises otherwise. For that user, the import finds the account with
`is_order_ledger: true` and bank `"Mercado Livre"`, or creates it (`name`/`bank`
`"Mercado Livre"`, `accepts_import: false`, `balance: 0`). Each order not already stored is
inserted on it with `source: "file"` and `external_id` = the order key; the new partial unique
index on `(account_id, external_id)` is the dedup guarantee, so a re-run, or a concurrent one,
inserts nothing twice. Inserts go straight through the transaction changeset, not the `Ingestor`
pipeline, so there is no auto-categorization, no transfer matching and **no possible-duplicate
parking**: two orders with the same date and amount are both inserted, because their order ids
differ. All reads go through `Ownership.scope/2`. The task prints one summary line: imported,
already present, skipped.

**Keeping the ledger out of cash.** Every place that today reads "not a credit card" as "cash"
also excludes order-ledger accounts, and the balance engine never creates a `Balance` row for one
(so every `Balance` aggregate, including the month screen's opening/closing cash, is untouched by
construction). `get_filtered_summary/2` counts ledger rows in neither `:cash` nor `:cards`.
Excluding ledger accounts from `list_bank_accounts/2` also hides them from `/accounts`, its only
caller. The `/transactions` list still shows the orders and offers the account in its filter,
because it lists every account (see mock).

### Files touched

- `priv/repo/migrations/<ts>_add_order_ledger.exs` — `accounts.is_order_ledger` boolean not null
  default false; `transactions.external_id` string null; partial unique index
  `(account_id, external_id) WHERE external_id IS NOT NULL`. Existing tables, so RLS policies are
  unchanged; reviewed against `docs/migration-checklist.md`.
- `lib/cash_lens/accounts/account.ex` — field `is_order_ledger` (cast; not on the form).
- `lib/cash_lens/transactions/transaction.ex` — field `external_id` (cast) and its unique constraint.
- `lib/cash_lens/mercado_livre.ex` (new) — `import_orders(user, path, opts)`: account
  find-or-create, inserts, returns `%{imported, existing, skipped}`.
- `lib/cash_lens/mercado_livre/order_file.ex` (new) — pure parse of the file into orders /
  skipped entries (date, amount, key rules above).
- `lib/mix/tasks/cash_lens.import_mercado_livre.ex` (new) — arg parsing, user pinning, summary line.
- `lib/cash_lens/accounts/scopes.ex` — `cash_account_binding/2` also requires
  `is_order_ledger == false`; moduledoc updated, including the paragraph saying
  `list_bank_accounts` "stays as it is".
- `lib/cash_lens/accounts.ex` — `list_bank_accounts/2` and the link-candidate query (line ~304)
  exclude ledger accounts.
- `lib/cash_lens/accounting.ex` (and the recalculation worker path if it enumerates accounts) —
  no `Balance` rows for ledger accounts.
- `lib/cash_lens/transactions.ex` — `get_filtered_summary/2` drops ledger rows.
- `lib/cash_lens/forecast.ex` (~979), `lib/cash_lens_web/dashboard_summary.ex` (~60),
  `lib/cash_lens_web/live/month_live/month_data.ex` (~214), `lib/cash_lens/credit_cards.ex`
  (~1018), `lib/cash_lens/credit_cards/matcher.ex` (~50) — the same exclusion where each treats
  non-card accounts as cash or as bill-payment candidates. The developer greps `is_credit_card`
  in `lib/` and handles every remaining cash-meaning site the same way.
- `assets/scrapers/mercado_livre_orders.js` (new) — the write-only scraper above.
- `assets/package.json` — `"scripts": {"scrape:mercado-livre": "node scrapers/mercado_livre_orders.js"}`.
- `scripts/extract_mercado_livre.js` — deleted.
- `scripts/match_mercado_livre.exs` — deleted.
- `AGENTS.md` — the new task under "Mix aliases", the ledger account under Domain Concepts, and
  the two-step refresh: `npm --prefix assets run scrape:mercado-livre`, then
  `mix cash_lens.import_mercado_livre`.
- `docs/behavior.md` — the lines under Behavior changes.
- Tests: `test/cash_lens/mercado_livre_test.exs`,
  `test/cash_lens/mercado_livre/order_file_test.exs`,
  `test/mix/tasks/cash_lens_import_mercado_livre_test.exs`,
  `test/cash_lens/order_ledger_exclusion_test.exs`.

### Test criteria

- `OrderFileTest`: Brazilian amounts, dates with and without year around the reference date
  (incl. abbreviated months and a December order with a January reference date), `-pN` keys,
  zero/unparseable entries reported as skipped.
- `MercadoLivreTest`: "imports one transaction per order" (count, account flags, date, amount,
  description, `external_id`); "re-import creates nothing" (count unchanged, result
  `imported: 0`); "split-payment ids" (a file listing `X`, `X-p2` and `X` again yields exactly
  two transactions); "same date and amount" (two orders with equal date and amount both become
  transactions and nothing is parked as pending); "two users" (user B's account and transaction
  counts unchanged).
- `OrderLedgerExclusionTest`: with orders imported, `get_monthly_summary`,
  `get_historical_summary`, `get_filtered_summary` cash/cards totals, the dashboard summary's
  current balance, the month screen's opening/closing cash, forecast cash accounts and
  bill-payment candidates equal their pre-import values; no `Balance` row exists for the ledger
  account after a full recalculation.
- The mix task test runs the task on a fixture and asserts the summary line and the exit on a
  malformed file. `node --check assets/scrapers/mercado_livre_orders.js` exits 0, and the file
  contains no `readFileSync`, `readFile` or `createReadStream`. `mix precommit`
  passes, including `user_scoping_audit_test.exs`.

## Behavior changes

- changed: Accounts — An account has an `is_credit_card` flag; "cash accounts only" queries exclude credit-card accounts and order-ledger accounts (`is_order_ledger`), whose rows never count as cash, income, expenses or balance and which are not listed on `/accounts`. (`lib/cash_lens/accounts/scopes.ex`) (CL-84)
- changed: Transactions — An imported statement-file row with the same account, date and amount as a stored transaction is parked as pending for the user to decide; Mercado Livre order imports are never parked. (`lib/cash_lens/transactions/pending_import_row.ex`) (CL-84)
- added: Imports and parsers — The `mix cash_lens.import_mercado_livre` task imports the Mercado Livre purchase file as one transaction per order id on the user's Mercado Livre order-ledger account; re-importing creates nothing. (`lib/cash_lens/mercado_livre.ex`) (CL-84)
- changed: Imports and parsers — Every executed statement-file import writes a history row, even when it imports zero transactions; the Mercado Livre order import writes none. (`lib/cash_lens/imports/import_run.ex`) (CL-84)

## Expected Results

- [ ] Importing a fixture creates one transaction per distinct non-zero order id on a `Mercado Livre` account with `is_order_ledger: true`, carrying the file's date, the negated amount and description `<title> (#<orderId>)` (`MercadoLivreTest` "imports one transaction per order").
- [ ] Entries with amount `0,00` or an unparseable date create no transaction and are counted as skipped in the mix task's summary line (`OrderFileTest`, mix task test).
- [ ] Running the same import twice leaves the transaction count unchanged and reports `0` imported (`MercadoLivreTest` "re-import creates nothing").
- [ ] A file listing `X`, `X-p2` and `X` again yields exactly two transactions (`MercadoLivreTest` "split-payment ids").
- [ ] With orders imported, every cash aggregate named in the test criteria returns its pre-import value and the ledger account has no `Balance` row (`OrderLedgerExclusionTest`).
- [ ] An import pinned to user A leaves user B's account and transaction counts unchanged (`MercadoLivreTest` "two users").
- [ ] `ls scripts | grep mercado_livre` prints nothing, and `grep -En "readFileSync|readFile|createReadStream" assets/scrapers/mercado_livre_orders.js` finds no match, so the new import is the only code that loads `mercado_livre_compras.json`.
- [ ] [operator] After `npm --prefix assets run scrape:mercado-livre` completes against the live site, `mix cash_lens.import_mercado_livre` on `statements/mercado_livre_compras.json` reports a non-zero imported count and the dashboard's "Saldo Atual" is unchanged.

## Operator Results Coverage

`operator_expected_results` holds seven operator-authored results. All seven are kept, refined
for verifiability; none is dropped or changed in meaning.

| Operator result | Spec section | Returned result |
|---|---|---|
| Importing `statements/mercado_livre_compras.json` creates one transaction per order on a dedicated account, with date, amount and description from the file | Scope (replacement scraper), Approach "Replacing the scraper", "Reading the file" | 1, 2 (fixture); 8 (the real file, after a fresh scrape) |
| The account is excluded from cash balances and cash-only queries/reports; importing changes no cash balance | Approach "Keeping the ledger out of cash" | 5, 8 |
| A second run creates zero new transactions, verified by a test | Approach "Writing" | 3 |
| Dedup by order id including split-payment ids, verified by a test | Approach "Reading the file" (key) | 4 |
| Explicitly pinned user; two-user test, other user has no new rows | Approach "Writing" | 6 |
| The two loose scripts are removed; the new import is the only path that loads the file | Scope, Approach "Replacing the scraper", Files touched | 7 — both `scripts/extract_mercado_livre.js` and `scripts/match_mercado_livre.exs` are deleted. The replacement scraper only writes the file and never reads it, so `CashLens.MercadoLivre.OrderFile` is the only code that loads it. |
| A named ExUnit test covering import, re-import and split-payment dedup passes | Test criteria | 1, 3, 4 |

## Out of Scope

Order-to-charge/refund linking, categorization, UI for ledger accounts on `/accounts`, import
history rows, updating previously imported orders, the old scraper's single-order mode and file
merge, and any scraper behavior beyond "Replacing the scraper".
