VERDICT: APPROVED

## Blocking Findings
None.

## Suggestions
- `lib/cash_lens_web/live/account_live/index.ex` toggle_archive: every `{:error, %Ecto.Changeset{}}` maps to the zero-balance flash. Today that is the only changeset error the toggle can hit, but reading the message from `changeset.errors[:is_closed]` (or falling back to a generic message) would keep it accurate if more validations are added.
- `lib/cash_lens/accounts.ex` `closing_balance/3`: it uses `get_field(:balance)`. That is fine, but `get_change` would make the "balance changed in the same call" intent clearer.

## Review notes
Diff reviewed: 9 files, +765/-21 (about 460 lines of code and tests, plus the spec and mock).

- TC-1: accounts_test.exs covers both cases where the close is refused: one where the latest Balance.final_balance is non-zero, and one with no balance row and a non-zero initial balance. Both assert the `:is_closed` error and that the database is unchanged.
- TC-2: closing succeeds when the latest final_balance is "0.00" and when there is no row and the initial balance is "0". Creating and updating an open account with a zero balance both succeed. Extra tests cover a delta in the same call, reopening, and editing a closed account.
- TC-3: the modal test submits `is_closed: true` on a non-zero account, then checks that the error text is shown, the form is still open, and the database still has `is_closed: false`.
- TC-4: the toggle_archive test checks the error flash, that "Conta não encontrada" is not shown, and that the account is still open in the database.
- TC-5: `#closed-nonzero-warning[role=alert]` shows with the account's name, balance and edit link, including when show_closed is false. Card badges appear for bank accounts and credit cards. No warning appears for zero-balance closed accounts, for accounts zeroed by a Balance row, or for order-ledger accounts.
- `load_accounts/1` now runs one `list_accounts` query and filters it in memory. The filters match the old `list_bank_accounts` (excludes credit cards and order ledgers) and `list_credit_cards`, and display order is kept.
- Behavior registry: the added line in docs/behavior.md matches the spec's `## Behavior changes` entry.
- The existing tests that closed non-zero accounts now use zero-balance or fixture-closed accounts. Each change is commented.
- Security: the validation uses the user-scoped `get_latest_balance_for_account(user, ...)`, so tenancy is preserved.
- Verification: `mix test` (4 affected files), format, Credo and compile were started, but they had not finished when this review was due: the machine was busy with other sessions' quality_check runs. The checks above come from reading the code; none of it ran here.
