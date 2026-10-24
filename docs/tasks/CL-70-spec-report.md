# CL-70 — spec-generator report

Spec: `docs/tasks/CL-70-spec.md`. No mock (no UI change). No operator questions.

## Evidence
- `lib/cash_lens/installments.ex` `apply_installment_group/3` (l.470–493) splits
  dated parcels on `Date.compare(billed, Date.utc_today()) == :gt` and
  `Repo.delete_all`s the future side; `billing_date/4` (l.507) uses
  `on_day(competencia, tx.date.day)` for statement-backed rows. This confirms the
  diagnosis on the task: run on the import day, every parcel with purchase day >
  import day is deleted.
- Callers: `DirectoryImporter` (l.96), `ImportLive.Index` (l.1262),
  `AdminDatabaseLive` (l.157) — all via `scan_and_apply_all/1`.
- `Statement` has `competencia` and `due_date` (no closing date), so the cycle
  bound used is `due_date`.
- `/months` (CL-69) attributes card children to the payment's month via
  `parent_transaction_id`, so the missing rows — not their dates — produce the
  "não detalhado" residue.
- `InstallmentDetector` regex `^(.*?)\bPARC\s+(\d{1,2})\/(\d{1,2})\b` matches
  `TIT-PARC` and `-PARC` credits; positive credits currently become groups whose
  `total_amount = abs(amount) * total`, inflating commitment forecasts.

## Decisions
- Statement-backed rows are never deleted; the future-drop is kept only for rows
  without a statement (existing tests cover that and stay unchanged).
- Statement-backed dates clamp to `due_date` (operator's note: 24/10 > 16/10).
  Three existing statement-backed tests change expected dates accordingly.
- ANUIDADE TIT-PARC (debit) keeps being grouped — it is a real installment
  charge; positive-amount rows are skipped entirely.
- Recovery is operator work (re-import after deploy), listed as an `[operator]`
  result.

## Behavior registry
Read `## Installments` (grep, helper needed approval in this headless run). No
existing line contradicts the scope; two lines added.

EXPECTED_RESULTS:
`detect_and_apply/2` over parcels on a statement whose competência is next month keeps every row (test "statement parcels are never dropped" passes).
After detection, the sum of `amount` over a statement's transactions equals the sum before detection.
A statement-backed parcel bought on day 24 of a statement due on the 16th is dated the 16th of the competência month.
A positive-amount `…-PARC 01/12` row is left unchanged and no installment group is created for it.
The existing tests for rows with no statement (future-parcel drop, closing-day inference) pass unchanged, and `mix test` passes.
`docs/behavior.md` contains the two CL-70 lines under `## Installments`.
[operator] After deploy, re-importing the three October 2026 files restores the 33 Ourocard, 2 Amex and 6 Mercado Pago rows without duplicates, and October's "Cartão de Crédito (não detalhado)" row on `/months` disappears or drops to the true residue.
