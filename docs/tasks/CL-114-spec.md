# CL-114 — Cents mask on every money input

## Scope

Follow-up of CL-94. CL-94 built the `MoneyMask` hook (`assets/js/money_mask.js`)
and attached it to two inputs only (manual transaction amount, transaction item
amount). The operator (2026-11-30) wants the mask on **every** money input of
the app, with no exception. This task attaches it to every remaining one, and
makes each of them parse the masked pt-BR string server-side.

Money inputs covered (audit of `lib/cash_lens_web`, 2026-11-30):

| # | Screen | Input | Sign |
|---|---|---|---|
| 1 | Balances — "Ajustar Saldo Final" modal | `adjust[real_balance]` (`balance_live/index.ex`) — the reported case | signed |
| 2 | Account form modal | `balance` "Saldo Inicial (Base)" (`account_live/form_component.ex`) | signed |
| 3 | Account form modal (edit) | `current_balance` "Saldo Atual (Ajustar)" | signed |
| 4 | Accounts — "Atualizar com Rendimentos" modal | `balance[new_balance]` "Novo saldo" (`account_live/index.ex`) | signed |
| 5 | Installments form | `credit_letter_amount`, `total_amount`, `installment_amount` (`installment_live/index.html.heex`) | unsigned |
| 6 | Forecast item modal | `amount` "Valor Médio (R$)" (`forecast_live/index.ex`) | signed |
| 7 | Recurring item modal | `amount` "Valor (negativo para despesa)" (`recurring_item_live/index.ex`) | signed |
| 8 | Transaction — "Criar Par de Transferência" modal | `amount` (read-only) (`transfer_link_component.ex`) | signed |
| 9 | Statements — "Nova fatura" modal | `total_a_pagar` and every `lines[i][amount]` (`credit_card_statement_live/index.ex`) | total signed, lines unsigned |
| 10 | Statements — detail, edit total | `total_a_pagar` (`#total-form`) | signed |
| 11 | `/transactions` table header | "Valor" filter `amount` (`transaction_live/index.html.heex`) | unsigned |

"Signed" means a `-` typed in the field makes the amount negative, as in CL-94
(a negative balance, an expense, a card credit). "Unsigned" means the field
never shows a sign: the meaning comes from elsewhere (the "Compra/Crédito"
select of a statement line, the filter matching the absolute amount) or the
amount can never be negative (installment amounts).

**Not money inputs, unchanged:** day fields (`day_of_month`, `closing_day`,
`due_day`), parcel counts (`installments`, `paid_installments`) and the
interest rate (`interest_rate`, %), as the task states. Also unchanged (no
mask, same results — see rule 7 for the shared amount filter): the
three reimbursement search boxes named `value` (`reimbursement_live/index.ex`,
pending list, "Marcar Despesa como Reembolsável" and the credit linker). They
are free-text searches over doctor, clinic, description **or** amount; a cents
mask would make typing "Unimed" or "Uber" impossible, so they are not money
inputs despite their `name`.

**Not included:** the JSON API, the assistant's tools, any change to how
amounts are stored, mobile keyboard (`inputmode`) changes (kept as CL-94:
`inputmode="decimal"`), renaming `CashLens.Transactions.AmountInput`.

## Approach

### Behavior

1. **One way to render a money input.** Every input in the table carries
   `phx-hook="MoneyMask"`, `type="text"`, `inputmode="decimal"` and a stable,
   unique DOM id (each statement line gets its own, by index). Inputs built
   with the `.input` core component use a new `type="money"` of that
   component; the raw `<input>` sites get the same attributes by hand. No
   input in the table keeps `type="number"` or a `step`.
2. **Unsigned mode.** An input marked unsigned (`data-unsigned` attribute, set
   by `.input type="money" signed={false}`) is masked with every `-`/`+`
   discarded: `-12345` shows `123,45`. Signed inputs behave exactly as CL-94.
   `formatCents` gains this as an option; its signed default is unchanged.
3. **Every server-rendered value is pt-BR.** Whatever value the server puts in
   one of these inputs — a stored `Decimal` (account balance, current balance,
   forecast/recurring amount, installment amounts, statement total, the
   transfer pair's mirrored amount), a computed prefill (balance-adjust
   "calculated balance", the "Aguardando fatura" negated card balance), or a
   filter value read back from the URL — goes through
   `AmountInput.to_input_value/1`, so it is always `-1.234,56`-shaped with
   exactly two decimals. This is what keeps the mask's mount pass from
   reading `100` (a whole `Decimal`) as `1,00`, or `-112.28` as anything other
   than `-112,28`.
4. **Every submitted value is parsed as pt-BR before use.** Each handler that
   receives one of these inputs (on change and on submit) turns the masked
   string into a `Decimal` with `AmountInput.parse/1` before casting or
   computing with it. A shared `AmountInput` helper does this for a params map
   and a list of keys: a parsable value is replaced by its canonical decimal
   string (`"1.234,56"` → `"1234.56"`), blank stays blank, and an unparsable
   value is left untouched so the existing changeset/validation error still
   appears. The ad-hoc parsers this replaces are removed: `parse_decimal/1`
   in `balance_live/index.ex`, `parse_decimal/1` and `parse_total/1`'s
   dot-stripping in `credit_card_statement_live/index.ex`, `Decimal.new(typed)`
   in the account form's current-balance adjustment, and the comma/dot
   replacement in `Transactions.filter_by_amount/2`.
5. **Meaning of blank is kept.** A statement total left empty still means
   "unknown, use the sum of the lines" (`nil`), not zero; a required field
   left empty still shows its "can't be blank" error.
6. **Statement lines stay unsigned in the field**; the "Compra/Crédito" select
   still decides the stored sign (compra stored negative, crédito positive).
7. **Amount filter (`Transactions.filter_by_amount/2`).** The filter always
   compares `abs(amount)` with the **absolute value** of what it receives; the
   sign of the input never matters, as today. It is shared by four callers —
   the `/transactions` Valor filter, the reimbursement "Marcar Despesa como
   Reembolsável" search (`reimbursement_live/index.ex`,
   `fetch_statement_candidates/2`, which sends a dot-normalized string such as
   `"84.20"` or `"350"`), the reimbursement linker
   (`transaction_live/reimbursement_link_component.ex`, which sends a
   **negative `Decimal`**), the transfer linker (`transaction_live/index.ex`,
   a signed `Decimal`) — plus the JSON API and the assistant's tools. Its
   contract for each input shape:
   - a `Decimal` → exact match on `abs(amount) = abs(value)`
     (`Decimal("-350.00")` matches `350.00` and `-350.00`);
   - a string that is a bare integer, optional sign, no separator (`"350"`,
     `"-350"`) → the whole-real range `350.00 ≤ abs(amount) < 351.00`,
     unchanged. The masked `/transactions` input never produces this shape
     (it always sends `x,yy`), so this branch only serves the reimbursement
     search, the API and the assistant;
   - any other string → `AmountInput.parse/1`; `{:ok, d}` → exact match on
     `abs(amount) = abs(d)` (`"1.234,56"` and `"84.20"` alike); `:empty` or
     `:error` → no filter, as today.

   So on `/transactions` the masked `1.234,56` matches exactly 1234.56, and
   every other caller keeps its current result; `reimbursement_live/index.ex`
   and `reimbursement_link_component.ex` need no code change. The one
   difference for non-UI callers: a dot string that groups thousands
   (`"1.234"`) is now read as 1234 by `AmountInput`, where it was read as
   1.234 and matched nothing (amounts have two decimals). Placeholder of the
   `/transactions` input becomes `0,00`.
8. **Transfer pair amount** stays read-only; it is displayed as `-123,45` and
   the submitted string is parsed before `Transactions.create_transaction/2`.

Two existing latent bugs disappear as a consequence and are covered by tests:
the statement's edit-total prefill rendered `-112.28`, which `parse_total/1`
turned into `-11228` on an unchanged save; and the new-statement
`parse_decimal/1` read `1.234,56` as `1.234`.

### Files touched

- `assets/js/money_mask.js` — `formatCents` takes an unsigned option; the hook
  reads `data-unsigned` from its element.
- `assets/js/money_mask.test.mjs` — unsigned cases.
- `lib/cash_lens/transactions/amount_input.ex` — params-map helper (rule 4).
- `lib/cash_lens_web/components/core_components.ex` — `.input type="money"`
  with a `signed` attribute (default `true`) (rules 1–3).
- `lib/cash_lens_web/live/balance_live/index.ex` — input #1, prefill, parse.
- `lib/cash_lens_web/live/account_live/form_component.ex` — inputs #2–3,
  params parsed in validate/save and in the current-balance adjustment.
- `lib/cash_lens_web/live/account_live/index.ex` — input #4, params parsed
  before the `new_balance` cast.
- `lib/cash_lens_web/live/installment_live/index.html.heex` and
  `lib/cash_lens_web/live/installment_live/index.ex` — inputs #5 (unsigned),
  params parsed in validate/save, suggestion prefill via `to_input_value`.
- `lib/cash_lens_web/live/forecast_live/index.ex` — input #6, prefill, parse.
- `lib/cash_lens_web/live/recurring_item_live/index.ex` — input #7, params
  parsed before validate/save changesets.
- `lib/cash_lens_web/live/transaction_live/transfer_link_component.ex` —
  input #8, prefill, parse.
- `lib/cash_lens_web/live/credit_card_statement_live/index.ex` — inputs
  #9–10, prefills (`derive_prefill_total/1`, `format_total_input/1`) in pt-BR,
  parsers replaced.
- `lib/cash_lens_web/live/transaction_live/index.html.heex` — input #11
  (unsigned), value rendered via `to_input_value`, placeholder `0,00`.
- `lib/cash_lens/transactions.ex` — `filter_by_amount/2` follows rule 7's
  per-shape contract, comparing absolute values.
- `lib/cash_lens_web/live/reimbursement_live/index.ex` and
  `lib/cash_lens_web/live/transaction_live/reimbursement_link_component.ex`
  — **no code change** (rule 7 keeps their results); their tests gain the
  regression cases in TC-12/TC-13.
- Tests: `test/cash_lens/transactions/amount_input_test.exs`,
  `test/cash_lens/transactions_test.exs`,
  `test/cash_lens_web/live/balance_live_test.exs`,
  `test/cash_lens_web/live/account_live_test.exs`,
  `test/cash_lens_web/live/account_live/index_test.exs`,
  `test/cash_lens_web/live/installment_live_test.exs`,
  `test/cash_lens_web/live/forecast_live_test.exs`,
  `test/cash_lens_web/live/recurring_item_live_test.exs`,
  `test/cash_lens_web/live/transaction_live/transfer_link_component_test.exs`,
  `test/cash_lens_web/live/credit_card_statement_live_test.exs`,
  `test/cash_lens_web/live/transaction_live_test.exs`,
  `test/cash_lens_web/live/reimbursement_live_test.exs`,
  `test/cash_lens_web/live/transaction_live/reimbursement_link_component_test.exs`
  — new cases below; existing assertions on the old formats
  (`derive_prefill_total` returning `"-226.32"`) are updated to the new
  behavior. Existing integer-range filter assertions stay as they are.
- `docs/behavior.md` — the lines under Behavior changes.

### Test criteria

- `node --test "assets/js/**/*.test.mjs"`: unsigned `formatCents` turns
  `-12345` into `123,45` and `+-5` into `0,05`; every CL-94 signed case still
  passes.
- `amount_input_test.exs`: the params helper turns `"1.234,56"` into
  `"1234.56"` and `"-0,05"` into `"-0.05"`, keeps `""` as `""`, leaves `"abc"`
  unchanged, and ignores keys not listed.
- Per screen (LiveView), each input in the Scope table has
  `phx-hook="MoneyMask"` (and `data-unsigned` for the unsigned ones), and a
  submit with a masked string stores the expected `Decimal` — cases listed in
  Technical Criteria.
- Every edit form of a stored amount renders it as `1.234,56`, and saving it
  unchanged keeps the stored amount.

```mermaid
flowchart LR
  A["Stored Decimal or prefill"] -->|"to_input_value"| B["Input value -1.234,56"]
  B --> C["MoneyMask hook (signed or unsigned)"]
  C -->|"phx-change / phx-submit"| D["AmountInput.parse"]
  D -->|"ok"| E["Cast / compute with Decimal"]
  D -->|"blank"| F["Existing blank handling"]
  D -->|"error"| G["Existing validation error"]
```

## Behavior changes

- added: Transactions — Every money input (account balances, balance adjustment, installments, forecast and recurring amounts, transfer pair, statement total and lines, the statement's Valor filter) uses the cents mask, shows stored amounts as `1.234,56` and is parsed as a pt-BR amount on the server; day, parcel-count and interest-rate fields are not money inputs. (`assets/js/money_mask.js`) (CL-114)
- added: Transactions — The transaction amount filter compares absolute amounts: the masked `/transactions` Valor `1.234,56` matches exactly 1234.56, a `Decimal` matches its absolute value whatever its sign, and a bare integer (`350`, from the reimbursement search, API or assistant) still matches 350.00–350.99. (`lib/cash_lens/transactions.ex`) (CL-114)

## Acceptance Criteria

- [ ] **AC-1** — Typing digits in any money field of the app shows them as cents (`12345` → `123,45`), with `-` accepted only where the sign means something.
- [ ] **AC-2** — Adjusting a final balance by typing `1234567` books the balance as R$ 12.345,67, not R$ 1.234.567 (the reported case).
- [ ] **AC-3** — Saving any account, installment, forecast, recurring item or transfer pair with a masked amount stores exactly that amount, and reopening it shows the same value.
- [ ] **AC-4** — A credit-card statement's total and manual lines save the masked amount with the right sign, and an empty total still means "sum the lines".
- [ ] **AC-5** — The `/transactions` Valor filter finds transactions of the masked amount.
- [ ] **AC-6** — Fields that are not money (days, parcel counts, interest rate, reimbursement searches) behave as before, and the reimbursement amount search and linker find the same expenses as before.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `node --test "assets/js/**/*.test.mjs"` passes, including unsigned `formatCents` (`-12345` → `123,45`).
- [ ] **TC-2** → AC-1 — LiveView tests assert `phx-hook="MoneyMask"` on every input of the Scope table, with `data-unsigned` on #5, #9 lines and #11, and none on the signed ones.
- [ ] **TC-3** → AC-2 — `balance_live_test.exs`: the adjust modal prefills `real_balance` in pt-BR, and submitting `"12.345,67"` calls the adjustment with `Decimal("12345.67")` (the resulting balance equals it).
- [ ] **TC-4** → AC-3 — `amount_input_test.exs`: the params helper cases in Test criteria pass.
- [ ] **TC-5** → AC-3 — Account form: create with `balance: "-1.234,56"` stores `Decimal("-1234.56")`; edit renders `current_balance` as `-1.234,56`-shaped, typing `"2.000,00"` sets the chained current balance to 2000.00; "Novo saldo" `"1.500,25"` books the difference to 1500.25.
- [ ] **TC-6** → AC-3 — Installment `total_amount: "12.000,00"`, `installment_amount: "1.000,50"`, consórcio `credit_letter_amount: "80.000,00"` persist as those Decimals; forecast `amount: "-1.234,56"` and recurring `amount: "-1.234,56"` persist as `Decimal("-1234.56")`; the edit forms render stored values in pt-BR.
- [ ] **TC-7** → AC-3 — Transfer pair modal renders amount `-123,45` for an origin of `123.45`, and submitting creates the pair with `Decimal("-123.45")`.
- [ ] **TC-8** → AC-4 — New statement with `total_a_pagar: "-226,32"` and a compra line `"1.234,56"` stores total `-226.32` and line `-1234.56`; a crédito line stores `+1234.56`; empty total stores `nil`; the "Aguardando fatura" prefill renders `-226,32`.
- [ ] **TC-9** → AC-4 — Editing a statement total of `-112.28`: the input shows `-112,28`, and saving it unchanged keeps `-112.28`.
- [ ] **TC-10** → AC-5 — `transactions_test.exs`: the amount filter `"1.234,56"` returns transactions of `1234.56` and `-1234.56` only (not `1234.57`); `Decimal("-350.00")` returns `350.00` and `-350.00`; `"350"` returns `350.00` and `-350.99` but not `351.00`; `"abc"` applies no filter.
- [ ] **TC-11** → AC-6 — `day_of_month`, `closing_day`, `due_day`, `installments`, `paid_installments` and `interest_rate` still render `type="number"` without the hook, and the reimbursement search inputs carry no hook (asserted in their LiveView tests).
- [ ] **TC-12** → AC-6 — `reimbursement_live_test.exs`: the existing "statement modal filters candidates by numeric amount" test still passes unchanged, plus a case where an expense of `-350.40` is found by the search `"350"` (the whole-real range is kept).
- [ ] **TC-13** → AC-6 — The reimbursement linker's exact-amount step still finds its match: `transactions_test.exs` asserts that the call the component makes, `list_transactions(user, %{"amount" => Decimal.mult(Decimal.new("100.00"), -1), "search" => "Match"}, 1, 100)`, returns the `-100.00` "Match" expense; and `reimbursement_link_component_test.exs` keeps passing with a case where, for a credit of `100.00`, the `-100.00` expense is listed first.

## Expected Results

- [ ] `node --test "assets/js/**/*.test.mjs"` passes, including the unsigned case `-12345` → `123,45`.
- [ ] Every input in the spec's Scope table renders with `phx-hook="MoneyMask"` while day, parcel-count and interest-rate fields keep `type="number"` without it, asserted in each screen's LiveView test.
- [ ] Submitting the "Ajustar Saldo Final" modal with `12.345,67` books the final balance as `12345.67`.
- [ ] Account, installment, forecast, recurring-item and transfer-pair forms store `1.234,56`-style input as the exact `Decimal`, keeping the sign where the field is signed.
- [ ] A new statement with total `-226,32` and a compra line `1.234,56` stores `-226.32` and `-1234.56`, and an empty total stores `nil`.
- [ ] Editing a statement total of `-112.28` shows `-112,28` and saving it unchanged keeps `-112.28`.
- [ ] The `/transactions` Valor filter `1.234,56` returns only transactions whose absolute amount is `1234.56`.
- [ ] The reimbursement search `350` still finds a `-350.40` expense, and the amount filter given `Decimal("-100.00")` returns the `-100.00` expense.

Mockup: [`docs/tasks/CL-114-mock.html`](CL-114-mock.html).

## Out of Scope

- Reimbursement free-text search boxes (see Scope).
- `inputmode` changes for mobile keyboards.
- JSON API amount parsing; assistant tools.
- Moving `AmountInput` out of the `Transactions` namespace.
