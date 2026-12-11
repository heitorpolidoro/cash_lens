# CL-122 — Developer report

Verdict: DONE. Round 2 fix is commit `57cf4dd` on `meridian/CL-122`.

## Round 2 — review findings addressed

- Finding (TC-2..TC-6, `import_live_test.exs:1200` and `:1431`): `Accounts.update_account(user, account, %{is_closed: true})` returns `{:error, changeset}` because the CL-119 zero-balance-on-close rule (`accounts.ex:241`) refuses to close the fixture account, which has a non-zero balance. The rule landed after this branch's tests were written.
  - Fix: a `close_account!/1` test helper closes the account directly with `Repo.update_all` (it skips the changeset). A closed account that still holds a balance is a real state (legacy data), and the import flow has to handle it. The helper is used in the describe setup and in the "closed after the preview" test. An `Ecto.Changeset.change` on the stale struct would be a no-op, so the helper uses `update_all`.
  - Reopening (`is_closed: false`) still goes through `Accounts.update_account/3`, because the rule only checks a move *to* closed.
- Production code: unchanged.
- Results: `import_live_test.exs` + `imports_test.exs` give 109 tests, 0 failures. `mix format --check-formatted` is OK, and `mix credo --strict` reports no issues. The full suite gives 2745 tests with 2 failures, both `InstallmentLiveTest` date-dependent assertions that this task does not touch (see below).

## Round 1

## What was implemented

- `CashLens.Imports.importable_for?/2` no longer excludes `is_closed` accounts; `candidate_accounts/2` docs state closed importable accounts are included.
- `CashLensWeb.ImportLive.Index`:
  - `@reactivate_prompt` assign (nil on mount; cleared on new drop, `inspect`, `close_inspect`, `clear_drop`, `cancel_reactivate_import`, and at the start of `confirm_reactivate_import`).
  - `"confirm_import"` reloads the target account (`Accounts.get_account!/2`) — so an account closed after the preview opened is caught too. Closed → assigns the prompt, runs nothing. Open → existing import path.
  - `#inspect-drawer` renders only when `@inspect && is_nil(@reactivate_prompt)`; `#reactivate-account-modal` when `@inspect && @reactivate_prompt` (no stacked modals). Escape → `cancel_reactivate_import`.
  - `"confirm_reactivate_import"`: checks the file hash first (`check_file/1`); stale/missing reuses the pre-existing handling (folder: refreshed preview + "O arquivo mudou no disco."; drop: refused + staging discarded). Only then `Accounts.update_account(user, account, %{is_closed: false})`, then the real import (`run_real_import/3` / `run_drop_import/3`). Reactivation error → error flash, nothing imported.
  - `"cancel_reactivate_import"`: discards staged drop, clears `@inspect` and the prompt; writes nothing.
  - `account_option_label/1` appends `" — encerrada"`; `#inspect-closed-badge` ("Encerrada") in the drawer for a closed target.
  - Refactor: the hash check of `confirm_import/2` and `confirm_drop/2` merged into `check_file/1` + `file_problem/3` + `run_import/3` so both confirm paths share it; messages unchanged.
- `docs/behavior.md`: added the CL-122 line under "Imports and parsers".
- `test/cash_lens_web/live/modal_default_action_test.exs`: allowlist for `import_live/index.ex` raised 1 → 2 (spec mandates `data-modal-default` on `#confirm-reactivate-import`; it is non-destructive and the modal's single primary action). declared_files updated to include it and `docs/behavior.md`.

## Technical criteria

- TC-1 met — `imports_test.exs` "candidate_accounts/2 and closed accounts (CL-122)": closed + accepts_import + matching extension included; closed + `accepts_import: false` excluded; closed + `standard_ofx` excluded for CSV; exact parser (closed) ranked before family; closed unique candidate pre-selected.
- TC-2 met — LiveView tests for drop and folder: `#inspect-drawer` gone, `#reactivate-account-modal` names "Banco do Brasil · Conta Corrente", account still closed, counts unchanged. Plus "account closed after the preview is caught at confirm time".
- TC-3 met — drop and folder tests: account `is_closed: false`, transactions == previewed count, `import_runs` and `imported_files` rows, modal closed, success flash, staging cleaned.
- TC-4 met — cancel tests (drop via button, folder via the Escape event `cancel_reactivate_import`): modals closed, staged dirs empty, still closed, zero transactions/imported_files/import_runs/statements.
- TC-5 met — folder file rewritten before reactivation → "O arquivo mudou no disco.", still closed, nothing written, drawer re-shown with fresh preview; staged drop removed → refused, still closed, nothing written.
- TC-6 met — open account: `#confirm-import` imports immediately, `#reactivate-account-modal` never rendered.

## Expected results

All 5 met (ER-1 ↔ TC-1, ER-2 ↔ TC-2, ER-3 ↔ TC-3, ER-4 ↔ TC-4/TC-5, ER-5 ↔ TC-6).

## Tests / quality

- `imports_test.exs` + `imports_tenancy_test.exs`: 49 tests, 0 failures.
- `import_live_test.exs`: 67 tests, 0 failures (13 new).
- `mix compile --warnings-as-errors` ok, `mix format --check-formatted` ok, `mix credo --strict` no issues.
- Full suite: 2726 tests; after the allowlist fix the remaining failures are unrelated to this change:
  - `InstallmentLiveTest` ×2 — date-dependent assertions ("Parcela 83 de 360" vs expected 81; "FINANC AUTO" listing), fail in isolation too; touch no file of this task.
  - `CreditCards.MatcherTest`, `CreditCardsTest` (unlinked_card_payments), `UserOwnershipMigrationTest` ×3 — failed only in the full run, pass in isolation (flaky / ordering).
- Coverage: every new branch exercised (closed/open confirm, confirm/cancel, stale folder, missing drop, stray event). The `{:error, _}` reactivation branch is not covered by a test (hard to provoke `update_account` failure for a valid owned account).

## Suggestions (beyond this task)

- `InstallmentLiveTest` has two assertions tied to the current date; worth a task to pin the clock.
