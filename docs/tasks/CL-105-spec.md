# CL-105 — Tauste Pay credit-card statement parser (PDF)

## Scope
Adds a parser for the Tauste Pay credit-card fatura (TAUSTE ADMINISTRADORA DE
CARTOES), reading the text `PDFConverter` extracts with `pdftotext -layout`, and
wires it into every place a parser type is registered: `.account` validation,
the ingestor dispatch, content-based detection, statement metadata (due date and
total), the account form's parser select and the parser label.

Not covered:
- Moving the real PDF out of the root of `Banco/` into a
  `Tauste - Cartão de Crédito` folder with its `.account` file, and creating the
  card account in the app — operator steps, listed under Expected Results.
- Any change to `InstallmentDetector`, `Installments` (CL-70 already keeps
  statement-backed parcels) or other parsers' behaviour.
- Committing the real PDF or any personal data from it (CPF, address, full name).
- Reading the "Lançamentos Futuros", "Planos de parcelamento da fatura", charges
  (encargos) or boleto blocks as transactions.

## Approach

**Parser type.** New identifier `tauste_cartao_pdf`, label
`Tauste Cartão (PDF)`. It is added to `AccountFile.valid_parsers`, the
ingestor's parser map and `@pdf_only_parsers` (so `expected_extensions/1` offers
`[".pdf"]`), `FormatDetector`'s `@detectable_parsers`, the account form's
`@parser_options`, and `Formatters.translate_parser_type/1`.

**Parser module.** Its own module, `CashLens.Parsers.TaustePDFParser`
(`@behaviour CashLens.Parsers.Parser`, variant `:tauste_card`), because the
layout (full-year dates, sign after the amount, a holder column, a right-hand
summary column glued onto transaction lines) shares nothing with the Bradesco
state machine in `PDFParser`. Behaviour of `parse/2`:

- The transaction section opens at the column-header line containing `Data`,
  `Descrição`, `Origem` and `Valor`, and closes at the first line containing
  `Lançamentos Futuros` (case-insensitive) or `Planos de parcelamento`, or at
  end of text. Nothing outside it is read.
- A transaction line is `DD/MM/YYYY`, then description, then holder (Origem),
  then the **first** amount immediately followed by a `+` or `-` sign. Anything
  after that signed amount on the same line (`Melhor dia de compras 15/11/2026`,
  `Total desta Fatura`, `Fatura fechada em …`) is ignored.
- Description = the text between the date and the Origem column. The Origem
  column (holder name, often truncated with `…`) never enters the description.
  Columns are separated by runs of 2+ spaces; the developer may instead use the
  header's `Origem` offset — either is fine as long as the tests below hold.
- Date = the printed date as-is (full year, no year inference). For a parcel this
  is the original purchase date (e.g. 23/10/2026 for `1/3`).
- Amount: `+` → negative (purchase/charge); `-` → positive (payment/refund).
- A row whose description starts with `SALDO FATURA ANTERIOR` (case-insensitive)
  is not a transaction and is dropped, whatever its value.
- Installments: a bare trailing `N/M` is rewritten to `PARC N/M`
  (`TAUSTE COLINAS 1/3` → `TAUSTE COLINAS PARC 1/3`) by reusing
  `PDFParser`'s existing `normalize_installment_marker` rule (made public, or
  moved to a shared helper — no duplicated regex). Its guards (N ≤ M, not 1/1,
  already-`PARC` untouched) apply unchanged.
- Each row is `%{date:, time: nil, description:, amount:}`.
- Reconciliation (passive, like Mercado Pago's): after parsing, if the fatura
  total is extractable, compare `previous balance − sum(amounts)` with it
  (previous balance read from the `SALDO FATURA ANTERIOR` line, 0 when absent);
  on mismatch `Logger.warning` naming both figures. Never changes the returned
  list and never raises.

**Statement metadata.** `Ingestor.statement_meta/2` calls
`PDFParser.extract_statement_meta/1` for every `.pdf`. That function keeps its
due-date logic (the lenient `Vencimento … DD/MM/YYYY` regex already finds
25/11/2026 with the holder name in between). Its total routing gains a Tauste
branch, checked **before** the existing `Total a pagar` branch: when the text
contains `TAUSTE ADMINISTRADORA` or `TAUSTEPay`, the total is the first
`R$ <amount>` after the `Total desta Fatura` label (label and value may be on
different lines), falling back to the amount after `Valor total da fatura`;
`nil` when neither is found. This is what stops `extract_total/1`'s
case-insensitive `TOTAL DA FATURA` from catching
`o total da fatura, incidirão os encargos…` and returning 18,99. The Tauste total
extractor lives in `TaustePDFParser` and is the same one reconciliation uses.

**Detection.** `FormatDetector` gains probe **P5 — `"tauste_cartao_pdf"`**: text
contains `TAUSTE ADMINISTRADORA` or `TAUSTEPay` → bank `"Tauste"`,
`credit_card: true`. It is appended after P4 so P1–P4, their numbering and their
tests stay untouched; this is safe because the real Tauste text matches none of
P1–P4 (`Valor total da fatura` has a lowercase `t`, so P4's case-sensitive
`Total da fatura` does not match), and the Tauste markers occur in no other
bank's document. The moduledoc's probe list and ordering paragraph document P5.

```mermaid
flowchart TD
  A["pdftotext -layout text"] --> B{"Inside section? (after header, before Lançamentos Futuros / Planos)"}
  B -- no --> X["ignore line"]
  B -- yes --> C{"DD/MM/YYYY ... amount + sign?"}
  C -- no --> X
  C -- yes --> D{"Description starts SALDO FATURA ANTERIOR?"}
  D -- yes --> E["record previous balance, drop row"]
  D -- no --> F["description = text before Origem; N/M -> PARC N/M"]
  F --> G["'+' -> negative, '-' -> positive"]
  G --> H["row"]
  H --> R["reconcile with Total desta Fatura (warn on mismatch)"]
```

**Test fixture.** `test/support/fixtures/files/tauste_fatura_2026_11.txt`:
`pdftotext -layout` text of the November 2026 fatura, sanitized — holder name
replaced by a fake name (keeping the `…` truncation in the Origem column), CPF,
address and card digits beyond `6389.XXXX.XXXX.6036` masked or replaced. It
keeps the real structure: header, the `SALDO FATURA ANTERIOR … 0,00+` line, the
`23/10/2026 TAUSTE COLINAS 1/3 … 131,42+   Melhor dia de compras   15/11/2026`
line, the right-hand summary (`Total desta Fatura R$ 131,42`, `Fatura fechada
em 14/11/2026`), `Vencimento` with the name between label and date, the partial
payment text containing `o total da fatura, incidirão os encargos` with 18,99,
`Lançamentos Futuros` (Dezembro/2026 131,42, Janeiro/2027 131,43), the
installment-plan block and the boleto with `Valor total da fatura`. When the
real text is not available to the developer, the fixture is reconstructed from
this layout description. Credit-sign cases (`-`) are covered with inline text in
the test, since no real fatura with a payment exists yet.

**Files touched**
- `lib/cash_lens/parsers/tauste_pdf_parser.ex` — new parser module, total extractor and reconciliation.
- `lib/cash_lens/parsers/pdf_parser.ex` — `normalize_installment_marker` reusable from the new module; Tauste branch in total routing of `extract_statement_meta/1`.
- `lib/cash_lens/parsers/ingestor.ex` — `tauste_cartao_pdf` in `@parsers` and `@pdf_only_parsers`.
- `lib/cash_lens/parsers/account_file.ex` — `tauste_cartao_pdf` in `@valid_parsers`.
- `lib/cash_lens/parsers/format_detector.ex` — P5 probe, `@detectable_parsers`, moduledoc.
- `lib/cash_lens_web/live/account_live/form_component.ex` — `{"Tauste Cartão (PDF)", "tauste_cartao_pdf"}` in `@parser_options`.
- `lib/cash_lens_web/formatters.ex` — `translate_parser_type("tauste_cartao_pdf")` → `"Tauste Cartão (PDF)"`.
- `test/support/fixtures/files/tauste_fatura_2026_11.txt` — sanitized fixture.
- `test/cash_lens/parsers/tauste_pdf_parser_test.exs` — new parser tests.
- `test/cash_lens/parsers/pdf_parser_test.exs`, `format_detector_test.exs`, `ingestor_test.exs`, `account_file_test.exs`, `test/cash_lens_web/formatters_test.exs` — cases below.
- `docs/behavior.md` — registry line under Imports and parsers.

**Test criteria**
- Parsing the fixture returns exactly one row: `~D[2026-10-23]`, `"TAUSTE COLINAS PARC 1/3"`, `Decimal -131.42`; no holder name, no `Melhor dia`, no future-installment or saldo row.
- Inline text with a `150,00-` row yields `+150.00`; a mix of `+`/`-` rows keeps file order.
- `PDFParser.extract_statement_meta/1` on the fixture → `due_date ~D[2026-11-25]`, `total_a_pagar 131.42`, `competencia ~D[2026-11-01]`; with `Total desta Fatura` removed it falls back to `Valor total da fatura`.
- Reconciliation: fixture logs no warning; a fixture variant with a row removed logs a warning (`capture_log`) and still returns the remaining rows.
- `FormatDetector.detect(_, text: fixture)` → `parser_type "tauste_cartao_pdf"`, bank `"Tauste"`, `credit_card true`; existing P1–P4 tests unchanged and passing.
- `Ingestor.parse(fixture, "tauste_cartao_pdf")` returns the parser's rows; `expected_extensions("tauste_cartao_pdf") == [".pdf"]`.
- The existing form-options/valid-parsers sync test in `formatters_test.exs` passes with the new type; `translate_parser_type("tauste_cartao_pdf") == "Tauste Cartão (PDF)"`.

UI: the only visible change is the new choice in the account form's parser
select and the `Extrator:` label on the account card — see
`docs/tasks/CL-105-mock.html`.

## Behavior changes
- changed: Imports and parsers — The ingestor dispatches a file to the CSV, OFX, PDF, Mercado Pago PDF, Tauste PDF or Ourocard TXT parser. (CL-105)
- added: Imports and parsers — A Tauste Pay fatura PDF is detected and parsed as `tauste_cartao_pdf`: printed full-year dates, `+` charges and `-` credits, `N/M` parcels normalised to `PARC N/M`, statement total read from "Total desta Fatura". (CL-105)

## Acceptance Criteria
- [ ] **AC-1** — Importing the Tauste Pay fatura creates its purchase line with the right date, description, parcel marker and negative amount, and nothing else from the document.
- [ ] **AC-2** — The imported fatura's statement shows due date 25/11/2026 and total R$ 131,42, not the R$ 18,99 encargos figure.
- [ ] **AC-3** — A Tauste fatura is recognised automatically from its content and can be chosen as "Tauste Cartão (PDF)" for an account, in the form and in a `.account` file.
- [ ] **AC-4** — Payments/refunds (`-` sign) on a future fatura import as credits, and a row the parser misses is reported in the log instead of vanishing silently.

## Technical Criteria
- [ ] **TC-1** → AC-1 — `tauste_pdf_parser_test.exs`: the fixture parses to exactly `[%{date: ~D[2026-10-23], time: nil, description: "TAUSTE COLINAS PARC 1/3", amount: Decimal.new("-131.42")}]`.
- [ ] **TC-2** → AC-1 — `tauste_pdf_parser_test.exs`: no row carries the holder name, `SALDO FATURA ANTERIOR`, `Melhor dia` or a `Lançamentos Futuros` value.
- [ ] **TC-3** → AC-2 — `pdf_parser_test.exs`: `extract_statement_meta/1` on the fixture returns `due_date ~D[2026-11-25]`, `total_a_pagar` 131.42 and `competencia ~D[2026-11-01]`; the `Valor total da fatura` fallback case passes.
- [ ] **TC-4** → AC-3 — `format_detector_test.exs`: the fixture text detects as `tauste_cartao_pdf`, bank `"Tauste"`, `credit_card: true`, and every existing detector test passes unchanged.
- [ ] **TC-5** → AC-3 — `"tauste_cartao_pdf"` is in `AccountFile.valid_parsers/0`, `FormComponent.parser_options/0` and `FormatDetector.detectable_parsers/0`; `Ingestor.expected_extensions/1` returns `[".pdf"]`; `translate_parser_type/1` returns `"Tauste Cartão (PDF)"`.
- [ ] **TC-6** → AC-4 — `tauste_pdf_parser_test.exs`: an inline `-`-signed row yields a positive amount.
- [ ] **TC-7** → AC-4 — `tauste_pdf_parser_test.exs`: a total/rows mismatch emits a `Logger.warning` (captured) and the returned rows are unchanged.
- [ ] **TC-8** → AC-1 — `mix test` and `mix credo --strict` pass; the real PDF is not committed and the fixture contains no CPF or real address.

## Expected Results
- [ ] `test/cash_lens/parsers/tauste_pdf_parser_test.exs` passes, parsing the fixture to the single row 23/10/2026 "TAUSTE COLINAS PARC 1/3" −131.42.
- [ ] A `-`-signed Tauste row parses to a positive amount, and a total mismatch logs a warning without changing the rows.
- [ ] `PDFParser.extract_statement_meta/1` on the fixture returns due date 2026-11-25 and total 131.42.
- [ ] `FormatDetector.detect/2` on the fixture text returns `tauste_cartao_pdf`, bank "Tauste", credit_card true, with all existing detector tests passing.
- [ ] `tauste_cartao_pdf` is accepted in `.account` files and offered in the account form as "Tauste Cartão (PDF)".
- [ ] `mix test` passes and no PDF or CPF is committed.
- [ ] [operator] After merge, move the PDF into `Banco/Tauste - Cartão de Crédito/` with a `.account` (bank: Tauste, account: <card account name>, parser: tauste_cartao_pdf, credit_card: true), create the card account, import, and confirm one R$ 131,42 line and a statement due 25/11/2026 totalling R$ 131,42.

## Out of Scope
- Folder/`.account`/account creation for the real file (operator).
- Future-installment forecasting from "Lançamentos Futuros".
- Any other parser's behaviour.
