VERDICT: APPROVED

## Blocking Findings
None.

## Suggestions
- `assets/scrapers/mercado_livre_invoices.js:88`: every non-2xx status counts as "no invoice", as the operator asked ("resposta não-200 ou JSON de erro conta como sem nota"). A 401 or 403 from an expired session, or a transient 5xx, is therefore counted `missing` instead of `failed`. Nothing is lost, because the next run asks again. Still, an auth failure across a whole run would show as "N sem nota" rather than as a failure. Consider treating 401 and 403 as `failed`.
- `assets/scrapers/mercado_livre_invoices.test.js:182`: the test named "a control that is not a link is reported as failed" was renamed and repurposed so it keeps the name Expected Result 3 cites. It now checks that no page or modal action is called and that an HTML body is failed. That is reasonable, but the name no longer describes the flow. When the spec is next touched, re-word Expected Result 3 to match the endpoint design.
- `docs/tasks/CL-91-spec.md`: the spec still describes the label rule, following links, and "clicking buttons or modals" as out of scope. The code now fetches `/emissor/omni/api/invoices-download/sale/<id>/{pdf,xml}` directly, as the operator's feedback directed. The Expected Results still hold, but the Approach and Files-touched sections are stale.
- `assets/scrapers/mercado_livre_invoices.js:114-125`: when both `pdf` and `xml` return a valid invoice, only the PDF is saved. This is intended (one invoice per purchase), so no change is needed.

## Operator's feedback
The operator asked to drop the button/modal/menu navigation and download straight from the invoice endpoint by orderId with the browser session: try `pdf`, then `xml`, classify by bytes, and count non-200 or error JSON as "sem nota". Commit `8255aca` does exactly this:
- `invoiceDownloadUrl(key, format)` builds `https://www.mercadolivre.com.br/emissor/omni/api/invoices-download/sale/<key>/<format>`.
- `processPurchase` tries `pdf`, then `xml`. A PDF or XML body is saved with an extension taken from the bytes, so an XML served as `application/pdf` is saved as `.xml` (tested). A non-2xx status or a JSON body means `none`. HTML, ZIP or unknown bodies are `failed` with type and size. A thrown error is `failed` and the run continues.
- `createInvoiceActions(context)` now exposes only `fetchUrl`, a `context.request.get` call with `failOnStatusCode: false` and a 30 s timeout. That request carries the logged-in context's cookies. No page is opened and nothing is clicked.
- The modal, loading-wait and label-rule code was removed (−1336 lines). The previous rounds' suggestions about modal and `aria-labelledby` handling no longer apply.
- Cart items are fetched by their own order id, with or without a `url` (tested with the operator's sample ids).

## Evidence
- Diff reviewed: `git diff master...HEAD`, 13 files, +1287/−193. Focus on commit `8255aca` (7 files, +362/−1336). Earlier commits were reviewed in previous rounds.
- `npm --prefix assets run test:scrapers`: 56 tests, 56 pass, 0 fail.
- `node --check` exits 0 on `mercado_livre_orders.js` and `mercado_livre_invoices.js`.
- `grep -En "readFileSync|readFile|createReadStream"` finds no match in `mercado_livre_orders.js`, `mercado_livre_invoices.js` or `mercado_livre_invoice_actions.js`. The test files use `readFileSync`, which is fine because the spec's check covers only the scraper files.
- Security: the order id must match `^\d+$` before it is used in the URL or the file path, so path traversal is not possible (tested with `../x` and an empty id). Files are written atomically (`.part` then rename). No secrets are logged.
- `.gitignore` has no diff on the branch. `git check-ignore` was refused by the headless command policy, so QA should run it for Expected Result 6.
- Behavior registry: the single `docs/behavior.md` line matches the spec's `## Behavior changes` exactly. No other registry change.
- `git status`: clean before this report was written.
- The live site was not run. Expected Result 8 remains an `[operator]` check.
