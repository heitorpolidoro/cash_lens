# CL-119 — Require zero balance to close an account and warn on existing non-zero closed accounts

## Scope

This task enforces a zero-balance requirement when closing (archiving) an account and surfaces a visible warning on `/accounts` for any account that is already closed with a non-zero current balance.

Included:
- Validating in `CashLens.Accounts.update_account/3` that transitioning an account to `is_closed: true` fails with an error changeset on `:is_closed` unless the account's effective current balance is zero.
- Computing current balance from the `final_balance` of the account's latest `Balance` row (via `CashLens.Accounting.get_latest_balance_for_account/2`), falling back to `account.balance` when no `Balance` row exists, and accounting for any simultaneous `:balance` change in the same `update_account/3` call.
- Displaying the `:is_closed` validation error in `CashLensWeb.AccountLive.FormComponent` when submitting the edit modal with `Conta encerrada?` checked on a non-zero account.
- Handling `{:error, %Ecto.Changeset{}}` in `CashLensWeb.AccountLive.Index` `toggle_archive` so the account remains open and an error flash is shown (instead of the generic `"Conta não encontrada."` fallback).
- Rendering a visible warning on `/accounts` (`AccountLive.Index`) whenever any already-closed account (excluding `is_order_ledger` accounts) has a non-zero current balance, both as a page-level alert banner (visible regardless of `show_closed`) and on the closed account's card when `show_closed` is enabled, while omitting the warning for closed accounts with a zero balance.
- Updating existing tests that previously closed non-zero accounts via `Accounts.update_account/3`, `toggle_archive`, or the edit modal so they use zero-balance accounts where closing is expected to succeed.

Excluded:
- Automatically zeroing out balances, creating adjustment transactions, or blocking `Accounts.create_account/2` when `is_closed: true` is passed directly in fixtures/imports.
- Changing how closed accounts are excluded from totals or balance rebuilds (handled separately).

## Approach

### Behavior

1. **Zero-balance check on close (`CashLens.Accounts.update_account/3`)**:
   - Build the `Account.changeset(account, attrs)` as today.
   - Only when the account is transitioning to closed (`not account.is_closed` and `Ecto.Changeset.get_change(changeset, :is_closed) == true`), determine the effective current balance:
     - Look up `CashLens.Accounting.get_latest_balance_for_account(user, account.id)`.
     - Use `latest_balance.final_balance` if a balance row exists, or `account.balance` if none exists.
     - If `:balance` (the initial balance) is also changed in the same changeset (for example, when `FormComponent` adjusts `Saldo Atual (Ajustar)` and checks `Conta encerrada?` in the same submit), add the delta (`new_initial - account.balance`) to that current balance.
   - Compare with `Decimal.equal?(effective_current_balance, Decimal.new(0))`.
   - If non-zero, add an error on `:is_closed` (e.g., `"não é possível encerrar uma conta com saldo diferente de zero"`). `Repo.update(changeset)` will then return `{:error, changeset}` without writing to the database.
   - Open accounts (`is_closed: false`, whether created or updated with a zero or non-zero balance), reopening a closed account (`is_closed: false`), and editing other fields on an already-closed account without changing `is_closed` remain unrestricted.

2. **Edit modal error display (`CashLensWeb.AccountLive.FormComponent`)**:
   - `FormComponent.save_account(:edit)` already calls `Accounts.update_account/3` and assigns `to_form(changeset)` on `{:error, %Ecto.Changeset{}}`.
   - Because `CoreComponents.input` for `type="checkbox"` renders `<.error :for={msg <- @errors}>`, adding the error to `:is_closed` keeps the modal open, keeps the account open in the database, and displays the error message directly beneath `Conta encerrada?`.

3. **Archive toggle error handling (`CashLensWeb.AccountLive.Index`)**:
   - Update `handle_event("toggle_archive", %{"id" => id}, socket)` so `{:error, %Ecto.Changeset{}}` from `Accounts.update_account/3` is handled separately from `:error` / `{:error, :not_found}`.
   - On changeset failure, keep the account open and put an error flash (e.g., `"Não é possível encerrar uma conta com saldo diferente de zero."`) instead of `"Conta não encontrada."`.

4. **Warning for existing non-zero closed accounts (`CashLensWeb.AccountLive.Index`)**:
   - In `load_accounts/1`, inspect all non-order-ledger closed accounts for the user (`Accounts.list_accounts(user)` filtered to `is_closed and not is_order_ledger`) and collect those whose current balance (from `@current_balances`, falling back to `account.balance`) is not `Decimal.equal?` to `Decimal.new(0)`.
   - Assign `@closed_nonzero_accounts` and render a visible warning banner (`#closed-nonzero-warning`, `role="alert"`) on `/accounts` whenever `@closed_nonzero_accounts` is non-empty—even when `show_closed` is `false`—listing each affected account's name, formatted current balance, and an edit link (`~p"/accounts/#{account.id}/edit"`) so the user can fix it.
   - Additionally, when `show_closed` is `true`, render a warning indicator on the closed account card (both bank/investment cards and credit-card cards) if its current balance is non-zero.
   - Do not render either warning for closed accounts whose current balance is zero.

Interactive mockup: `docs/tasks/CL-119-mock.html`.

### Files Touched

- `lib/cash_lens/accounts.ex` — add zero-balance validation on closing in `update_account/3`.
- `lib/cash_lens_web/live/account_live/index.ex` — handle `{:error, %Ecto.Changeset{}}` in `toggle_archive`, compute `@closed_nonzero_accounts` in `load_accounts/1`, and render the page-level and card-level warnings.
- `test/cash_lens/accounts_test.exs` — add unit tests for closing zero-balance vs non-zero-balance accounts (both with and without `Balance` rows) and creating/updating open zero-balance accounts.
- `test/cash_lens_web/live/account_live_test.exs` — update existing archive/close tests to use zero-balance accounts where closing should succeed, and add LiveView tests for modal error, `toggle_archive` error flash, and the non-zero closed account warning.
- `test/cash_lens_web/live/account_links_live_test.exs` and `test/cash_lens/accounting_test.exs` — update existing test setup/cases that call `Accounts.update_account(..., %{is_closed: true})` on non-zero accounts so they either use zero-balance accounts or create the closed account via fixture.

### Test Criteria

- `mix test test/cash_lens/accounts_test.exs` verifies `update_account/3` rejects closing non-zero accounts (both via `Balance.final_balance` and via `account.balance` fallback), allows closing zero-balance accounts, and allows creating/updating open zero-balance accounts.
- `mix test test/cash_lens_web/live/account_live_test.exs` verifies `FormComponent` error rendering, `toggle_archive` error flash, and `/accounts` warning visibility for closed non-zero accounts vs absence for closed zero-balance accounts.
- `mix quality_check` passes with zero warnings, formatting issues, Credo issues, or test regressions.

## Behavior changes

- added: Accounts — Closing an account requires a zero current balance, and already-closed accounts with a non-zero balance show a warning on /accounts. (CL-119)

## Acceptance Criteria

- [ ] **AC-1** — Attempting to close an account whose current balance is non-zero fails at the context level, while closing a zero-balance account and creating/updating open zero-balance accounts succeed.
- [ ] **AC-2** — Attempting to close a non-zero account from the account edit modal or the archive toggle on `/accounts` keeps the account open and shows a clear error message.
- [ ] **AC-3** — Visiting `/accounts` displays a visible warning for any already-closed account that has a non-zero current balance, and shows no warning for closed accounts with a zero balance.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `test/cash_lens/accounts_test.exs` asserts `Accounts.update_account/3` returns `{:error, %Ecto.Changeset{}}` with an error on `:is_closed` when setting `is_closed: true` on an account whose latest `Balance.final_balance` (or `account.balance` when no balance row exists) is non-zero.
- [ ] **TC-2** → AC-1 — `test/cash_lens/accounts_test.exs` asserts `Accounts.update_account/3` returns `{:ok, %Account{is_closed: true}}` when setting `is_closed: true` on an account whose current balance is zero (`Decimal.new("0")` / `Decimal.new("0.00")`), and `create_account/2` / `update_account/3` succeed for open accounts (`is_closed: false`) with a zero balance.
- [ ] **TC-3** → AC-2 — `test/cash_lens_web/live/account_live_test.exs` asserts submitting `#account-form` in `AccountLive.FormComponent` with `is_closed: true` on a non-zero account keeps `is_closed: false` in the database and renders the error message in the modal.
- [ ] **TC-4** → AC-2 — `test/cash_lens_web/live/account_live_test.exs` asserts clicking `toggle_archive` on `AccountLive.Index` for a non-zero account keeps `is_closed: false` in the database and displays an error flash message.
- [ ] **TC-5** → AC-3 — `test/cash_lens_web/live/account_live_test.exs` asserts `GET` / `live(conn, ~p"/accounts")` renders `#closed-nonzero-warning` naming the already-closed non-zero account and omits that warning when closed accounts have a zero balance.

## Expected Results

- [ ] `Accounts.update_account/3` returns an error changeset when setting `is_closed: true` on an account whose current balance (`final_balance` of its latest balance row, or initial balance when no balance row exists) is non-zero.
- [ ] `Accounts.update_account/3` succeeds when setting `is_closed: true` on an account whose current balance is zero.
- [ ] `Accounts.update_account/3` allows creating and updating open accounts (`is_closed: false`) with a zero balance without error.
- [ ] Submitting `AccountLive.FormComponent` with `Conta encerrada` checked on an account with a non-zero balance keeps the account open and renders a clear error message.
- [ ] Triggering `toggle_archive` on `AccountLive.Index` for an account with a non-zero balance keeps the account open and displays a clear error flash or message.
- [ ] Visiting `/accounts` when an already-closed account has a non-zero current balance renders a visible warning for that account, and does not render that warning for closed accounts with a zero balance.

## Out of Scope

- Automatically creating adjustment transactions to zero out an account before closing.
- Modifying `Accounts.create_account/2` to forbid creating an already-closed account with a non-zero balance.
