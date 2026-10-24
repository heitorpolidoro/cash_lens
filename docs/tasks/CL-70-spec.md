# CL-70 — Installment detection must not delete parcels printed on a statement

## Scope
`Installments.detect_and_apply/2` (and through it `scan_and_apply_all/1`, run after
every import by `DirectoryImporter`, the import LiveView and the admin database
screen) currently re-dates each statement-backed parcel to
`competência month + purchase day` and then `Repo.delete_all`s every parcel whose
computed date is after `Date.utc_today()`. Run on the import day, this deleted
every parcel of the October 2026 statements whose purchase day was later than
the import day (41 rows across Ourocard, Amex and Mercado Pago).

This task:
1. Makes a transaction whose `import_batch_id` points at a credit-card
   statement **never deletable** by detection, whatever its computed date.
2. Keeps a statement-backed parcel's billing date inside that statement's
   cycle: never later than the statement's `due_date`.
3. Stops grouping **credits** (positive amounts, e.g. `DESC AUTOMATICO … -PARC`)
   as installment plans; they are left exactly as imported.
4. Documents the data recovery (re-import of the three October files).

Not covered: rows with no statement behind them (hand-entered, or from an
account-level OFX "próxima fatura" extract) keep today's behavior, including
being dropped when their inferred billing date is in the future; changing
`InstallmentDetector`'s regex; cleaning up groups already created from credits
in the production database; any UI change (none is made, so no mock).

## Approach
**Behavior** (all inside `lib/cash_lens/installments.ex`):
- A detected row is *statement-backed* when its `import_batch_id` resolves to
  one of the user's statements (the same lookup `competencias_for/2` already does,
  extended to also return `due_date`). Statement-backed rows are always in the
  "present" set: linked, cleaned and re-dated, never deleted. Only rows that are
  not statement-backed are subject to the future-date drop.
- Billing date of a statement-backed row: the competência month on the purchase
  day (clamped to month length, as today), then clamped to the statement's
  `due_date` when that date is earlier. A statement with `competencia` but no
  `due_date` keeps the unclamped date. Example: `PORTO SEGURO` bought
  2025-11-24 on the 10/2026 statement due 2026-10-16 is dated 2026-10-16, not
  2026-10-24.
- Rows with a positive `amount` are excluded from detection before grouping:
  no group, no description cleaning, no re-dating, no deletion. Debits such as
  `ANUIDADE DIFERENCIADA TIT-PARC 01/12` remain real installment charges and
  keep being grouped.
- The rebuild of account balances after detection is unchanged.
- Fingerprint/dedup preservation is unchanged, so a re-import after the fix
  inserts only the rows that were deleted and the follow-up scan groups them.

**Recovery (operator, after merge):** re-import
`OUROCARD_VISA_INFINITE-Out_26.txt`, `2026-10-Amex.pdf` and `2026-10.pdf`
(Mercado Pago). Re-importing *before* the fix would delete the same rows again.

**Files touched**
- `lib/cash_lens/installments.ex` — statement lookup returns competência and due
  date; billing date clamps to due date; future-drop limited to non-statement
  rows; positive-amount rows skipped; comments on `apply_installment_group` and
  `billing_date` updated to the new rule.
- `test/cash_lens/installments_apply_test.exs` — new tests below; the three
  statement-backed tests ("bills each parcel in the competência…", "a statement
  that skips a parcel…", "the plan's start_date is parcel 1's month…") update
  their expected dates to the due-date clamp (e.g. `[~D[2026-05-16], ~D[2026-06-16], ~D[2026-07-16]]`,
  start `~D[2026-05-16]`; the absent-parcel-1 case starts `~D[2026-02-16]`).
  The two existing "drops parcels billed in a future month" tests stay as they
  are (no statement behind those rows).
- `docs/behavior.md` — add the registry lines listed below under `## Installments`.

**Test criteria** (new tests in `installments_apply_test.exs`):
- *statement parcels are never dropped*: a card statement whose competência is
  next month (so every computed date is after today), with several parcels of
  different purchase days and numbers → `detect_and_apply` returns the row
  count, every row still exists and is linked to a group, and the sum of
  `amount` over rows with that `import_batch_id` equals the sum before detection.
- *date clamps to due date*: parcel with purchase day 24 on a statement due on
  the 16th of its competência month is dated the 16th; one with purchase day 5
  is dated the 5th.
- *credits are not grouped*: a positive `DESC AUTOMATICO ANUIDADE-PARC 01/12`
  row (with and without a statement) is returned untouched — same description,
  date, `installment_group_id` nil — and no group is created for it.
- *re-import idempotence*: running `scan_and_apply_all` a second time over the
  statement-backed rows creates no extra group and changes no date.

## Behavior changes
- added: Installments — A transaction imported from a credit-card statement is never deleted by installment detection; its parcel date stays within that statement's cycle, never after its due date. (CL-70)
- added: Installments — Credits carrying an installment marker (positive amounts, e.g. "DESC AUTOMATICO … -PARC") are not grouped as installment plans. (CL-70)

## Expected Results
- [ ] `detect_and_apply/2` over parcels on a statement whose competência is next month keeps every row (test "statement parcels are never dropped" passes).
- [ ] After detection, the sum of `amount` over a statement's transactions equals the sum before detection.
- [ ] A statement-backed parcel bought on day 24 of a statement due on the 16th is dated the 16th of the competência month.
- [ ] A positive-amount `…-PARC 01/12` row is left unchanged and no installment group is created for it.
- [ ] The existing tests for rows with no statement (future-parcel drop, closing-day inference) pass unchanged, and `mix test` passes.
- [ ] `docs/behavior.md` contains the two CL-70 lines under `## Installments`.
- [ ] [operator] After deploy, re-importing the three October 2026 files restores the 33 Ourocard, 2 Amex and 6 Mercado Pago rows without duplicates, and October's "Cartão de Crédito (não detalhado)" row on `/months` disappears or drops to the true residue.

## Out of Scope
- Changing behavior for rows without a statement.
- Deleting groups already created from credits in existing data.
- Any change to `InstallmentDetector`.
