# CL-122 — Prompt to reactivate a closed account during statement import

## Scope

Part 4 of CL-116. This task makes closed (`is_closed: true`) accounts eligible for statement import in `CashLens.Imports` and adds a reactivation confirmation modal in `CashLensWeb.ImportLive.Index` before executing an import that targets a closed account.

Included:
- Removing the silent `not account.is_closed` exclusion from `CashLens.Imports.importable_for?/2` so `CashLens.Imports.candidate_accounts/2` returns closed accounts whose `accepts_import` is `true` and whose `parser_type` matches the detected file extension family.
- Marking closed accounts visually in the drop account selector and inspection drawer on `/imports`.
- Intercepting `"confirm_import"` in `ImportLive.Index` (for both monitored-folder and dropped-file imports) when the target account is closed, displaying a confirmation modal asking whether to reactivate the account before importing.
- Reactivating the account (`is_closed: false`) and executing the import when the operator confirms, or aborting the import (leaving `is_closed: true` and importing no transactions) when the operator cancels.
- Preserving the existing direct-import flow with no reactivation modal when the target account is open (`is_closed: false`).

Not included:
- Enforcing zero-balance rules on account closure, unifying closed-account balance/forecast calculations, or prompting for reactivation on manual transaction/transfer/balance edits (other parts of CL-116).
- Changing CLI/mix import tasks (`mix cash_lens.import`, `CashLens.Parsers.DirectoryImporter`) or Mercado Livre order-ledger imports.
- Automatically re-closing an account after an import finishes.

## Approach

### Flow

```mermaid
flowchart TD
  A["Operator clicks Confirmar importação"] --> B{"Target account is_closed?"}
  B -- "No" --> C["Execute import directly"]
  B -- "Yes" --> D["Hide inspect drawer; open reactivation modal"]
  D --> E{"Operator choice"}
  E -- "Cancelar / Escape" --> F["Abort import; discard drop; account stays closed"]
  E -- "Sim, reativar e importar" --> G{"Staged/folder file hash matches preview?"}
  G -- "No / Missing" --> H["Refuse or refresh preview; account stays closed"]
  G -- "Yes" --> I["Set is_closed: false via Accounts.update_account/3"]
  I --> J["Execute import with reactivated account"]
```

### Behavior

1. **Candidate account eligibility (`CashLens.Imports`)**
   - `importable_for?/2` checks only `account.accepts_import` and `extension in Ingestor.expected_extensions(account.parser_type)`, dropping `and not account.is_closed`.
   - `candidate_accounts/2` continues to call `Accounts.list_accounts(user)` (which includes closed accounts by default), filter with `importable_for?/2`, sort by `{bank, name}`, and place exact `parser_type` matches before extension-family matches.
   - Accounts with `accepts_import: false` or an incompatible `parser_type` remain excluded whether open or closed.
   - `preselect_account/2` operates unchanged on the returned candidates, so a closed account that is the unique candidate, unique exact parser match, or unique bank match is pre-selected.

2. **Visual cues in `ImportLive.Index`**
   - In the drop account `<select>` (`#drop-account`), `account_option_label/1` appends `" — encerrada"` for accounts with `is_closed: true` while keeping open account labels unchanged.
   - In the inspection drawer (`#inspect-drawer`), when the target account is closed, an `"Encerrada"` badge is rendered alongside the account identifier so the operator sees the closed state during dry-run preview.
   - Dry-run preview (`inspect`, `open_drop`, `select_drop_account`) remains strictly read-only and never modifies `is_closed`.

3. **Reactivation confirmation modal (`ImportLive.Index`)**
   - `ImportLive.Index` tracks a `@reactivate_prompt` assign (initialized to `nil`, cleared on `inspect`, `close_inspect`, `clear_drop`, new drop upload, `cancel_reactivate_import`, and after `confirm_reactivate_import`).
   - On `"confirm_import"`, if `inspection.summary` is present, reload the target account with `CashLens.Accounts.get_account!/2` (or check the target account's current `is_closed` state scoped to `current_user`) before running the import:
     - If `is_closed == false`, proceed directly to the existing `confirm_import/2` path with no reactivation modal.
     - If `is_closed == true`, assign `@reactivate_prompt` to the target account without running the import.
   - To avoid stacking two `<.modal>` instances (which share `phx-window-keydown` Escape handling and DaisyUI backdrops), `#inspect-drawer` renders only when `@inspect && is_nil(@reactivate_prompt)`, and `#reactivate-account-modal` renders when `@inspect && @reactivate_prompt`.
   - `#reactivate-account-modal` uses `<.modal id="reactivate-account-modal" show on_cancel={JS.push("cancel_reactivate_import")}>` with pt-BR copy naming the target account (`bank · name`):
     - Heading: `"Reativar conta encerrada?"`
     - Body: `"A conta <bank> · <name> está encerrada. Deseja reativá-la para importar o extrato?"`
     - Confirm button (`id="confirm-reactivate-import"`, `data-modal-default`, `phx-click="confirm_reactivate_import"`): `"Sim, reativar e importar"`
     - Cancel button (`id="cancel-reactivate-import"`, `phx-click="cancel_reactivate_import"`): `"Cancelar"`
   - On `"confirm_reactivate_import"`:
     - Verify the file on disk still matches `inspection.hash` before mutating the account (using the same stale/missing-file handling as `confirm_import/2` and `confirm_drop/2`). If the file is missing or changed, clear `@reactivate_prompt`, leave `is_closed: true`, and handle the stale/missing file as before.
     - Otherwise, call `CashLens.Accounts.update_account(current_user, account, %{is_closed: false})`.
     - If reactivation succeeds, clear `@reactivate_prompt` and execute the real import (`run_real_import/3` for `:folder`, `run_drop_import/3` for `:drop`) with the updated account, refreshing the scan, history, and pending counts and showing the normal import flash.
     - If reactivation returns `{:error, _reason}`, clear `@reactivate_prompt`, leave the import unexecuted, and set an error flash.
   - On `"cancel_reactivate_import"`:
     - Clear `@reactivate_prompt` and `@inspect`, and discard any staged drop (`discard_drop/1`).
     - Leave the account with `is_closed: true`, import zero transactions, and write no `imported_files` or `import_runs` row.

### Files Touched

- `lib/cash_lens/imports.ex` — Remove `not account.is_closed` from `importable_for?/2` and update `candidate_accounts/2` docs to state that closed importable accounts are included.
- `lib/cash_lens_web/live/import_live/index.ex` — Alias `CashLens.Accounts`, add `@reactivate_prompt` state and `#reactivate-account-modal`, append closed indicator to option/drawer labels, intercept `"confirm_import"` for closed accounts, and add `"confirm_reactivate_import"` and `"cancel_reactivate_import"` handlers.
- `test/cash_lens/imports_test.exs` — Add unit tests covering `candidate_accounts/2` with closed importable accounts, closed non-importable (`accepts_import: false`) accounts, and closed accounts with mismatched parser extensions.
- `test/cash_lens_web/live/import_live_test.exs` — Add LiveView tests covering dropped-file and monitored-folder imports targeting closed accounts (prompt displayed, confirm reactivates and imports, cancel aborts and leaves account closed, stale file leaves account closed) and open accounts (no prompt displayed).

### Interactive Mockup

See `docs/tasks/CL-122-mock.html` for an interactive prototype of the drop selector, closed-account inspection drawer, and reactivation confirmation modal across both confirm and cancel paths.

### Test Criteria

- `test/cash_lens/imports_test.exs`: `candidate_accounts/2` includes a closed account with `accepts_import: true` and matching extension, still excludes a closed account with `accepts_import: false` or incompatible `parser_type`, and ranks exact parser matches ahead of family matches.
- `test/cash_lens_web/live/import_live_test.exs`:
  - Dropped-file import targeting a closed account lists the account in `#drop-account` (with `"encerrada"` indicator), opens `#reactivate-account-modal` when `#confirm-import` is clicked, and does not yet import transactions or flip `is_closed`.
  - Monitored-folder import targeting a closed account opens `#reactivate-account-modal` when `#confirm-import` is clicked.
  - Clicking `#confirm-reactivate-import` updates the account to `is_closed: false`, imports the statement's transactions, records the `import_runs` and `imported_files` rows, and closes the modal.
  - Clicking `#cancel-reactivate-import` closes the modal, discards staged drop files, leaves the account with `is_closed: true`, and imports zero transactions (no `import_runs` or `imported_files` row written).
  - If the file changed on disk between preview and clicking `#confirm-reactivate-import`, the account remains `is_closed: true` and no transactions are imported.
  - Confirming an import for an open account (`is_closed: false`) does not render `#reactivate-account-modal` and imports immediately.

## Behavior changes

- added: Imports and parsers — Closed importable accounts remain selectable during statement import, and confirming an import targeting a closed account prompts to reactivate it before running the import. (CL-122)

## Acceptance Criteria

- [ ] **AC-1** — Closed accounts that accept imports remain selectable and detectable as candidate accounts when uploading or importing statements.
- [ ] **AC-2** — Attempting to confirm a statement import (via file upload or monitored folder) for a closed account opens a confirmation modal asking whether to reactivate the account before importing.
- [ ] **AC-3** — Confirming reactivation reactivates the account and completes the statement import.
- [ ] **AC-4** — Canceling the reactivation modal aborts the import, leaves the account closed, and writes no transactions or import records.
- [ ] **AC-5** — Importing a statement for an open account proceeds immediately without showing the reactivation modal.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `test/cash_lens/imports_test.exs` verifies `CashLens.Imports.candidate_accounts/2` (via `importable_for?/2`) returns closed accounts with `accepts_import: true` and a matching extension while still excluding accounts with `accepts_import: false` or an incompatible parser extension.
- [ ] **TC-2** → AC-2 — `test/cash_lens_web/live/import_live_test.exs` verifies that clicking `#confirm-import` for a closed account (both dropped file and monitored folder) hides `#inspect-drawer`, renders `#reactivate-account-modal` naming the target account, and leaves `is_closed: true` and zero new transactions until confirmed.
- [ ] **TC-3** → AC-3 — `test/cash_lens_web/live/import_live_test.exs` verifies that clicking `#confirm-reactivate-import` persists `is_closed: false` on the target account, executes the import (persisting transactions, `imported_files`, and `import_runs`), and closes the modal.
- [ ] **TC-4** → AC-4 — `test/cash_lens_web/live/import_live_test.exs` verifies that clicking `#cancel-reactivate-import` closes the modal, cleans up any staged drop, leaves `is_closed: true` on the target account, and inserts zero transactions, `imported_files`, or `import_runs` rows.
- [ ] **TC-5** → AC-4 — `test/cash_lens_web/live/import_live_test.exs` verifies that if the file changed on disk before `#confirm-reactivate-import`, the import is aborted/refreshed and the target account remains `is_closed: true`.
- [ ] **TC-6** → AC-5 — `test/cash_lens_web/live/import_live_test.exs` verifies that clicking `#confirm-import` for an open account (`is_closed: false`) never renders `#reactivate-account-modal` and imports the statement immediately.

## Operator Results Coverage

| Original Operator Result | Spec Section | Covered By Expected Result |
|---|---|---|
| `CashLens.Imports.candidate_accounts/2 and CashLens.Imports.importable_for?/2 include closed importable accounts instead of silently excluding them.` | Approach §1, TC-1 | ER-1 |
| `When a statement upload or import action in ImportLive.Index targets a closed account, the UI prompts the user with a confirmation modal asking whether to reactivate the account before running the import.` | Approach §3, TC-2 | ER-2 |
| `Confirming reactivation in ImportLive.Index sets is_closed: false on the target account and proceeds with executing the statement import.` | Approach §3, TC-3 | ER-3 |
| `Canceling the reactivation prompt in ImportLive.Index aborts the import and leaves the account with is_closed: true and no new transactions imported.` | Approach §3, TC-4, TC-5 | ER-4 |
| `Importing a statement for an open account in ImportLive.Index proceeds normally without showing the reactivation prompt.` | Approach §3, TC-6 | ER-5 |

## Expected Results

- [ ] `CashLens.Imports.candidate_accounts/2` (via `importable_for?/2`) returns closed accounts with `accepts_import: true` and matching extension instead of silently excluding them, while continuing to exclude non-importable or incompatible accounts.
- [ ] Clicking `#confirm-import` in `ImportLive.Index` for a closed account (from either a dropped file or a monitored folder) displays `#reactivate-account-modal` asking whether to reactivate the account before running the import.
- [ ] Clicking `#confirm-reactivate-import` in `ImportLive.Index` sets `is_closed: false` on the target account and executes the statement import, persisting the new transactions and import history.
- [ ] Clicking `#cancel-reactivate-import` in `ImportLive.Index` aborts the import, closes the modal, leaves the target account with `is_closed: true`, and imports zero transactions.
- [ ] Clicking `#confirm-import` in `ImportLive.Index` for an open account (`is_closed: false`) executes the statement import immediately without rendering `#reactivate-account-modal`.

## Out of Scope

- Zero-balance validation when closing an account (CL-116 Part 1).
- Unifying balance/dashboard/forecast calculations across open and closed accounts (CL-116 Part 2).
- Reactivation prompts for manual transaction, transfer, or balance edits (CL-116 Part 3).
- CLI/mix tasks (`mix cash_lens.import`, `DirectoryImporter`) and Mercado Livre order-ledger imports.
