# Behavior registry

What Cash Lens does today, one short line per observable behavior, each with a `lib/` or `test/` reference. Read it with `node scripts/behavior.js area [name]`.

## Accounts
- Accounts are listed as cards, and create/edit open as a modal over the list. (`lib/cash_lens_web/live/account_live/index.ex`)
- An account has an `is_credit_card` flag; "cash accounts only" queries exclude credit-card accounts and order-ledger accounts (`is_order_ledger`), whose rows never count as cash, income, expenses or balance and which are not listed on `/accounts`. (`lib/cash_lens/accounts/scopes.ex`) (CL-84)
- Accounts can be linked to each other (for example a card to the account that pays it). (`test/cash_lens/account_links_test.exs`)
- An account detail page shows one account at `/accounts/:id`. (`lib/cash_lens_web/live/account_live/show.ex`)
- Manual mutations (transaction create/edit/delete, transfer linking, or balance adjustment) that leave a closed account with a non-zero balance open a confirmation modal to reactivate the account (`is_closed: false`) and rebuild its balances; dismissing leaves it closed. (`lib/cash_lens_web/components/reactivate_account_modal.ex`) (CL-121)
- Another user's account is never read or changed. (`test/cash_lens/accounts_tenancy_test.exs`)
- Closing an account requires a zero current balance, and already-closed accounts with a non-zero balance show a warning on /accounts. (`lib/cash_lens/accounts.ex`) (CL-119)
- An account has a currency (`BRL` by default; `USD`, `EUR`), and its own balance and balance rows stay in that currency. (`lib/cash_lens/accounts/account.ex`) (CL-112)
- Non-BRL accounts display their balances in their native currency (`US$`, `€`) alongside the BRL equivalent, exchange rate and quote date (or an unavailable-rate warning) on `/accounts`, `/accounts/:id` and the dashboard; the account form, update-balance modal and transaction form show the account's currency code next to their amount inputs. (`lib/cash_lens_web/components/currency_components.ex`) (CL-113)

## Transactions
- The statement is a filterable, infinite-scroll list whose filters live in the URL query string (reloading or sharing the URL keeps them); new, detail and edit open as modals over it. (`lib/cash_lens_web/live/transaction_live/index.ex`) (CL-79)
- A manual transaction is created from a signed amount input, where typed digits are read as cents (12345 shows as 123,45) and a `-` marks an expense. (`lib/cash_lens/transactions/amount_input.ex`) (CL-94)
- Every money input (account balances, balance adjustment, installments, forecast and recurring amounts, transfer pair, statement total and lines, the statement's Valor filter) uses the cents mask, shows stored amounts as `1.234,56` and is parsed as a pt-BR amount on the server; day, parcel-count and interest-rate fields are not money inputs. (`assets/js/money_mask.js`) (CL-114)
- The transaction amount filter compares absolute amounts: the masked `/transactions` Valor `1.234,56` matches exactly 1234.56, a `Decimal` matches its absolute value whatever its sign, and a bare integer (`350`, from the reimbursement search, API or assistant) still matches 350.00–350.99. (`lib/cash_lens/transactions.ex`) (CL-114)
- Changing a transaction's category inline saves immediately. (`lib/cash_lens_web/live/transaction_live/quick_category_component.ex`)
- An uncategorized transaction gets a category suggestion from how identical descriptions were categorized before. (`lib/cash_lens/transactions/category_suggester.ex`)
- Auto-categorization rules classify transactions by their normalized description using case-insensitive literal keywords with optional `^` (starts-with), `$` (ends-with), and `^…$` (exact) anchors. (`lib/cash_lens/transactions/auto_categorizer.ex`) (CL-117)
- Bulk ignore patterns exclude matching transactions from the data. (`lib/cash_lens/transactions/bulk_ignore_pattern.ex`)
- Summaries of income and expenses leave transfers out. (`test/cash_lens/transactions_test.exs`)
- An imported statement-file row with the same account, date and amount as a stored transaction is parked as pending for the user to decide; Mercado Livre order imports are never parked. (`lib/cash_lens/transactions/pending_import_row.ex`) (CL-84)
- `Transactions.resolve_pending_row/3` accepts only `:replace` and `:keep_separate`; `:replace` on a row whose fingerprint is already stored just removes the row. (`lib/cash_lens/transactions.ex`) (CL-104)
- Another user's transaction is never read or changed; writes return `{:error, :not_found}`. (`test/cash_lens/transactions_tenancy_test.exs`)
- The dashboard page lists a limited number of recent transactions within a query budget. (`test/cash_lens_web/controllers/dashboard_query_budget_test.exs`)
- A transaction's detail screen lists the items it paid for (description, signed amount, optional category), lets the user add, edit and remove them, and shows the amount still to itemise: the transaction amount minus the items. (`lib/cash_lens_web/live/transaction_live/items_component.ex`) (CL-90)
- Transaction items are informational: they change no balance, monthly summary, category total or forecast, and are deleted with their transaction. (`lib/cash_lens/transactions/items.ex`) (CL-90)
- Another user's transaction items are never read or changed; writes return `{:error, :not_found}`. (`test/cash_lens/transaction_items_tenancy_test.exs`) (CL-90)
- A Mercado Livre order can be linked by hand to the card charge or Pix line that paid it, alone or with other orders whose amounts sum exactly to that line, and unlinked; a link changes no total, and only the month screen's Despesas category rows reflect it (the line is opened into its orders' categories). (`lib/cash_lens/mercado_livre/order_links.ex`) (CL-87, CL-89)
- `mix cash_lens.link_mercado_livre` links each unlinked order to its only Mercado Livre/Mercado Pago line of the same amount within 5 days, skips ambiguous ones, and links nothing new on a re-run. (`lib/cash_lens/mercado_livre/order_matcher.ex`) (CL-87)
- The detail modal of a Mercado Livre paying line lists its linked orders and nearby unlinked ones, links a selection whose amounts sum to the line's remainder, and unlinks an order. (`lib/cash_lens_web/live/transaction_live/mercado_livre_link_component.ex`) (CL-88)
- A credit whose description starts with "Pix-Envio devolvido - MERCADO PAGO" is suggested against Mercado Livre orders of the same absolute amount; any credit can be linked to an order by hand and unlinked, and a rejected suggestion is not offered again. (`lib/cash_lens/mercado_livre/refunds.ex`) (CL-86)
- A refund linked to an order takes the order's category and follows later changes to it, and the refunds linked to one order never exceed its amount. (`lib/cash_lens/mercado_livre/refunds.ex`) (CL-86)

## Categories
- Categories form a tree and are managed from a list with create/edit modals. (`lib/cash_lens_web/live/category_live/index.ex`)
- A category detail page is served at `/categories/:id`. (`lib/cash_lens_web/live/category_live/show.ex`)
- Categories are looked up by slug, for example `transfer` and `rendimento`. (`lib/cash_lens/categories.ex`)
- Another user's category is never read or changed. (`test/cash_lens/categories_tenancy_test.exs`)

## Imports and parsers
- Statement format is detected from the file content, which also yields the parser and the owning account. (`lib/cash_lens/parsers/format_detector.ex`)
- The ingestor dispatches a file to the CSV, OFX, PDF, Mercado Pago PDF, Tauste PDF or Ourocard TXT parser. (`lib/cash_lens/parsers/ingestor.ex`) (CL-105)
- A Tauste Pay fatura PDF is detected and parsed as `tauste_cartao_pdf`: printed full-year dates, `+` charges and `-` credits, `N/M` parcels normalised to `PARC N/M`, statement total read from "Total desta Fatura". (`lib/cash_lens/parsers/tauste_pdf_parser.ex`) (CL-105)
- A `.account` marker file declares which account a folder belongs to. (`lib/cash_lens/parsers/account_file.ex`)
- A directory import routes each folder to the account in its `.account` file. (`lib/cash_lens/parsers/directory_importer.ex`)
- Files already ingested are remembered so they are not imported twice. (`lib/cash_lens/imports.ex`)
- Every executed statement-file import writes a history row, even when it imports zero transactions; the Mercado Livre order import writes none. (`lib/cash_lens/imports/import_run.ex`) (CL-84)
- The import screen uploads files and reviews pending duplicate rows in pt-BR, each resolved with "É a mesma" (the imported row replaces the stored one, so re-importing does not flag it again) or "É outra" (inserted as its own transaction); its warning banner shows the user's total pending rows from the database and stays until the last one is resolved. (`lib/cash_lens_web/live/import_live/index.ex`) (CL-102, CL-104)
- The sidebar's "Central de Importação" entry shows a badge with the user's pending duplicate-row count on every app-layout screen, hidden when there are none. (`lib/cash_lens_web/components/layouts/app.html.heex`) (CL-102)
- Closed importable accounts remain selectable during statement import, and confirming an import targeting a closed account prompts to reactivate it before running the import. (`lib/cash_lens_web/live/import_live/index.ex`) (CL-122)
- The `mix cash_lens.import` task imports from the command line. (`test/mix/tasks/cash_lens_import_test.exs`)
- The `mix cash_lens.import_mercado_livre` task imports the Mercado Livre purchase file as one transaction per order id on the user's Mercado Livre order-ledger account; re-importing creates nothing, and `--clean` removes unlinked orders before re-importing. (`lib/cash_lens/mercado_livre.ex`) (CL-93)
- The Mercado Livre scraper waits automatically for the first purchase row on `my_purchases/list` (warning in the terminal if login is needed and failing non-zero on timeout instead of prompting for ENTER), stops at a cutoff date (`SINCE=YYYY-MM-DD`, else 1 January of `MIN_YEAR`, default 2025), never repricing older orders, writes every readable date with its year (repriced items take their list date), and merges its batch into the existing purchase file, keeping orders older than the cutoff. (`assets/scrapers/mercado_livre_orders.js`) (CL-103)
- The `mix cash_lens.import_mercado_livre` task imports the Mercado Livre purchase file as one transaction per order id on the user's Mercado Livre order-ledger account; re-importing creates nothing. (`lib/cash_lens/mercado_livre.ex`) (CL-84)
- The import screen can also run the Mercado Livre scraper as an external process, stream its progress, show when the scraper waits for the login in its browser window, and import the resulting order file for the logged-in user, at most one run at a time per user. (`lib/cash_lens/mercado_livre/runner.ex`) (CL-92)
- The Mercado Livre card's scraper log on `/imports` scrolls to its last line when it appears and with every new line while the user is at its end; once the user scrolls up it keeps their position and offers an "Ir para a última linha" button that resumes following. (`assets/js/stick_to_bottom.js`) (CL-123)
- Imports are stored per user. (`test/cash_lens/parsers/import_per_user_test.exs`)
- The Mercado Livre scraper saves each purchase's invoice (PDF or XML) as `statements/mercado_livre_notas/<orderId>.<ext>` and does not download one whose file already exists. (`assets/scrapers/mercado_livre_invoices.js`) (CL-91)

## Credit-card statements
- An imported statement (fatura) is created for an account and cycle, or the existing one for that cycle is updated; a hand-typed one is never merged into an existing cycle. (`lib/cash_lens/credit_cards.ex`)
- "Nova fatura" refuses a card and cycle that already has a statement, names it with a link to open it, and changes nothing. (`lib/cash_lens_web/live/credit_card_statement_live/index.ex`)
- On import, a statement is auto-linked to its exact-amount payment. (`lib/cash_lens/credit_cards/matcher.ex`)
- A statement can be absorbed by another statement, by hand or automatically, and the absorption can be undone. (`lib/cash_lens/credit_cards.ex`)
- The statements screen lists statements per card with their lifecycle. (`lib/cash_lens_web/live/credit_card_statement_live/index.ex`)
- A statement without a total shows the negated sum of its lines as its amount (positive = owed, negative = credit), the same convention as a typed or imported total. (`lib/cash_lens/credit_cards.ex`) (CL-99)
- The "Aguardando fatura" label of an awaiting cycle opens a prefilled new-statement modal with card, competencia, due date and negated balance. (`lib/cash_lens_web/live/credit_card_statement_live/index.ex`) (CL-100)
- `/credit_card_links` redirects to the statements screen. (`lib/cash_lens_web/controllers/redirect_controller.ex`)
- `mix cash_lens.backfill_statements` creates statements from already-imported files. (`lib/mix/tasks/cash_lens.backfill_statements.ex`)
- Another user's statement is never read or changed. (`test/cash_lens/credit_cards_tenancy_test.exs`)

## Installments
- Installment markers such as "PARC X/Y" are detected in transaction descriptions. (`lib/cash_lens/transactions/installment_detector.ex`)
- An installment group tracks a multi-month commitment with its calculated progress and final date. (`lib/cash_lens/installments.ex`)
- Unlinked transactions matching a group's description pattern are associated with the group. (`test/cash_lens/installments_apply_test.exs`)
- A transaction imported from a credit-card statement is never deleted by installment detection; its parcel date stays within that statement's cycle, never after its due date. (`lib/cash_lens/installments.ex`)
- Credits carrying an installment marker (positive amounts, e.g. "DESC AUTOMATICO … -PARC") are not grouped as installment plans. (`lib/cash_lens/installments.ex`)
- The installments screen shows commitments and the monthly burden projection. (`lib/cash_lens_web/live/installment_live/index.ex`)
- Another user's installment group is never read or changed. (`test/cash_lens/installments_tenancy_test.exs`)

## Transfers
- Transactions in the `transfer` category with opposite amounts on different accounts are matched into a pair by a shared transfer key. (`lib/cash_lens/transactions/transfer_matcher.ex`)
- A transfer rule creates the mirrored transaction in its destination account; its `description_patterns` match normalized transaction descriptions using the same case-insensitive literal and `^`/`$` anchor syntax as category keywords. (`lib/cash_lens/transactions/transfer_rule_applier.ex`) (CL-117)
- Transfer pairs can be linked and unlinked by hand from a transaction. (`lib/cash_lens_web/live/transaction_live/transfer_link_component.ex`)
- The transfers screen lists suggested, unmatched and linked pairs. (`lib/cash_lens_web/live/transfer_live/index.ex`)
- `/admin/transfer_rules` redirects to the transfer-rules tab of the Automation Center. (`lib/cash_lens_web/controllers/redirect_controller.ex`)

## Reimbursements
- Reimbursement pairs are suggested for expenses and credits of the same absolute amount within 15 days. (`lib/cash_lens/transactions.ex`)
- An expense and a credit, or a group of them, can be linked under one reimbursement key. (`lib/cash_lens_web/live/transaction_live/reimbursement_link_component.ex`)
- A rejected pair is stored so it is not suggested again. (`lib/cash_lens/transactions/rejected_reimbursement_pair.ex`)
- The reimbursements screen lists pending, suggested and linked reimbursements. (`lib/cash_lens_web/live/reimbursement_live/index.ex`)

## Recurring items and forecast
- Recurring items (registered monthly accounts) are derived from transaction history and can be created by hand. (`lib/cash_lens/forecast.ex`)
- Recurring item detection sums each complete month's unlinked cash-account transactions in the category, taking the median monthly sum and the typical dominant-spend day. (`lib/cash_lens/forecast.ex`) (CL-118)
- Recurring items are re-synced in the background after imports. (`lib/cash_lens/workers/sync_recurring_worker.ex`)
- The recurring items screen lists items with create/edit modals. (`lib/cash_lens_web/live/recurring_item_live/index.ex`)
- The forecast projects non-credit-card cash flow forward from today, with a daily balance curve, starting from the BRL-converted balance of the accounts. (`lib/cash_lens/forecast.ex`) (CL-112)
- The forecast screen shows the projection, upcoming bills and the lowest balance point. (`lib/cash_lens_web/live/forecast_live/index.ex`)
- A flash message tells the user when a recurring sync has run. (`lib/cash_lens_web/live/hooks/recurring_sync_flash.ex`)
- Another user's recurring items are never read or changed. (`test/cash_lens/forecast_tenancy_test.exs`)

## Balances and accounting
- A balance row is kept per account and month, each chained from the previous month. (`lib/cash_lens/accounting.ex`)
- All of an account's balances can be rebuilt from scratch. (`lib/cash_lens/accounting.ex`)
- Balance recalculation runs as a background job for one user. (`lib/cash_lens/workers/recalculate_balance_worker.ex`)
- A balance gap against the bank is booked as `rendimento` income or as a `correcao` of the opening balance. (`lib/cash_lens/accounting/balance_adjuster.ex`)
- The balances screen lists the balance history, with its year, month and account filters kept in the URL query string (reloading or sharing the URL keeps them). (`lib/cash_lens_web/live/balance_live/index.ex`) (CL-80)
- The month screen at `/months/:year/:month` shows one month's panel. (`lib/cash_lens_web/live/month_live/show.ex`)
- The month screen's Despesas show card-bill payments opened into their purchase categories (counted in the month of the payment), with the part the purchases do not explain in a "Cartão de Crédito (não detalhado)" row; a Pix line or card charge with linked Mercado Livre orders is opened again into its orders' categories, with what they do not explain in a "Mercado Livre (não detalhado)" row. (`lib/cash_lens/transactions.ex`) (CL-89)
- In the month screen's comparison, a category row with an amount expands, in both panels at once, into each compared month's transactions behind it, and changing the compared months collapses every row. (`lib/cash_lens_web/live/month_live/show.ex`) (CL-95)
- Closing an account only hides it from active lists; dashboard totals, forecast starting balance, account totals, balance rebuilds, and balance healing include closed non-card, non-order-ledger accounts identically to open ones. (`test/cash_lens/closed_account_neutrality_test.exs`) (CL-120)
- Every balance total (total balance, dashboard "Saldo Atual" and history, balances-screen totals, accounts-screen section totals, month-screen opening/final balance, forecast starting balance) converts non-BRL accounts to BRL at the latest stored rate, and leaves out a currency with no stored rate. (`lib/cash_lens/exchange_rates.ex`) (CL-112)
- The latest exchange rate per currency is fetched from Frankfurter at boot, daily and when a non-BRL account is saved, and a failed fetch keeps the last known rate. (`lib/cash_lens/workers/refresh_exchange_rates_worker.ex`) (CL-112)
- Balance rows on `/balances` and transactions on `/transactions` format amounts in their account's currency, and BRL-converted totals indicate when foreign-currency conversion is included (or that a currency without a rate is left out); BRL-only users see no such note. (`lib/cash_lens_web/formatters.ex`) (CL-113)

## Automation Center
- The Automation Center at `/automation` has a transfers tab (default) and an exclusions tab, chosen by the `tab` query param. (`lib/cash_lens_web/live/automation_live/index.ex`)
- `/admin/exclusion_rules` and `/admin/transfer_rules` redirect to their tab of the Automation Center. (`lib/cash_lens_web/controllers/redirect_controller.ex`)

## Auth, users and ownership
- A new user is created disabled and sees no data until the operator enables it. (`lib/cash_lens/users/user.ex`)
- A visitor must be logged in and enabled to reach the app; the user is re-read on every request. (`lib/cash_lens_web/user_auth.ex`)
- Logging out rotates the session nonce. (`lib/cash_lens_web/user_auth.ex`)
- Registration, login, confirmation and password reset use single-use emailed tokens stored as SHA-256 hashes. (`lib/cash_lens/users/user_token.ex`)
- A disabled user is sent to the pending page. (`lib/cash_lens_web/controllers/user_pending_controller.ex`)
- The credential endpoints are rate limited per client IP, and login also per email, answering `429` with `retry-after`. (`lib/cash_lens_web/plugs/rate_limit.ex`)
- Login attempts are recorded in an audit table. (`lib/cash_lens/audit.ex`)
- Every domain table is owned by a user and queries are filtered through `Ownership.scope/2`. (`lib/cash_lens/ownership.ex`)
- The runtime repo connects as an unprivileged role so PostgreSQL row-level security applies. (`lib/cash_lens/repo.ex`)
- RLS isolates each user's rows. (`test/cash_lens/rls_test.exs`)
- The dashboard and the transactions, month, forecast, statements and reimbursements screens run each data-loading callback in a single RLS-bound transaction. (`lib/cash_lens/repo.ex`) (CL-107)
- In local development, `CASH_LENS_DEV_LOGIN_AS` signs a visitor in as that user. (`lib/cash_lens_web/plugs/dev_login_as.ex`)

## Settings and privacy
- A user can download an export of all their rows as JSON. (`lib/cash_lens/privacy.ex`)
- A user can delete their account and all their data. (`lib/cash_lens_web/controllers/user_account_controller.ex`)
- Export leaves out password hash, session nonce and token values. (`lib/cash_lens/privacy.ex`)
- A public privacy page is served at `/privacy`. (`lib/cash_lens_web/controllers/privacy_controller.ex`)
- UI preferences, such as the last import folder, persist in a JSON file. (`lib/cash_lens/settings.ex`)
- Responses carry a nonce-based Content-Security-Policy and other security headers. (`lib/cash_lens_web/plugs/security_headers.ex`)
- The admin database browser lists tables and rows at `/admin/db`. (`lib/cash_lens_web/live/admin_database_live.ex`)

## Financial assistant
- `mix cash_lens.assistant.ask` asks the read-only financial assistant a question from the command line and prints its answer. (`test/mix/tasks/cash_lens_assistant_ask_test.exs`)
- Without `ANTHROPIC_API_KEY` the assistant is disabled: nothing is sent to Anthropic and nothing is saved. (`test/cash_lens/assistant/ask_test.exs`)
- A failed question returns a typed error and never crashes; only unexpected failures are reported to Sentry. (`test/cash_lens/assistant/end_to_end_test.exs`)
- Every logged-in screen shows a floating button that opens a side chat panel with the financial assistant, whose conversation survives navigation and reloads. (`lib/cash_lens_web/live/assistant_panel_live.ex`) (CL-72)
- Assistant API failures appear in the panel as fixed Portuguese messages per error type, with a retry button for transient ones. (`lib/cash_lens_web/live/assistant_panel_live.ex`) (CL-72)
- A message sent from `/`, `/months/:year/:month`, `/forecast`, `/transactions`, `/categories/:id`, `/accounts/:id`, `/recurring_items`, `/installments`, `/statements` or `/balances` carries a text summary of that screen (at most 60 lines and 4000 bytes) built from the screen's own data for the logged-in user; other routes, and a category, account, recurring-item or statement id the screen would turn away, send only the screen name and path. (`lib/cash_lens/assistant/screen_context.ex`) (CL-80)
- Assistant replies in the chat panel render as sanitized Markdown (headings, bold, lists, tables, code, links opening in a new tab, no images or scripts); user messages stay plain text. (`lib/cash_lens_web/assistant_markdown.ex`) (CL-83)

## JSON API and health
- `/api` serves accounts, categories, transactions (no create), balances (read-only) and installment groups (no create). (`lib/cash_lens_web/router.ex`)
- API requests require an enabled signed-in user and are scoped to that user's data. (`test/cash_lens_web/controllers/api/transaction_controller_tenancy_test.exs`)
- `/health` answers `200` when the database responds and `503` otherwise, with no login. (`lib/cash_lens_web/controllers/health_controller.ex`)
