VERDICT: NEEDS_OPERATOR

## Expected Results Checked
- [x] Clicking `#ml-start-button` on `/imports` starts the scraper as an external process and then runs `CashLens.MercadoLivre.import_orders/3` for the current user (`ImportLiveMercadoLivreTest` "starts scraper and imports orders"). — verified via ExUnit: test passed cleanly in CashLensWeb.ImportLiveMercadoLivreTest.
- [x] While the run is active, scraper output lines appear in `#ml-progress-log` as they are emitted (`ImportLiveMercadoLivreTest` "streams progress lines while active"). — verified via ExUnit: test passed cleanly in CashLensWeb.ImportLiveMercadoLivreTest.
- [x] When the scraper prompts for login, `#ml-confirm-login` appears on `/imports` and the scraper continues only after it is clicked (`ImportLiveMercadoLivreTest` "waits for login confirmation from the screen"). — verified via ExUnit: test passed cleanly in CashLensWeb.ImportLiveMercadoLivreTest.
- [x] When a run finishes with exit status 0, `#ml-result` displays the imported, already-present (`já existiam`) and skipped (`ignorados`) counts (`ImportLiveMercadoLivreTest` "shows imported, existing and skipped counts"). — verified via ExUnit: test passed cleanly in CashLensWeb.ImportLiveMercadoLivreTest.
- [x] Triggering `"ml_start"` while a run is already active for the same user is refused with a message and starts no second process (`ImportLiveMercadoLivreTest` "refuses a second concurrent start for the same user"). — verified via ExUnit: test passed cleanly in CashLensWeb.ImportLiveMercadoLivreTest.
- [x] When the scraper exits non-zero, `#ml-error` displays the failure on `/imports` and no orders or accounts are imported (`ImportLiveMercadoLivreTest` "shows failure on non-zero exit without importing"). — verified via ExUnit: test passed cleanly in CashLensWeb.ImportLiveMercadoLivreTest.
- [x] A UI refresh run by user A imports orders only for user A and leaves user B's account and transaction counts unchanged (`ImportLiveMercadoLivreTest` "imports only for the logged-in user"). — verified via ExUnit: test passed cleanly in CashLensWeb.ImportLiveMercadoLivreTest.
- [ ] [operator] On the operator machine, clicking `#ml-start-button` on `/imports` opens the visible Chromium window, and after logging in and clicking `#ml-confirm-login` the run finishes with a non-zero imported count. — requires operator verification: interactive browser login and manual confirmation required on operator machine.

OPERATOR_STEPS:
- On the machine running the server, navigate to `/imports`, click `#ml-start-button` in the "Pedidos do Mercado Livre" card, complete authentication in the opened Chromium window, click `#ml-confirm-login` when prompted, and verify that the run completes with a non-zero count of imported orders.

PREVIEW_PATH: /imports

## Registry lines checked
- [x] Statement format is detected from the file content, which also yields the parser and the owning account. (`lib/cash_lens/parsers/format_detector.ex`)
- [x] The ingestor dispatches a file to the CSV, OFX, PDF, Mercado Pago PDF or Ourocard TXT parser. (`lib/cash_lens/parsers/ingestor.ex`)
- [x] A `.account` marker file declares which account a folder belongs to. (`lib/cash_lens/parsers/account_file.ex`)
- [x] A directory import routes each folder to the account in its `.account` file. (`lib/cash_lens/parsers/directory_importer.ex`)
- [x] Files already ingested are remembered so they are not imported twice. (`lib/cash_lens/imports.ex`)
- [x] Every executed statement-file import writes a history row, even when it imports zero transactions; the Mercado Livre order import writes none. (`lib/cash_lens/imports/import_run.ex`) (CL-84)
- [x] The import screen uploads files and reviews pending duplicate rows. (`lib/cash_lens_web/live/import_live/index.ex`)
- [x] The `mix cash_lens.import` task imports from the command line. (`test/mix/tasks/cash_lens_import_test.exs`)
- [x] The `mix cash_lens.import_mercado_livre` task imports the Mercado Livre purchase file as one transaction per order id on the user's Mercado Livre order-ledger account; re-importing creates nothing. (`lib/cash_lens/mercado_livre.ex`) (CL-84)
- [x] The import screen can also run the Mercado Livre scraper as an external process, stream its progress and login confirmation, and import the resulting order file for the logged-in user, at most one run at a time per user. (`lib/cash_lens/mercado_livre/runner.ex`) (CL-92)
- [x] Imports are stored per user. (`test/cash_lens/parsers/import_per_user_test.exs`)

## Blocking Findings
None.

## Suggestions
- `test/cash_lens/forecast_test.exs:1770` exhibits an end-of-month date edge case when run on the 31st of a month (`Date.add(today, 5)` advances to the next month while `clamp_day` checks the current month, marking the recurring item overdue). Consider adjusting the test setup to pin a fixed reference date or avoid month-boundary rollover.
