# CL-63 — Zero or negative statements count as paid

## Scope
A non-absorbed statement whose `total_a_pagar` is zero or negative has nothing to pay (a negative total is a credit carried into the next bill). It must be treated as settled everywhere without a linked payment. Covers `CreditCards` domain functions, the payment auto-matcher, and the /statements screen. Does not change `outflow/1` (forecast already projects zero), `payable?/1` (already hides reconcile buttons), schemas/migrations, or manual `link_payment`. A statement with `total_a_pagar` nil is never settled (it falls back to line totals and stays `:open`).

## Approach
Single rule: "settled" = not absorbed, no payment linked, `total_a_pagar` is a Decimal and `<= 0`. Put it in one shared public predicate in `CashLens.CreditCards` so the matcher and LiveView reuse it instead of repeating the comparison.

Behavior:
- `lifecycle_status/1`: absorbed still wins; a linked payment is `:paid`; a settled statement is `:paid`; nil total `:open`; positive total `:closed`. Update its doc.
- `statement_status/2`: a settled statement returns a new `:settled` status (after the `:absorbed` clause, before the `:pending`/`:open` clauses, so a zero bill with no due date is not `:pending`). A settled-total statement that nevertheless has a linked payment keeps the existing `:linked`/`:divergent` logic. Document `:settled`.
- `Matcher.auto_link/3`: returns `:no_match` for a settled statement without linking. Ingestion callers need no change.
- `hub_metrics/2` and `statement_gaps/2` filter on `lifecycle == :closed`, so the lifecycle change fixes them; verify, do not duplicate logic. `awaiting_count`, `total_due`, `next_due` and `:overdue` therefore exclude these bills.
- /statements (`credit_card_statement_live/index.ex`): such a row shows the `:paid` badge and is included by the "paid" filter. The "Pagamento vinculado" banner (`lifecycle == :paid`) must not render an empty payment with a Desvincular button when no payment is linked; show instead a neutral "Sem pagamento necessário" banner (credit carried to the next bill for negative, nothing due for zero). Suggestion and manual-link controls stay hidden (already gated by lifecycle and `payable?/1`; confirm). The `@unpaid` payment-candidate load (line ~325) and the suggestion/manual-link controls (lines ~1255, ~1277) keep their `[:open, :closed]` gate, so a settled row loads no candidates and shows no link controls.
- Settled-total statements stay correctable (decision): the `total_a_pagar` edit gate `editable_total?/1` (~line 476) and the loose-purchase gate `attachable_for/2` (~line 347) must admit a lifecycle-`:paid` statement that is settled per the shared predicate (no payment linked), in addition to `[:open, :closed]`. Otherwise a wrongly imported zero or negative total would leave the bill stuck as paid. Payment-linked `:paid` statements and absorbed ones keep the current behavior (not editable, not attachable). Once the user raises the total above zero, the statement becomes `:closed` again through `lifecycle_status/1`. Both gates use the shared predicate, not a copy of the comparison.

Files touched:
- `lib/cash_lens/credit_cards.ex` — shared predicate, `lifecycle_status/1`, `statement_status/2`, docs.
- `lib/cash_lens/credit_cards/matcher.ex` — skip settled statements in `auto_link/3`.
- `lib/cash_lens_web/live/credit_card_statement_live/index.ex` — no-payment paid banner.
- Existing credit_cards, matcher and statements LiveView test files — new tests.

Test criteria: negative and zero `total_a_pagar` each cover `lifecycle_status/1` (`:paid`), `statement_status/2` (`:settled`, also with nil due date), `auto_link/3` (`:no_match` even when a matching-amount payment exists), `hub_metrics/2` (excluded from count, total and next_due, while a positive closed bill is still counted), `statement_gaps/2` (not overdue), and a LiveView render (paid badge, no "Aguardando pagamento", no reconcile or unlink controls). Editability: a settled-total statement shows the total edit control and receives attachable transactions, a payment-linked paid statement does not, and editing a settled total to a positive value renders it `:closed`/awaiting payment. Regression: positive unpaid stays `:closed`, nil total stays `:open`, and a forecast test shows no outflow for these bills.

## Expected Results
- [ ] `lifecycle_status/1` returns `:paid` for non-absorbed zero or negative `total_a_pagar` with no payment; positive stays `:closed`, nil stays `:open`.
- [ ] `statement_status/2` returns `:settled` (never `:open`/`:pending`) for such a statement, and `Matcher.auto_link/3` returns `:no_match` for it.
- [ ] /statements renders such a bill with the paid badge, not "Aguardando pagamento", and without reconcile or unlink controls.
- [ ] `hub_metrics/2` excludes these bills from `awaiting_count`, `total_due` and `next_due`, and `statement_gaps/2` never lists them as overdue.
- [ ] On /statements a settled-total statement still allows editing `total_a_pagar` (changing it to a positive value makes it `:closed`) and still lists attachable loose purchases, while a payment-linked paid statement allows neither.
- [ ] Forecast still projects no outflow for these bills (a test asserts it).
- [ ] New tests for negative and zero totals exist, and `mix test` and `mix precommit` pass.

## Out of Scope
Changing `outflow/1`, the schema, manual payment linking, or backfilling data.
