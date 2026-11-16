# CL-91 — Download Mercado Livre invoices with the scraper

Extends the scraper CL-84 delivers (`assets/scrapers/mercado_livre_orders.js`, run by
`npm --prefix assets run scrape:mercado-livre`); blocked on CL-84. The task builds no UI, so there is no mock.

## Scope

Covers: a second phase of the same scraper run. After the orders file is written, the scraper opens each
purchase's detail page in the already logged-in browser, follows the invoice link if the page offers one, and
saves the PDF or XML as `statements/mercado_livre_notas/<orderId>.<ext>`. The run ends with a count of invoices
downloaded, already present, missing and failed.

Does **not** cover: linking the files to transactions or showing them in the UI; reading or parsing the
invoices; clicking buttons to reach an invoice (see Out of Scope); any Elixir, database or `.gitignore` change.

**Unverified premise.** Nobody has confirmed that the order detail page offers an invoice, in which form, or for
which orders, and an agent cannot open the page (login + 2FA). The design therefore only performs GET requests,
on links whose label names an invoice (nothing is clicked), never saves anything that is not a real PDF or XML,
and keeps the site-specific part (the label rule below) in one small pure function. A wrong guess then costs a
run's time and shows up as `failed` or `missing` in the summary; it cannot put a wrong file in the folder. The
open question on the card asks the operator for the real label; the live run is an `[operator]` result.

## Approach

**Builds on CL-84 (assumed).** The scraper walks the list pages and holds one entry per purchase
(`{orderId, title, priceStr, dateStr, url}`), splits multi-payment purchases into `orderId`, `orderId-p2` …, writes
`statements/mercado_livre_compras.json` once, then closes the browser; it keeps the visible browser, the saved
session and `statements/` located from the script, and contains none of `readFileSync`, `readFile` or
`createReadStream`. The invoice phase hooks in after that write and before the browser closes. If CL-84 merged
with another structure, only that call site changes.

**Which purchases.** One lookup per purchase, not per order-file entry: each id with any `-pN` suffix removed,
de-duplicated, using the `url` of the purchase's entry. `X` and `X-p2` share one page and one file, `X.<ext>`.
The key is the id the purchase had on the list page. A key that is not all digits, or an entry without a `url`,
is counted `failed` and touches no file.

**Skipping.** If the invoice directory holds `<key>.pdf` or `<key>.xml`, the purchase is *already present* and
its page is not opened. A purchase with no invoice has no file and is looked at again on every run, on purpose:
sellers issue invoices after the purchase, so "none today" must not be remembered. A leftover `*.part` file is
not an invoice.

**Finding the invoice.** The page is opened by its `url` and settles as the CL-84 detail visits do. The browser
side only dumps every `a`, `button` and `[role=button]` in the DOM, visible or not (a section may be collapsed),
as plain records (tag, text, `aria-label`, `title`, `href`); a pure function applies the rule:
- *label rule (default, replaced by the label the operator reports)*: text, `aria-label` or `title`, lower-cased
  and accent-stripped, contains the phrase `nota fiscal` or the whole word `nf-e`, `nfe` or `danfe` (whole word,
  because `nfe` hides inside "conferência"); is at most 80 characters (a card or a paragraph is not a control);
  and contains none of `solicit`, `pedir`, `informar`, `dados`, `cpf`, `cnpj` (requests and tax-data forms are
  not invoices);
- no matching control → **missing**;
- the first matching `a` with an `http(s)` href, de-duplicated by URL, is followed. If controls match but none is
  such a link (a button, `javascript:`, `blob:`), nothing is clicked and the purchase is **failed** with reason
  `control is not a link: <label>`, so a site that needs clicks shows up with its label instead of as silent
  "missing";
- more than one distinct link: the first is saved and a warning line names the purchase.

**Downloading.** A GET of the link through the browser context's request API, so the session cookies apply (no
tab, no click). A non-2xx status, a timeout or any thrown error is **failed**: reason printed, nothing written,
the run continues. The body is classified by content, never by headers: a PDF starts with `%PDF-`; an XML starts
(after an optional BOM and whitespace) with `<?xml`, `<nfeProc` or `<NFe` and has no `<html` in its first 2 KB.
Anything else, notably the HTML login page an expired session returns, is not saved and is **failed**, the reason
naming the content type and size.

**Saving.** `statements/mercado_livre_notas/` is created when first needed. The file is written under a temporary
name and renamed to `<key>.pdf` or `<key>.xml` once complete, so a file with its final name is always whole and
"already present" stays trustworthy after an interrupted run.

**Order and output.** Sequential, in file order, about one second between page visits. The orders file is
written before this phase, so Ctrl-C loses nothing; saved files are skipped next time. One progress line per
purchase (key and outcome: saved pdf/xml, already present, no invoice, failure reason), then exactly one summary
line, `Notas fiscais: 12 baixadas, 3 já existentes, 590 sem nota, 0 com falha` (console text stays Portuguese like
the rest of the scraper). Every purchase, including one with an unusable id, falls under exactly one count.
Failures do not change the exit code.

### Files touched

- `assets/scrapers/mercado_livre_invoices.js` (new) — browser-free logic: purchase key, label rule, content
  classification, skip check, atomic save, the per-purchase loop with its counts, the summary line. The browser
  actions (open a page, list its controls, GET a URL) are passed in, so the loop runs under test with fakes. It
  does not import Playwright.
- `assets/scrapers/mercado_livre_orders.js` (CL-84's file) — after the orders-file write, supplies the
  Playwright-backed actions, runs the loop and prints the summary, inside the existing cleanup. No file reads.
- `assets/scrapers/mercado_livre_invoices.test.js` (new) — the `node:test` tests below; no new dependency.
- `assets/package.json` — a `test:scrapers` script running that file with Node's built-in runner (pass the file
  path explicitly: how a bare directory argument is handled differs between Node versions).
- `AGENTS.md` — extend CL-84's scraper paragraph: the same run saves invoices to `statements/mercado_livre_notas/`;
  how to run `test:scrapers`.
- `docs/behavior.md` — the line under Behavior changes.
- `.gitignore` — unchanged: line 48, `/statements/`, already covers the directory.

### Test criteria

`npm --prefix assets run test:scrapers` passes. Each test uses a temporary directory and fake browser actions:
- "saves the invoice as <orderId>.pdf" and "saves an XML invoice as <orderId>.xml": file holds the fetched bytes;
  `downloaded` is 1.
- "a split-payment entry shares its order's file": entries `X` and `X-p2` open one page and produce only `X.pdf`.
- "an order without an invoice is counted as missing": no matching control, no file, no throw.
- "a control that is not a link is reported as failed": button-only match → `failed`, reason carries the label,
  nothing fetched.
- "content that is not a PDF or XML is not saved": HTML body (login page) and a ZIP body → no file, `failed`,
  reason names the content type.
- "an error on one order does not stop the run": first fetch throws, second purchase still saved; counts
  `failed: 1, downloaded: 1`.
- "an existing invoice is not downloaded again": `<key>.pdf`, then `<key>.xml`, pre-exist → page action never
  called, `alreadyPresent` counted; a `<key>.pdf.part` file does not count.
- "an unsafe order id touches no file": `../x` and an empty id → `failed`, nothing written outside the directory.
- "the label rule picks invoice controls only": `Baixar nota fiscal`, `Nota Fiscal`, `NF-e`, `DANFE` match;
  `Solicitar nota fiscal`, `Dados para nota fiscal`, `Conferência do pedido`, an 81-character label and a control
  without a label do not.
- "classifies PDF, XML and HTML bodies": `%PDF-1.4…`, BOM + `<?xml…`, `<nfeProc…`, `<!DOCTYPE html>`, empty body.
- "the summary line lists the four counts": exact string above; the four counts sum to the number of purchases.

Static: `node --check` exits 0 on both scraper files; neither contains `readFileSync`, `readFile` or
`createReadStream`; `git check-ignore statements/mercado_livre_notas/1.pdf` prints the path.

## Behavior changes

- added: Imports and parsers — The Mercado Livre scraper saves each purchase's invoice (PDF or XML) as `statements/mercado_livre_notas/<orderId>.<ext>` and does not download one whose file already exists. (`assets/scrapers/mercado_livre_invoices.js`) (CL-91)

## Expected Results

- [ ] A purchase whose detail page offers an invoice ends with its PDF or XML saved as `statements/mercado_livre_notas/<orderId>.pdf` or `.xml`, the order file's id without any `-pN` suffix (tests "saves the invoice as <orderId>.pdf", "a split-payment entry shares its order's file").
- [ ] A purchase whose detail page offers no invoice leaves no file, does not stop the run and is counted `missing` (test "an order without an invoice is counted as missing").
- [ ] A response that is not a PDF or XML, a control that is not a link, or an error on one purchase saves no file, is counted `failed` with its reason and does not stop the run (tests "content that is not a PDF or XML is not saved", "a control that is not a link is reported as failed", "an error on one order does not stop the run").
- [ ] A purchase whose `<orderId>.pdf` or `<orderId>.xml` already exists is counted `already present` and its page is not opened (test "an existing invoice is not downloaded again").
- [ ] The run ends with one line, `Notas fiscais: <d> baixadas, <p> já existentes, <m> sem nota, <f> com falha`, whose four counts sum to the number of purchases (test "the summary line lists the four counts").
- [ ] `git check-ignore statements/mercado_livre_notas/1.pdf` prints that path, with `.gitignore` unchanged.
- [ ] `node --check` exits 0 on `assets/scrapers/mercado_livre_orders.js` and `assets/scrapers/mercado_livre_invoices.js`, and `grep -En "readFileSync|readFile|createReadStream"` finds no match in either.
- [ ] [operator] After `npm --prefix assets run scrape:mercado-livre` runs against the live site, `statements/mercado_livre_notas` holds one file per order that offers an invoice (the file count equals the summary's downloaded + already present) and two sampled files open as that order's invoice.

## Operator Results Coverage

The board holds no separate operator originals (`operator_expected_results` is empty); the six results the
task carried at capture are kept, none dropped or changed in meaning.

| Result at capture | Spec section | Returned result |
|---|---|---|
| Saves the PDF or XML as `<orderId>.<ext>` for each order whose page offers an invoice, keyed by the order file's id | Approach "Which purchases", "Finding", "Downloading", "Saving" | 1 (a split-payment `-pN` entry shares its order's file; the invoice belongs to the purchase, not to a payment) |
| An order with no invoice does not fail the run and is counted as having none | "Finding the invoice" | 2, and 3 for the cases where something went wrong |
| Final count of downloaded, already present and missing | "Order and output" | 5 (adds `failed`, so `missing` keeps meaning "the page offers none") |
| A re-run does not download again an existing invoice | "Skipping" | 4 |
| Directory ignored by git; `node --check` exits 0 | Files touched (`.gitignore` unchanged), Test criteria | 6, 7 |
| [operator] live run holds one file per order that offers an invoice | Scope "Unverified premise" | 8 |

## Out of Scope

Linking invoices to transactions or showing them in the UI; reading, parsing or deduplicating invoice contents;
clicking buttons or modals to reach an invoice (reported as `failed` with the label; added if the operator's
answer shows the site needs it); more than one invoice per purchase (the first is saved, a warning names the
purchase); remembering "no invoice" between runs; stopping early after repeated failures (the operator
interrupts, nothing is lost); an opt-out flag; any change to the orders file, the import task or the database.
