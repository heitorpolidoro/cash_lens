# CL-121 — Prompt to reactivate a closed account when manual changes leave a non-zero balance

## Scope

This task covers prompting the user via a reusable confirmation modal whenever a manual mutation leaves one or more closed accounts (`is_closed: true`, non-order-ledger) with a non-zero current balance:

- Manual transaction create, edit (including moving a transaction between accounts), and delete in `TransactionLive.Index` / `TransactionLive.FormComponent`.
- Transfer linking and mirror/pair creation in `TransferLive.Index` (`confirm_pair`, `confirm_all`, `link_candidate`, `create_mirror`) and `TransactionLive.TransferLinkComponent` (`link_transfer`, `save_quick_transfer`).
- Balance adjustments in `BalanceLive.Index` (`apply_adjust` for both `:rendimento` and `:correcao`) and `AccountLive.Index` (`update_balance_with_income` and initial/current balance changes submitted through `AccountLive.FormComponent`).
- Confirming the modal reactivates the account (`is_closed: false`) and rebuilds its monthly balances; dismissing or canceling leaves `is_closed: true`.

This task does **not** cover blocking account closure when balance is non-zero (Part 1 of CL-116), aligning balance/forecast calculation scopes (Part 2 of CL-116), or prompting to reactivate closed accounts during file/statement imports (Part 4 of CL-116).

## Approach

### Behavior

1. **Detection (`CashLens.Accounts.closed_with_nonzero_balance/2`)**:
   - Accepts `%User{}` and a list of account IDs (nil values dropped, deduplicated).
   - Queries the user's own accounts matching those IDs where `is_closed == true` and `is_order_ledger == false`, scoped via `Ownership.scope/2`.
   - For each matching account, reads its current balance from `Accounting.get_latest_balance_for_account(user, account.id)` (`final_balance`), falling back to `account.balance || Decimal.new("0")` when no balance row exists.
   - Filters to accounts where `not Decimal.equal?(balance, Decimal.new("0"))` and returns a list of `%{account: %Account{}, balance: Decimal.t()}` entries.
   - Open accounts (`is_closed: false`), order-ledger accounts, another user's accounts, and closed accounts whose resulting balance is `0` are excluded.

2. **Reactivation (`CashLens.Accounts.reactivate_account/2`)**:
   - Accepts `%User{}` and an `account_id`.
   - Fetches the user-owned account (`Ownership.scope/2`), updates `is_closed: false` via `Accounts.update_account/3`, and then calls `Accounting.rebuild_account_balances(user, updated.id)` so the balance chain is rebuilt through the current month (rather than stopping at the newest transaction month).
   - Returns `{:ok, updated_account}` or `{:error, :not_found}` (for unknown or other users' accounts) / `{:error, changeset}`.

3. **Reusable confirmation modal (`CashLensWeb.ReactivateAccountModal`)**:
   - A `Phoenix.LiveComponent` rendered via `<.modal id="reactivate-account-modal" show on_cancel={JS.push("dismiss", target: @myself)}>`.
   - Receives `current_user` and `entries` (a non-empty list of `%{account: account, balance: balance}`). Displays the head entry, naming the account (`account.name` and `account.bank`), showing its formatted resulting balance, and asking whether to reactivate it and recalculate its balances. When multiple closed accounts are queued, shows a position indicator (e.g. `1 de 2`).
   - Primary confirm button (`Sim, Reativar Conta`, with `data-modal-default`) calls `Accounts.reactivate_account(current_user, account.id)` and notifies the parent LiveView with `{:account_reactivated, updated_account}` (or `{:account_reactivation_error, message}` on failure).
   - Secondary cancel button (`Manter Encerrada`), modal close button (`×`), backdrop click, and Escape key all trigger `"dismiss"`, which leaves `is_closed: true` untouched and notifies the parent LiveView with `{:account_reactivation_dismissed, account.id}`.
   - The parent LiveView pops the handled entry from `@reactivate_accounts` (showing the next queued entry if any, or closing the modal when empty), and on `:account_reactivated` displays a success flash (`"Conta #{account.name} reativada e saldos recalculados."`) and refreshes its relevant assigns (`accounts`, balances, or transfer data).

4. **Flow**:

```mermaid
flowchart TD
    A["Manual mutation succeeds"] --> B["Collect affected account IDs"]
    B --> C["Accounts.closed_with_nonzero_balance/2"]
    C --> D{"Any closed account with non-zero balance?"}
    D -- "No" --> E["Stay on screen (no modal)"]
    D -- "Yes" --> F["Queue entries in @reactivate_accounts"]
    F --> G["Render ReactivateAccountModal for head entry"]
    G --> H{"User action"}
    H -- "Confirm" --> I["Accounts.reactivate_account/2 (is_closed: false + rebuild balances)"]
    I --> J["Refresh LiveView + flash + pop queue"]
    H -- "Dismiss / Cancel / Esc" --> K["Keep is_closed: true + pop queue"]
    J --> L{"Queue empty?"}
    K --> L
    L -- "No" --> G
    L -- "Yes" --> M["Close modal"]
```

5. **Call-site wiring**:
   - **`TransactionLive.Index` & `TransactionLive.FormComponent`**:
     - On create (`{:transaction_saved, transaction, :new}`): check `[transaction.account_id]`.
     - On edit (`{:transaction_saved, transaction, :edit}`): check `[previous_account_id, transaction.account_id]` (capturing `previous_account_id` from `form_transaction.account_id` before `push_patch` clears it, or passing it from `FormComponent`), so moving a transaction into or out of a closed account is also caught.
     - On delete (`handle_event("delete", ...)`): check `[transaction.account_id]` after `Transactions.delete_transaction/2`.
     - On transfer link from `TransferLinkComponent` (`{:transfer_linked, message, account_ids}`): check `account_ids` (`[origin_tx.account_id, pair_tx.account_id]` for both `link_transfer` and `save_quick_transfer`).
   - **`TransferLive.Index`**:
     - `confirm_pair`: resolve the two transactions' `account_id`s and check them after `Transactions.link_transfer_pair/3`.
     - `confirm_all`: collect all `account_id`s from `socket.assigns.suggestions` and check them after linking all pairs.
     - `link_candidate`: check `[link_origin.account_id, candidate.account_id]` after `Transactions.link_transfer_pair/3`.
     - `create_mirror`: check `[mirror_origin.account_id, mirror.account_id]` after `Transactions.create_mirror_transaction/3`.
   - **`BalanceLive.Index`**:
     - `apply_adjust`: capture `modal.account_id` before closing the adjust modal; on `{:ok, :rendimento}` or `{:ok, :correcao}`, check `[account_id]`.
   - **`AccountLive.Index` & `AccountLive.FormComponent`**:
     - `update_balance_with_income`: on `{:ok, transaction}`, check `[transaction.account_id]`.
     - `FormComponent` edit save: pass `balance_changed?` (`not Decimal.equal?(previous.balance, updated.balance)`) with `{:account_saved, updated, :edit, balance_changed?}`. When `balance_changed?` is true, check `[updated.id]`; if the modal opens, patch to `/accounts` (instead of navigating away via `return_to`) so the modal remains visible for the user to confirm or dismiss.

### Files Touched

- `lib/cash_lens/accounts.ex` — add `closed_with_nonzero_balance/2` and `reactivate_account/2` (strictly user-scoped with `Ownership.scope/2`).
- `lib/cash_lens_web/components/reactivate_account_modal.ex` — new reusable `Phoenix.LiveComponent` rendering the reactivation confirmation modal and handling confirm/dismiss events.
- `lib/cash_lens_web/live/transaction_live/form_component.ex` — include affected account IDs (previous and current) when notifying parent on `:transaction_saved`.
- `lib/cash_lens_web/live/transaction_live/transfer_link_component.ex` — include affected account IDs (`[origin_tx.account_id, pair_tx.account_id]`) in `{:transfer_linked, message, account_ids}` for both `link_transfer` and `save_quick_transfer`.
- `lib/cash_lens_web/live/transaction_live/index.ex` & `lib/cash_lens_web/live/transaction_live/index.html.heex` — track `@reactivate_accounts`, check affected accounts on create/edit/delete and transfer link, handle modal callbacks, and render `ReactivateAccountModal`.
- `lib/cash_lens_web/live/transfer_live/index.ex` — track `@reactivate_accounts`, check affected accounts on `confirm_pair`, `confirm_all`, `link_candidate`, and `create_mirror`, handle modal callbacks, and render `ReactivateAccountModal`.
- `lib/cash_lens_web/live/balance_live/index.ex` — track `@reactivate_accounts`, check adjusted account on `{:ok, :rendimento}` and `{:ok, :correcao}`, handle modal callbacks, and render `ReactivateAccountModal`.
- `lib/cash_lens_web/live/account_live/form_component.ex` — report whether the account's balance changed in `:account_saved`.
- `lib/cash_lens_web/live/account_live/index.ex` — track `@reactivate_accounts`, check affected account on `update_balance_with_income` and on balance-changing `:account_saved`, handle modal callbacks, and render `ReactivateAccountModal`.
- `test/cash_lens/accounts_reactivation_test.exs` — unit and tenancy tests for `Accounts.closed_with_nonzero_balance/2` and `Accounts.reactivate_account/2`.
- `test/cash_lens_web/live/reactivate_account_modal_test.exs` — LiveView integration tests covering all four LiveViews, `TransferLinkComponent`, confirm/dismiss paths, multi-account queue, and non-trigger cases.

### Test Criteria

- Unit tests prove `Accounts.closed_with_nonzero_balance/2` returns closed accounts with non-zero latest balance (or base balance fallback), ignores open accounts, ignores closed accounts with zero balance, ignores order-ledger accounts, and never returns another user's accounts.
- Unit tests prove `Accounts.reactivate_account/2` sets `is_closed: false`, rebuilds monthly balances through the current month, and returns `{:error, :not_found}` for another user's account.
- LiveView tests prove `#reactivate-account-modal` opens on:
  - manual transaction create, edit (amount change and account move), and delete in `TransactionLive.Index`;
  - transfer linking (`confirm_pair`, `confirm_all`, `link_candidate`, `create_mirror`) in `TransferLive.Index` and (`link_transfer`, `save_quick_transfer`) via `TransferLinkComponent`;
  - balance adjustment (`:rendimento` and `:correcao`) in `BalanceLive.Index`, and `update_balance_with_income` plus initial/current balance edit in `AccountLive.Index`.
- LiveView tests prove confirming the modal persists `is_closed: false` and rebuilds balances, while dismissing or canceling keeps `is_closed: true`.
- LiveView tests prove open accounts and closed accounts left at a zero balance do not render `#reactivate-account-modal`.
- Existing `test/cash_lens/user_scoping_audit_test.exs` and `mix quality_check` pass with zero warnings.

## Behavior changes

- added: Accounts — Manual mutations (transaction create/edit/delete, transfer linking, or balance adjustment) that leave a closed account with a non-zero balance open a confirmation modal to reactivate the account (`is_closed: false`) and rebuild its balances; dismissing leaves it closed. (CL-121)

## Operator Results Coverage

| Original Operator Expected Result | Spec Section | Returned Expected Result |
|---|---|---|
| Creating, editing, or deleting a manual transaction in TransactionLive that leaves a closed account with a non-zero balance opens a confirmation modal asking whether to reactivate that closed account. | Approach (Behavior, Call-site wiring), AC-1, TC-1 | Result 1 |
| Linking a transfer in TransferLive or TransferLinkComponent that leaves a closed account with a non-zero balance opens the reactivation confirmation modal for that account. | Approach (Behavior, Call-site wiring), AC-2, TC-2 | Result 2 |
| Performing a balance adjustment in BalanceLive or AccountLive.Index that leaves a closed account with a non-zero balance opens the reactivation confirmation modal for that account. | Approach (Behavior, Call-site wiring), AC-3, TC-3 | Result 3 |
| Confirming the reactivation modal sets is_closed: false on the affected account and rebuilds its balances. | Approach (Behavior), AC-4, TC-4 | Result 4 |
| Dismissing or canceling the reactivation modal leaves is_closed: true on the affected account. | Approach (Behavior), AC-5, TC-5 | Result 5 |
| Manual transaction, transfer, or balance changes on an open account, or changes that leave a closed account at a zero balance, do not trigger the reactivation modal. | Approach (Behavior), AC-6, TC-6 | Result 6 |

## Acceptance Criteria

- [ ] **AC-1** — Creating, editing, or deleting a manual transaction in `TransactionLive` that leaves a closed account with a non-zero balance prompts the user to reactivate that account.
- [ ] **AC-2** — Linking a transfer in `TransferLive` or `TransferLinkComponent` that leaves a closed account with a non-zero balance prompts the user to reactivate that account.
- [ ] **AC-3** — Performing a balance adjustment in `BalanceLive` or `AccountLive.Index` that leaves a closed account with a non-zero balance prompts the user to reactivate that account.
- [ ] **AC-4** — Confirming the reactivation modal reopens the affected account (`is_closed: false`) and rebuilds its monthly balances.
- [ ] **AC-5** — Dismissing or canceling the reactivation modal leaves the affected account closed (`is_closed: true`).
- [ ] **AC-6** — Manual transaction, transfer, or balance mutations on an open account, or mutations that leave a closed account with a zero balance, do not trigger the reactivation modal.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `test/cash_lens_web/live/reactivate_account_modal_test.exs` passes tests verifying `#reactivate-account-modal` renders after creating, editing, or deleting a manual transaction in `TransactionLive.Index` when a closed account ends with a non-zero balance.
- [ ] **TC-2** → AC-2 — `test/cash_lens_web/live/reactivate_account_modal_test.exs` passes tests verifying `#reactivate-account-modal` renders after linking/creating a transfer in `TransferLive.Index` (`confirm_pair`, `confirm_all`, `link_candidate`, `create_mirror`) or via `TransferLinkComponent` (`link_transfer`, `save_quick_transfer`) when an affected closed account ends with a non-zero balance.
- [ ] **TC-3** → AC-3 — `test/cash_lens_web/live/reactivate_account_modal_test.exs` passes tests verifying `#reactivate-account-modal` renders after a `:rendimento` or `:correcao` balance adjustment in `BalanceLive.Index`, or after `update_balance_with_income` or an initial/current balance edit in `AccountLive.Index`, when the closed account ends with a non-zero balance.
- [ ] **TC-4** → AC-4 — `test/cash_lens/accounts_reactivation_test.exs` and `test/cash_lens_web/live/reactivate_account_modal_test.exs` pass tests verifying confirming `#reactivate-account-modal` calls `Accounts.reactivate_account/2`, sets `is_closed: false`, rebuilds the account's `balances` through the current month, and returns `{:error, :not_found}` for another user's account.
- [ ] **TC-5** → AC-5 — `test/cash_lens_web/live/reactivate_account_modal_test.exs` passes tests verifying clicking the dismiss/cancel control or triggering `on_cancel` closes `#reactivate-account-modal` and keeps `is_closed: true` in the database.
- [ ] **TC-6** → AC-6 — `test/cash_lens/accounts_reactivation_test.exs` and `test/cash_lens_web/live/reactivate_account_modal_test.exs` pass tests verifying `Accounts.closed_with_nonzero_balance/2` returns `[]` and `#reactivate-account-modal` does not render for open accounts or for closed accounts whose resulting balance is `0`.

## Expected Results

- [ ] Creating, editing, or deleting a manual transaction in TransactionLive that leaves a closed account with a non-zero balance opens `#reactivate-account-modal` asking whether to reactivate that closed account.
- [ ] Linking a transfer in TransferLive or TransferLinkComponent that leaves a closed account with a non-zero balance opens `#reactivate-account-modal` for that account.
- [ ] Performing a balance adjustment in BalanceLive or AccountLive.Index that leaves a closed account with a non-zero balance opens `#reactivate-account-modal` for that account.
- [ ] Confirming `#reactivate-account-modal` sets `is_closed: false` on the affected account and rebuilds its monthly balances.
- [ ] Dismissing or canceling `#reactivate-account-modal` closes the modal and leaves `is_closed: true` on the affected account.
- [ ] Manual transaction, transfer, or balance changes on an open account, or changes that leave a closed account at a zero balance, do not render `#reactivate-account-modal`.

## Out of Scope

- Blocking account closure when an account has a non-zero balance (Part 1 of CL-116).
- Unifying active vs. closed account sets across dashboard, charts, and forecast totals (Part 2 of CL-116).
- Prompting to reactivate a closed account during file/statement imports (Part 4 of CL-116).
- Automatically closing an account when its balance reaches zero.
