# CL-65 — Import asks for confirmation when a row looks duplicated (same date and amount)

## Scope
When an import (file import in `ImportLive`, `Ingestor.import_file/4`, folder import via `DirectoryImporter`) would insert a row whose account, date and amount equal those of a transaction that already exists from an earlier import, the row is **not inserted**. It is parked as a *pending possible duplicate* and shown for review next to the existing transaction. Description may differ (real cases: "PROVISAO GASTO CART CRED" vs "GASTOS CARTAO DE CREDITO"; "ENCARGOS LIMITE DE CRED" vs "IOF S/ UTILIZACAO LIMITE"). Rows with no such match import exactly as today.

Not covered: cleanup of old data (already done), changing `Transaction.dedup_key/1` or the fingerprint/occurrence-index scheme, Pluggy sync, manual-create form (it has its own `duplicate_of` check), credit-card statement files.

## Approach
**Detection (Ingestor).** After `prepare_entries`, rows whose fingerprint already exists stay silently skipped (a plain re-import must flag nothing). For each remaining row, look up stored transactions of the same user and account with equal `date` and `amount` that existed *before this import run began*. Rows inserted earlier in the same file/batch never count, so genuine repeated lines inside one statement still import together. Rows with a match go to the pending store instead of `batch_insert_transactions`; the oldest matching stored transaction is recorded as the match. The `finalize_import` summary gains `pending` (count) alongside `imported`/`skipped`/`failed`. Dry-run/preview marks such rows with a new status `:possible_duplicate` and counts them separately; `DirectoryImporter` aggregates the count. Balances are rebuilt only for what is actually inserted or changed.

**Storage.** New table `pending_import_rows` (migration; `user_id` NOT NULL plus an RLS policy like the other domain tables; `account_id`; `matched_transaction_id` FK; `statement_id` nullable; the prepared row attributes: date, time, description, amount, fingerprint, dedup_key, source, import_batch_id; timestamps) with an Ecto schema. Unique on `(user_id, fingerprint)` so re-importing the same file does not duplicate pending rows; the ingestor also treats an existing pending fingerprint as already seen (skipped). If the matched transaction is deleted before resolution, the pending row is treated as "Separate charge" (inserted normally) when listed or resolved; test this.

**Resolution (Transactions context).** Each action is transactional and user-scoped:
- `discard` ("Duplicate"): delete the pending row; nothing else changes.
- `replace` ("Real"): update the matched transaction with the new row's description, time, source, fingerprint, dedup_key and import batch/statement link; **keep** its category, transfer link, reimbursement fields, installment group, notes and other user-assigned links. Delete the pending row. Rebuild balances for the account. If the new fingerprint collides with another stored row, return an error and leave the pending row intact.
- `keep_separate` ("Separate charge"): insert the pending row as a new transaction through the same insert path as the importer (so transfer rules/mirrors apply), delete the pending row, rebuild balances.

**UI (ImportLive).** After an import, the result summary shows "N possible duplicates need review" linking to a "Possible duplicates" section on `/imports`. The section is also shown on page load whenever pending rows exist. Each pending row is a side-by-side card: new row (date, description, amount, source file) versus existing (date, description, amount, category, originating import). Three buttons per card: "Duplicate", "Real", "Separate charge". The list updates in place after each action and has an empty state. Follow existing `ImportLive` styling; no mock needed.

**Files touched.**
- `priv/repo/migrations/<ts>_create_pending_import_rows.exs` — table, indexes, RLS.
- `lib/cash_lens/transactions/pending_import_row.ex` — new schema.
- `lib/cash_lens/transactions.ex` — list/count pending, resolve with the three actions.
- `lib/cash_lens/parsers/ingestor.ex` — detection, `pending` in summary, `:possible_duplicate` preview status.
- `lib/cash_lens/parsers/directory_importer.ex` — aggregate `pending` count.
- `lib/cash_lens_web/live/import_live/index.ex` — summary line, review list, three events.
- `AGENTS.md` — document the new dedup stage.
- Tests in `test/cash_lens/parsers/ingestor_test.exs`, `test/cash_lens/transactions_test.exs` (or a new file), `test/cash_lens_web/live/import_live_test.exs`.

**Test criteria.** Same date/amount with a different description from another import goes pending and is not inserted. An identical re-import flags nothing and `skipped` is as before. Two identical lines within one new file both import, none pending. A row with no match is inserted. Each of the three actions has the effect above, including the category kept on `replace`. Another user's data is never matched or visible. The LiveView renders both rows side by side and the buttons work.

## Behavior changes
none (no behavior registry)

## Expected Results
- [ ] Importing a row with the same account, date and amount as a stored transaction from an earlier import inserts nothing and creates one pending row linked to that transaction, even when descriptions differ.
- [ ] Re-importing an identical file creates no pending rows and no new transactions; unmatched rows and repeated identical lines within one new file import as before.
- [ ] The import summary and dry-run preview report the pending count and mark those rows `:possible_duplicate`.
- [ ] "Duplicate" removes the pending row and leaves the existing transaction unchanged.
- [ ] "Real" updates the existing transaction with the new description/data while keeping its category and links, removes the pending row, and rebuilds the balance.
- [ ] "Separate charge" inserts the pending row as a new transaction and removes the pending row.
- [ ] `/imports` lists pending rows with the new and existing transaction side by side, and the three actions update the list in place.
- [ ] Pending rows are user-scoped: another user can neither see nor resolve them.

## Out of Scope
Old-data cleanup, fingerprint/dedup_key changes, Pluggy sync, the manual create form.
