VERDICT: APPROVED

## Technical Criteria Checked
- [x] **TC-1** → AC-1 — verified via `mix test test/cash_lens/imports_test.exs` and code inspection of `CashLens.Imports.importable_for?/2`: `candidate_accounts/2` returns closed accounts with `accepts_import: true` and matching extension, excludes closed accounts with `accepts_import: false` or incompatible `parser_type`, ranks exact parser matches ahead of extension family regardless of `is_closed`, and pre-selects a closed unique candidate.
- [x] **TC-2** → AC-2 — verified via `mix test test/cash_lens_web/live/import_live_test.exs`: clicking `#confirm-import` for a closed account (both dropped file and monitored folder, as well as an account closed after preview opened) hides `#inspect-drawer`, renders `#reactivate-account-modal` naming the target account (`Banco do Brasil · Conta Corrente`), and leaves `is_closed: true` with zero new transactions, `imported_files`, or `import_runs`.
- [x] **TC-3** → AC-3 — verified via `mix test test/cash_lens_web/live/import_live_test.exs`: clicking `#confirm-reactivate-import` (both dropped file and monitored folder) persists `is_closed: false` on the target account, executes the import (persisting transactions, `imported_files`, and `import_runs`), closes `#reactivate-account-modal` and `#inspect-drawer`, cleans up the staged drop / marks folder row `synced`, and shows the import flash.
- [x] **TC-4** → AC-4 — verified via `mix test test/cash_lens_web/live/import_live_test.exs`: clicking `#cancel-reactivate-import` (and modal cancel event) closes `#reactivate-account-modal` and `#inspect-drawer`, cleans up any staged drop directory, leaves `is_closed: true` on the target account, and inserts zero transactions, `imported_files`, or `import_runs`.
- [x] **TC-5** → AC-4 — verified via `mix test test/cash_lens_web/live/import_live_test.exs`: when a monitored folder file changes on disk or a staged drop disappears before `#confirm-reactivate-import`, `check_file/1` runs before `Accounts.update_account/3`, aborting/refreshing the import, writing zero rows, and leaving the target account with `is_closed: true`.
- [x] **TC-6** → AC-5 — verified via `mix test test/cash_lens_web/live/import_live_test.exs`: clicking `#confirm-import` for an open account (`is_closed: false`) never renders `#reactivate-account-modal` and imports the statement immediately.

## Product Acceptance Criteria
- **AC-1** — PASS (TC-1)
- **AC-2** — PASS (TC-2)
- **AC-3** — PASS (TC-3)
- **AC-4** — PASS (TC-4, TC-5)
- **AC-5** — PASS (TC-6)

## Expected Results Checked
- [x] `CashLens.Imports.candidate_accounts/2` (via `importable_for?/2`) returns closed accounts with `accepts_import: true` and matching extension instead of silently excluding them, while continuing to exclude non-importable or incompatible accounts — verified via `mix test test/cash_lens/imports_test.exs` (all 5 new tests in `describe "candidate_accounts/2 and closed accounts (CL-122)"` passed).
- [x] Clicking `#confirm-import` in `ImportLive.Index` for a closed account (from either a dropped file or a monitored folder) displays `#reactivate-account-modal` asking whether to reactivate the account before running the import — verified via `mix test test/cash_lens_web/live/import_live_test.exs` (both drop and folder tests passed, plus closed-after-preview test and closed badges/option labels).
- [x] Clicking `#confirm-reactivate-import` in `ImportLive.Index` sets `is_closed: false` on the target account and executes the statement import, persisting the new transactions and import history — verified via `mix test test/cash_lens_web/live/import_live_test.exs` (both drop and folder confirmation tests passed).
- [x] Clicking `#cancel-reactivate-import` in `ImportLive.Index` aborts the import, closes the modal, leaves the target account with `is_closed: true`, and imports zero transactions — verified via `mix test test/cash_lens_web/live/import_live_test.exs` (both drop and folder cancel tests, plus stale/missing file tests before reactivation, passed).
- [x] Clicking `#confirm-import` in `ImportLive.Index` for an open account (`is_closed: false`) executes the statement import immediately without rendering `#reactivate-account-modal` — verified via `mix test test/cash_lens_web/live/import_live_test.exs` (passed).

## Exercised Verification Paths

```mermaid
flowchart TD
  A["Drop file or inspect folder file"] --> B{"Target account closed?"}
  B -- "No (is_closed: false)" --> C["Click #confirm-import: imports immediately, no modal (PASS)"]
  B -- "Yes (is_closed: true)" --> D["Click #confirm-import: hides #inspect-drawer, shows #reactivate-account-modal (PASS)"]
  D --> E["Click #cancel-reactivate-import: closes modal, cleans staging, stays closed, 0 rows (PASS)"]
  D --> F["Click #confirm-reactivate-import"]
  F --> G{"File hash valid on disk?"}
  G -- "Changed or missing" --> H["Aborts/refreshes preview, account stays closed, 0 rows (PASS)"]
  G -- "Valid" --> I["Sets is_closed: false, runs import, persists txns + history (PASS)"]
```

## Quality Checks & Test Suite
- `mix test test/cash_lens/imports_test.exs test/cash_lens_web/live/import_live_test.exs test/cash_lens_web/live/modal_default_action_test.exs` — **115 tests, 0 failures**.
- `mix compile --warnings-as-errors` — exited 0, no warnings.
- `mix format --check-formatted` — exited 0.
- `mix credo --strict` — 360 files, 4074 mods/funs, **0 issues**.
- Full `mix test` — **2773 tests, 2 failures, 5 excluded, 1 skipped**. Both failures are pre-existing date-coupled tests in `test/cash_lens_web/live/installment_live_test.exs` (lines 467 and 688) caused by the current system date (`2026-12-11` vs October 2026 fixture dates: `"Parcela 83 de 360"` vs `"Parcela 81 de 360"`, and a 10-installment financing starting `2026-01-15` that paid off in `out/26`). Unrelated to CL-122.

## Registry lines checked
Checked areas via `node scripts/behavior.js area "Imports and parsers"` and `node scripts/behavior.js area "Accounts"`:
- **Imports and parsers**:
  - Format detection, ingestor dispatch, Tauste PDF, `.account` marker, `DirectoryImporter`, deduplicated `imported_files`, `import_runs` history, `/imports` pending-duplicate review & sidebar badge, CLI import, Mercado Livre import/runner, per-user import isolation — all covered by the passing ExUnit suite (0 regressions).
  - New line added by CL-122: `Closed importable accounts remain selectable during statement import, and confirming an import targeting a closed account prompts to reactivate it before running the import. (lib/cash_lens_web/live/import_live/index.ex) (CL-122)` — verified against implementation and LiveView tests.
- **Accounts**:
  - Account cards/modals, `is_credit_card`/`is_order_ledger` scopes, account links, `/accounts/:id`, manual-mutation reactivation modal (CL-121), tenancy isolation, and zero-balance closure rule (CL-119) — all covered by the passing ExUnit suite (0 regressions).

## Registry file check
No `package.json` / `test:registry` script exists in this repository; manually verified that the single line added to `docs/behavior.md` by CL-122 is well-formed, matches `## Behavior changes` in `docs/tasks/CL-122-spec.md`, and references an existing file (`lib/cash_lens_web/live/import_live/index.ex`).

## Blocking Findings
None.

## Suggestions
- Pre-existing unrelated test fragility: `test/cash_lens_web/live/installment_live_test.exs:467` and `:688` hardcode `2026` fixture dates relative to `Date.utc_today()`, causing them to fail once the clock passes October 2026. Consider computing those fixture dates relative to `Date.utc_today()` in a separate task.
