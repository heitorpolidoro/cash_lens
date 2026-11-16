VERDICT: APPROVED

## Blocking Findings
None.

## Suggestions
None.

## Review Notes

### Summary of Reviewed Changes
Reviewed 9 files (`524 insertions(+), 77 deletions(-)` across `master...HEAD`, including `174 insertions(+), 60 deletions(-)` in `lib/`, `test/`, `AGENTS.md`, and `docs/behavior.md`):

- `lib/cash_lens/transactions.ex`:
  - `resolve_pending_row/3` now accepts only `:replace` and `:keep_separate`; `:discard` returns `{:error, :invalid_action}`.
  - `resolve_pending/4` for `:replace` checks `fingerprint_taken?(user, row.fingerprint)` and, when true, deletes the `PendingImportRow` and returns `{:ok, nil}` without altering any stored transaction.
- `lib/cash_lens/transactions/pending_import_row.ex`:
  - Updated `@moduledoc` to describe only `:replace` and `:keep_separate`.
- `lib/cash_lens_web/live/import_live/index.ex`:
  - Removed `"discard"` from `@pending_actions` and removed the `data-role="resolve-discard"` button from the pending row template.
  - Translated all strings in the possible-duplicates review section, `#pending-summary` warning banner (with singular/plural `pending_summary/1`), `#pending-empty` empty state, and `#preview-pending-count` label to pt-BR as specified in `docs/tasks/CL-104-spec.md`.
- `docs/behavior.md` & `AGENTS.md`:
  - Updated behavior registry entries (`CL-104`) and glossary entry for possible duplicates to match `## Behavior changes` in `docs/tasks/CL-104-spec.md`.
- `test/cash_lens/transactions_pending_rows_test.exs` & `test/cash_lens_web/live/import_live_pending_test.exs`:
  - All technical criteria (TC-1 through TC-7) are covered by unit and LiveView tests.
  - `mix test test/cash_lens/transactions_pending_rows_test.exs test/cash_lens_web/live/import_live_pending_test.exs test/cash_lens/user_scoping_audit_test.exs`, `mix format --check-formatted`, and `mix credo --strict` all pass with zero issues.
