# CL-100 — Open a prefilled new-statement modal from the "Aguardando fatura" label

## Scope

This task connects the pending cycle table row on `/statements` to the manual statement creation flow. When a credit-card cycle has closed without an imported statement file, its status badge displays "Aguardando fatura". This task makes that badge clickable so it opens the existing "Nova fatura" modal prefilled with all cycle details known to the system: card account, competência month, due date derived from the card's configured `due_day`, and the cycle's total owed derived from the card's negated current balance.

Covers:
- Rendering the "Aguardando fatura" badge on awaiting cycle rows as a clickable button element with `id={"awaiting-badge-#{entry.account.id}"}`, triggering `phx-click="new_statement"` with `phx-value-account_id`.
- Prefilling the `new_statement` modal with `account_id`, `competencia` (`YYYY-MM`), `due_date` (`YYYY-MM-DD` with month-end day clamping), and `total_a_pagar` (negated current balance, formatted as `"0.00"` for zero).
- Resolving the card's current balance from `Accounting.get_latest_balance_for_account/2`'s `final_balance`, falling back to `card.balance` when no balance snapshot exists.
- Falling back cleanly to the blank modal when `account_id` is passed but no longer matches an awaiting pending cycle (e.g. concurrent import or stale UI).
- Ensuring all prefilled fields in the modal remain editable, and that modal cancellation and submission follow the standard manual statement creation path.
- Unit testing pure calculation helpers for due-date clamping and balance prefill, and LiveView integration testing for badge clickability, prefilled values, and statement creation.

Does not cover:
- Modifying non-awaiting lifecycle badges (e.g. "Ainda não fechou", "Aberta", "Fechada", "Paga", "Incorporada"), which remain non-clickable indicators.
- Modifying backend statement persistence logic in `CashLens.CreditCards` or `CashLens.CreditCards.Statement`.
- Changing automated statement import or auto-matching algorithms.

## Approach

### Behavior

1. **Interactive "Aguardando fatura" badge button**:
   - In `CashLensWeb.CreditCardStatementLive.Index`, when a pending entry in `@visible_entries` has `lifecycle == :awaiting`, the status column renders the badge as a `<button>` element with `id={"awaiting-badge-#{entry.account.id}"}`, `phx-click="new_statement"`, `phx-value-account_id={entry.account.id}`, and DaisyUI badge styling (`badge badge-error badge-outline badge-sm font-bold cursor-pointer hover:bg-error hover:text-error-content transition-colors`).
   - Entries with any other lifecycle (such as `:not_closed` displaying "Ainda não fechou", or existing statements) continue to render the static `<.badge>` component without click handlers.

2. **Modal prefilling in `handle_event("new_statement", params, socket)`**:
   - When `handle_event("new_statement", %{"account_id" => account_id}, socket)` is called with an `account_id`:
     - Finds the matching pending entry in `socket.assigns.pending`. If not found (e.g. stale click), falls back to the blank modal state.
     - `account_id`: populated from `card.id`.
     - `competencia`: formatted as `"YYYY-MM"` from `entry.competencia` using `Calendar.strftime(entry.competencia, "%Y-%m")`.
     - `due_date`: computed via pure helper `derive_due_date(competencia, card.due_day)`. When `card.due_day` is set, constructs `Date.new!(competencia.year, competencia.month, min(card.due_day, Date.days_in_month(competencia)))` and formats as `"YYYY-MM-DD"`. When `card.due_day` is nil, sets `due_date` to `""`.
     - `total_a_pagar`: computed via pure helper `derive_prefill_total(balance)`. The card's current balance is fetched by calling `Accounting.get_latest_balance_for_account(user, card.id)`. If a balance record exists, use `balance.final_balance`; if `nil`, fall back to `card.balance` (or `Decimal.new(0)` if `card.balance` is nil). If the balance is zero (`Decimal.equal?(balance, 0)`), the prefill value is exactly `"0.00"`. If non-zero, the balance is negated and formatted with `Decimal.to_string(Decimal.negate(balance), :normal)` (e.g. `226.32` becomes `"-226.32"`, `-500.00` becomes `"500.00"`).
   - When `handle_event("new_statement", _params, socket)` is triggered without an `account_id` (such as clicking the top "+ Nova fatura" button), the modal initializes with empty strings (`account_id: ""`, `competencia: ""`, `due_date: ""`, `total_a_pagar: ""`), preserving the current blank modal flow.

3. **Form editability and submission**:
   - The modal renders standard inputs (`<select name="account_id">`, `<input type="month" name="competencia">`, `<input type="date" name="due_date">`, `<input type="text" name="total_a_pagar">`). All prefilled values remain fully editable.
   - User edits trigger `validate_new` and maintain form state.
   - Form submission invokes `save_new`, calling `CreditCards.create_manual_statement/3`. On success, the statement is saved, `load_statements` refreshes the list (removing the awaiting row from `@pending` because the cycle now has a statement), and displays the success flash `"Fatura criada."`.

### Files touched

- `lib/cash_lens_web/live/credit_card_statement_live/index.ex`: Render "Aguardando fatura" as a clickable button with `id={"awaiting-badge-#{entry.account.id}"}`, `phx-click="new_statement"` and `phx-value-account_id`; add pure helpers `derive_due_date/2` and `derive_prefill_total/1`; update `handle_event("new_statement", ...)` to prefill fields looking up current balance via `Accounting.get_latest_balance_for_account/2` with fallback to `card.balance`, and fallback to blank modal if account_id is not pending.
- `test/cash_lens_web/live/credit_card_statement_live_test.exs`: Add unit tests for pure helpers `derive_due_date/2` and `derive_prefill_total/1` with fixed dates and values; add LiveView integration tests verifying badge clickability, current balance vs opening balance prefill, stale account_id handling, and manual statement creation.
- `docs/behavior.md`: Register the new behavior line under `Credit-card statements`.

### Test criteria

- In `test/cash_lens_web/live/credit_card_statement_live_test.exs`:
  - **Deterministic helper unit tests**:
    - `derive_due_date(~D[2026-04-01], 31)` returns `"2026-04-30"` (clamps 31 to 30 in a 30-day month).
    - `derive_due_date(~D[2026-02-01], 31)` returns `"2026-02-28"` (clamps to 28 in February).
    - `derive_due_date(~D[2026-11-01], 10)` returns `"2026-11-10"`.
    - `derive_due_date(~D[2026-11-01], nil)` returns `""`.
    - `derive_prefill_total(Decimal.new("226.32"))` returns `"-226.32"`.
    - `derive_prefill_total(Decimal.new("-500.00"))` returns `"500.00"`.
    - `derive_prefill_total(Decimal.new("0.00"))` and `derive_prefill_total(Decimal.new(0))` return exactly `"0.00"`.
    - `derive_prefill_total(nil)` returns `"0.00"`.
  - **LiveView integration tests**:
    - An awaiting cycle row (`#pending-row-#{card.id}`) renders a clickable button element with id `#awaiting-badge-#{card.id}`, text "Aguardando fatura", `phx-click="new_statement"`, and `phx-value-account_id`.
    - For a card with opening balance `100.00` and a recorded `Balance` with `final_balance: Decimal.new("226.32")` (credit) and `due_day: 10`, opening the modal prefills `total_a_pagar` with `"-226.32"` (confirming current balance is used over opening balance).
    - For a card with no `Balance` records and opening balance `-500.00` (debt), opening the modal prefills `total_a_pagar` with `"500.00"` (confirming fallback to opening balance).
    - For a card with zero current balance, opening the modal prefills `total_a_pagar` with `"0.00"`.
    - Opening the modal with an unknown or stale `account_id` opens the modal with empty fields.
    - The top "+ Nova fatura" button (tested via `#btn-new-statement` or the top action button) continues to open an empty form.
    - Submitting the prefilled modal creates the manual statement, shows `"Fatura criada."`, and the awaiting row is no longer present in `@pending`.
    - Determinism guard: LiveView tests that rely on `pending_cycles` rendering an awaiting badge use cards with `closing_day: 1` and wrap badge click interactions with `if Date.utc_today().day > 1 do ... end`, ensuring tests never fail when executed on the 1st of the month.
- The statements LiveView test suite passes cleanly with `mix test test/cash_lens_web/live/credit_card_statement_live_test.exs`.

## Behavior changes

- added: Credit-card statements — The "Aguardando fatura" label of an awaiting cycle opens a prefilled new-statement modal with card, competencia, due date and negated balance. (lib/cash_lens_web/live/credit_card_statement_live/index.ex) (CL-100)

## Expected Results

- [ ] On /statements, the "Aguardando fatura" badge of an awaiting credit-card cycle is rendered as a clickable button element with phx-click="new_statement" and phx-value-account_id.
- [ ] Clicking the "Aguardando fatura" badge opens the new-statement modal with the card account, competencia month (YYYY-MM), and due date (competencia month with card due_day clamped to the month's last day, YYYY-MM-DD) prefilled.
- [ ] The modal's total field is prefilled with the card's negated current balance, so a card whose current balance is 226.32 prefills -226.32 (fallback and zero cases per Test criteria).
- [ ] Submitting the prefilled modal, with or without edits, creates the manual statement and shows "Fatura criada." exactly like the regular new-statement flow.

## Operator Results Coverage

| Operator Expected Result | Spec Section | Refined Expected Result |
|---|---|---|
| On /statements, the "Aguardando fatura" label of an awaiting cycle is clickable | Approach § Behavior 1 | 1. On /statements, the "Aguardando fatura" badge of an awaiting credit-card cycle is rendered as a clickable button element with phx-click="new_statement" and phx-value-account_id. |
| Clicking it opens the new-statement modal with the card, competencia and due date (competencia month + the card's due_day) already filled | Approach § Behavior 2 | 2. Clicking the "Aguardando fatura" badge opens the new-statement modal with the card account, competencia month (YYYY-MM), and due date (competencia month with card due_day clamped to the month's last day, YYYY-MM-DD) prefilled. |
| The total field is prefilled with the card's amount owed for that cycle (the negated current card balance, so a card with a 226.32 credit prefills -226.32) | Approach § Behavior 2 | 3. The modal's total field is prefilled with the card's negated current balance, so a card whose current balance is 226.32 prefills -226.32 (fallback and zero cases per Test criteria). |
| All prefilled fields stay editable and saving behaves exactly like the regular new-statement flow | Approach § Behavior 3 | 4. Submitting the prefilled modal, with or without edits, creates the manual statement and shows "Fatura criada." exactly like the regular new-statement flow. |

## Out of Scope

- Non-awaiting cycle badges ("Ainda não fechou", "Aberta", "Fechada", "Paga", "Incorporada") are unchanged.
- Backend changes to `CreditCards` context or `Statement` schema.
- Automatic closing day or due day calculation modifications.
