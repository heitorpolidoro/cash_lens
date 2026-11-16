# CL-104 — Possible duplicates on import: only "É a mesma" and "É outra", in pt-BR

## Scope

The "Possible duplicates" review on `/imports` (CL-65, CL-102) today offers three English buttons
per pending row — "Duplicate" (`:discard`), "Real" (`:replace`) and "Separate charge"
(`:keep_separate`). `:discard` only deletes the pending row and never stores the imported
fingerprint, so re-importing the same file flags the same line again.

This task:

1. Reduces the card to **two** buttons:
   - **"É a mesma"** — the `:replace` behavior: the stored transaction takes the imported row's
     description, time, source, fingerprint, dedup key and statement link, keeping its category,
     notes and links; balances are rebuilt. A re-import of the same file no longer flags the line.
   - **"É outra"** — the `:keep_separate` behavior: the row is inserted as its own transaction
     through the importer's insert path; balances are rebuilt.
2. **Removes `:discard` from the backend**, not only from the UI. It has no caller besides this
   card, and keeping it would leave a resolution path that re-flags lines on every re-import.
   `Transactions.resolve_pending_row/3` accepts only `:replace` and `:keep_separate`; `:discard`
   answers `{:error, :invalid_action}`, and the LiveView's `@pending_actions` map loses the
   `"discard"` key (a `"discard"` click event then flashes the existing
   "Não foi possível resolver a linha." error).
3. **Closes the escape hatch `:discard` used to provide.** A pending row whose fingerprint is
   already stored on some transaction (the line was imported by another route after it was
   parked) today makes both `:replace` and `:keep_separate` fail with `:already_imported`; with
   `:discard` gone such a row would be stuck forever, keeping the warning banner and sidebar badge
   on. From now on `:replace` on such a row deletes the pending row, changes no transaction, and
   returns `{:ok, nil}` — the line is already stored, so "it is the same" needs nothing else.
   `:keep_separate` keeps its current `{:error, :already_imported}` (flash
   "Essa linha já foi importada.", row kept), so the operator resolves it with "É a mesma".
4. Translates every English string of the review to pt-BR (table below).

**Not included:** the importer's parking logic (`Ingestor.split_possible_duplicates/3`), the
sidebar badge text (already pt-BR), the flash messages (already pt-BR), the orphan rule (a row
whose matched transaction is gone is still inserted as a separate charge whatever the action),
any schema/migration change, and English strings elsewhere on `/imports`.

### Strings

| Where (`lib/cash_lens_web/live/import_live/index.ex`) | Today | After |
|---|---|---|
| Warning banner `#pending-summary` | `{n} possible duplicates need review` | `{n} possíveis duplicatas para revisar` (`1 possível duplicata para revisar` when n = 1) |
| Section title | `Possible duplicates` | `Possíveis duplicatas` |
| Section subtitle | `Imported rows with the same account, date and amount as a stored transaction were not saved. Decide what each one is.` | `Linhas importadas com a mesma conta, data e valor de uma transação já salva não foram gravadas. Diga o que cada uma é.` |
| New-side label | `New (from the import)` | `Nova (da importação)` |
| Existing-side label | `Existing` | `Existente` |
| New-side file line | `File:` | `Arquivo:` |
| Existing-side category | `Category:` | `Categoria:` |
| Existing-side import | `Import:` | `Importação:` |
| Replace button | `Real` | `É a mesma` (primary style, first) |
| Keep-separate button | `Separate charge` | `É outra` |
| Discard button | `Duplicate` | removed |
| Empty state `#pending-empty` | `No possible duplicates to review.` | `Nenhuma possível duplicata para revisar.` |
| Import preview counter | `Possible duplicates (need review)` | `Possíveis duplicatas (para revisar)` |

DOM ids and `data-role`s stay: `#possible-duplicates`, `#pending-summary`, `#pending-empty`,
`#preview-pending-count`, `data-role="resolve-replace"`, `data-role="resolve-keep-separate"`.
`data-role="resolve-discard"` no longer exists. The `#pending-summary` href stays
`#possible-duplicates`.

Mock: [`docs/tasks/CL-104-mock.html`](CL-104-mock.html) — the card today vs. after, the empty
state, the banner and the preview counter.

## Approach

```mermaid
flowchart TD
  A["Operator clicks a button on a pending row"] --> B{"Matched transaction still exists?"}
  B -- no --> S["Insert as its own transaction (unchanged orphan rule)"]
  B -- yes --> C{"Button"}
  C -- "É a mesma" --> D{"Row fingerprint already stored?"}
  D -- no --> R["Stored transaction takes the imported data; balances rebuilt; row deleted"]
  D -- yes --> X["Row deleted; no transaction changes"]
  C -- "É outra" --> E{"Row fingerprint already stored?"}
  E -- no --> K["Inserted as a new transaction; balances rebuilt; row deleted"]
  E -- yes --> F["Flash 'Essa linha já foi importada.'; row kept"]
```

Files touched:

- `lib/cash_lens/transactions.ex` — `resolve_pending_row/3` accepts only `:replace` and
  `:keep_separate`; the `:discard` clause goes; `:replace` on a row whose fingerprint is already
  stored deletes the row and returns `{:ok, nil}` instead of `{:error, :already_imported}`; the
  `@doc` lists the two actions and the new rule.
- `lib/cash_lens/transactions/pending_import_row.ex` — moduledoc names the two resolutions only
  (if it mentions discarding).
- `lib/cash_lens_web/live/import_live/index.ex` — `@pending_actions` drops `"discard"`; the card
  renders the two buttons ("É a mesma" primary, then "É outra"); every string in the table above
  is translated; the banner pluralizes as described.
- `AGENTS.md` — the "Possible duplicate (pending import row)" glossary entry describes the two
  actions (no `:discard`) and the already-stored rule.
- `docs/behavior.md` — the registry line below.
- `test/cash_lens/transactions_pending_rows_test.exs` — the `:discard` test becomes an
  "`:discard` is rejected as an invalid action and keeps the row" test; the "`:replace` with a
  fingerprint already stored" test asserts the new outcome (`{:ok, nil}`, pending row gone, both
  transactions unchanged, transaction count unchanged); the orphan test and the not-found test use
  `:replace` instead of `:discard`; the tenancy loop iterates `[:replace, :keep_separate]`.
- `test/cash_lens_web/live/import_live_pending_test.exs` — the "Duplicate drops the row" test is
  replaced by one asserting no `[data-role=resolve-discard]` exists and the two buttons read
  "É a mesma" / "É outra"; "Real…" and "Separate charge…" tests are renamed after the new labels;
  every `resolve-discard` click becomes `resolve-replace`; banner/title assertions use the pt-BR
  text; a new test asserts a re-import of the same file after "É a mesma" parks no new pending
  row; a new test asserts the empty state reads "Nenhuma possível duplicata para revisar.".

Test criteria: `mix test test/cash_lens/transactions_pending_rows_test.exs
test/cash_lens_web/live/import_live_pending_test.exs` passes, and `mix precommit` (or the
project's format/credo/test gate) is green.

## Behavior changes

- changed: Imports and parsers — The import screen uploads files and reviews pending duplicate rows in pt-BR, each resolved with "É a mesma" (the imported row replaces the stored one, so re-importing does not flag it again) or "É outra" (inserted as its own transaction); its warning banner shows the user's total pending rows from the database and stays until the last one is resolved. (`lib/cash_lens_web/live/import_live/index.ex`) (CL-104)
- added: Transactions — `Transactions.resolve_pending_row/3` accepts only `:replace` and `:keep_separate`; `:replace` on a row whose fingerprint is already stored just removes the row. (`lib/cash_lens/transactions.ex`) (CL-104)

## Acceptance Criteria

- [ ] **AC-1** — Each possible-duplicate card on `/imports` offers exactly two choices, "É a mesma" and "É outra"; there is no "Duplicate"/discard option.
- [ ] **AC-2** — "É a mesma" makes the stored transaction take the imported data (keeping its category and links), so re-importing the same file does not flag that line again.
- [ ] **AC-3** — "É outra" creates a separate transaction from the imported line.
- [ ] **AC-4** — A pending row whose line is already stored can still be cleared with "É a mesma", so no row is stuck in the review.
- [ ] **AC-5** — Every text of the review section, its warning banner and the import-preview counter is in pt-BR.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `import_live_pending_test.exs`: a pending row renders `[data-role=resolve-replace]` reading "É a mesma" and `[data-role=resolve-keep-separate]` reading "É outra", and no `[data-role=resolve-discard]`.
- [ ] **TC-2** → AC-1 — `transactions_pending_rows_test.exs`: `resolve_pending_row(user, id, :discard)` returns `{:error, :invalid_action}` and the pending row still exists.
- [ ] **TC-3** → AC-2 — `import_live_pending_test.exs`: clicking "É a mesma" updates the stored description and keeps its category, with one transaction in total; the existing `:replace` context test still passes.
- [ ] **TC-4** → AC-2 — `import_live_pending_test.exs`: after "É a mesma", importing the same file again leaves `PendingImportRow` count at 0.
- [ ] **TC-5** → AC-3 — `import_live_pending_test.exs`: clicking "É outra" leaves two transactions and no pending row; the `:keep_separate` context tests still pass.
- [ ] **TC-6** → AC-4 — `transactions_pending_rows_test.exs`: `:replace` on a row whose fingerprint belongs to another stored transaction returns `{:ok, nil}`, deletes the pending row, and leaves both transactions unchanged.
- [ ] **TC-7** → AC-5 — `import_live_pending_test.exs`: the page shows "Possíveis duplicatas", the banner reads "2 possíveis duplicatas para revisar" (and "1 possível duplicata para revisar" for one row), the empty state reads "Nenhuma possível duplicata para revisar.", and `index.ex` no longer contains any of the English strings in the Scope table.

## Expected Results

- [ ] A pending row on `/imports` shows exactly two buttons, "É a mesma" and "É outra", and no `[data-role=resolve-discard]`.
- [ ] `Transactions.resolve_pending_row/3` returns `{:error, :invalid_action}` for `:discard`.
- [ ] After "É a mesma", re-importing the same file parks no new pending row.
- [ ] "É outra" inserts the imported line as a second transaction and removes the pending row.
- [ ] `:replace` on a row whose fingerprint is already stored returns `{:ok, nil}` and removes the row without changing any transaction.
- [ ] The review section, banner, empty state and preview counter show only the pt-BR strings listed in the spec.
- [ ] `test/cash_lens/transactions_pending_rows_test.exs` and `test/cash_lens_web/live/import_live_pending_test.exs` pass.

## Out of Scope

- Changing which rows the importer parks, or the orphan rule.
- Translating other English text on `/imports` outside the possible-duplicates review.
- A migration or any data clean-up of already-parked rows.
