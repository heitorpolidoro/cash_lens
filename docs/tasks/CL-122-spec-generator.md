# CL-122 — Spec Generator Report

## Summary

Authored the implementation spec (`docs/tasks/CL-122-spec.md`) and interactive HTML mockup (`docs/tasks/CL-122-mock.html`) for CL-122 (*Prompt to reactivate a closed account during statement import*, Part 4 of CL-116).

## Findings & Design Decisions

1. **Silent exclusion in `CashLens.Imports`**:
   - `CashLens.Imports.candidate_accounts/2` calls `Accounts.list_accounts(user)` (which already includes closed accounts by default via `include_closed: true`), then filters with `importable_for?/2`.
   - `importable_for?/2` currently checks `account.accepts_import and not account.is_closed and extension in Ingestor.expected_extensions(account.parser_type)`. Removing `not account.is_closed` makes closed importable accounts selectable and detectable while preserving exclusions for `accepts_import: false` and mismatched parser extensions.
   - `Imports.account_for_entry/2` (monitored folder path) delegates to `Accounts.find_accounts_by_bank_and_name/3`, which already returns closed accounts.

2. **Unified interception in `ImportLive.Index`**:
   - Both statement import paths (dropped/uploaded file `source: :drop` and monitored folder `source: :folder`) converge on `handle_event("confirm_import", _params, socket)`.
   - Checking the target account's `is_closed` flag at `"confirm_import"` covers both flows consistently while keeping dry-run previews read-only.
   - Because `core_components.ex`'s `<.modal>` binds `phx-window-keydown` on Escape and renders a full-screen DaisyUI backdrop, `#inspect-drawer` and `#reactivate-account-modal` are rendered mutually exclusively (`:if={@inspect && is_nil(@reactivate_prompt)}` vs `:if={@inspect && @reactivate_prompt}`), preventing double-Escape or stacked-backdrop bugs.

3. **Safety ordering on confirmation**:
   - On `"confirm_reactivate_import"`, the staged/folder file's SHA-256 hash is verified against `inspection.hash` before calling `Accounts.update_account(user, account, %{is_closed: false})`, so a vanished or modified file never leaves an account reactivated without importing.
   - On `"cancel_reactivate_import"`, `@reactivate_prompt` and `@inspect` are cleared and any staged drop directory is cleaned up via `discard_drop/1`, leaving `is_closed: true` and writing zero transactions or import records.

4. **Behavior registry**:
   - Checked `Accounts` and `Imports and parsers` areas via `node scripts/behavior.js area`. No existing lines are contradicted; added one new line under `Imports and parsers`.

5. **Operator results & estimation**:
   - Preserved all 5 operator `expected_results` with a coverage table in `## Operator Results Coverage` and linked product ACs (`AC-1`..`AC-5`) to technical criteria (`TC-1`..`TC-6`).
   - Estimated at **2 story points** (~300–400 lines across 4 files: `imports.ex`, `import_live/index.ex`, and their two test suites).

## Artifacts Written

- `docs/tasks/CL-122-spec.md`
- `docs/tasks/CL-122-mock.html`
- `docs/tasks/CL-122-spec-generator.md`
