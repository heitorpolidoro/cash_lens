# CL-94 — Add automatic cents mask to money input fields

## Scope

A client-side "cents mask" for the two money inputs that already accept a
signed pt-BR amount through `CashLens.Transactions.AmountInput`:

- the manual transaction form amount (`#transaction-amount-input`,
  `TransactionLive.FormComponent`);
- the transaction item amount (`#item-amount-input`,
  `TransactionLive.ItemsComponent`, CL-90).

The user types only digits; the field shows them as cents in pt-BR format
(`12345` → `123,45`, `123456` → `1.234,56`). The sign stays meaningful,
because in these fields the sign *is* the direction (expense vs income).

The mask is a reusable LiveView hook (`MoneyMask`) so later tasks can attach it
to other money fields, but this task attaches it to these two inputs only.

**Not included** (each needs its own server-side parsing change, because those
fields are `type="number"` or are cast directly by Ecto, which rejects
`1.234,56`): account balance fields (`AccountLive.FormComponent`,
`AccountLive.Index`), balance adjustment (`BalanceLive.Index`), installment
fields, forecast and recurring-item amounts, transfer link amount, credit-card
statement manual lines, and the statement's "amount" filter. See the operator
question in the report.

## Approach

### Behavior

Mask rules, applied on every `input` event and once on mount:

1. **Digits are cents.** Take every digit in the field's value, drop leading
   zeros, cap at 13 digits (extra digits typed are ignored), and format: the
   last two digits are the cents after a comma, the rest is the integer part
   grouped in thousands with dots, with `0` when empty. `5` → `0,05`,
   `50` → `0,50`, `12345` → `123,45`, `123456` → `1.234,56`.
2. **Sign.** If the value contains a `-` the result is negative and is prefixed
   with `-`; a `+` typed after a `-` clears it (makes the amount positive).
   Every other non-digit character (letters, `,`, `.`, `R$`, spaces) is
   discarded, whether typed or pasted.
3. **Empty.** Digits that are all zeros (`0`, `000`) format as `0,00`. No
   digits and no sign → the field becomes empty (so the existing
   "can't be blank"/required handling applies). No digits with a `-` → the
   field shows `-` alone, so the expense hint can appear before any digit.
4. **Backspace** needs no special case: removing the last character of
   `123,45` leaves `123,4`, whose digits `1234` reformat to `12,34`.
5. **Caret** is placed at the end of the value after each reformat.
6. Formatting is done on strings only — never through `Number`/`parseFloat` —
   so no amount is ever rounded by floating point.
7. The hook rewrites the value inside a listener on the input element itself,
   which runs before LiveView's form-level `phx-change` handler, so the server
   always receives the masked string (`123,45`), which `AmountInput.parse/1`
   already turns into `Decimal("123.45")`. No server parsing changes.
8. **Edit pre-fill** is unchanged on the server (`AmountInput.to_input_value/1`
   already renders `-1.234,56`); the mask's mount pass reproduces the same
   string, so saving without changes keeps the stored amount.

The help text under the transaction amount changes to explain the mask:
`Digite só os números (ex.: 8000 vira 80,00). Use - para despesa.`
The item form keeps its current labels. Placeholders stay as they are.

### Files touched

- `assets/js/money_mask.js` — new: pure `formatCents(raw)` function (rules 1–3,
  6) and the `MoneyMask` hook object (rules 5, 7, 8) built on it.
- `assets/js/money_mask.test.mjs` — new: `node:test` unit tests for
  `formatCents` (Node's built-in runner, no new npm dependency).
- `assets/js/app.js` — register `MoneyMask` in the `hooks` map.
- `lib/cash_lens_web/live/transaction_live/form_component.ex` — add
  `phx-hook="MoneyMask"` to `#transaction-amount-input`; update the help text.
- `lib/cash_lens_web/live/transaction_live/items_component.ex` — add
  `phx-hook="MoneyMask"` to `#item-amount-input`.
- `mix.exs` — a `test.js` alias running
  `node --test "assets/js/**/*.test.mjs"` (quoted glob: Node 21+ rejects a bare
  directory argument; local command, the shared Elixir CI workflow is not
  changed).
- `test/cash_lens_web/live/transaction_live_test.exs` and
  `test/cash_lens_web/live/transaction_live/items_component_test.exs` — new
  cases below.
- `docs/behavior.md` — the line listed under Behavior changes.

### Test criteria

- `node --test "assets/js/**/*.test.mjs"` passes, with `formatCents` cases: `"12345"` →
  `"123,45"`, `"5"` → `"0,05"`, `"50"` → `"0,50"`, `"123,4"` → `"12,34"`
  (backspace), `"12a3b45"` → `"123,45"`, `"R$ 1.234,56"` → `"1.234,56"`,
  `"123456"` → `"1.234,56"`, `"-12345"` → `"-123,45"`, `"-"` → `"-"`,
  `""` → `""`, `"000"` → `"0,00"`, and a 14-digit input keeps only its first
  13 digits.
- LiveView (`transaction_live_test.exs`): the new-transaction form renders
  `#transaction-amount-input[phx-hook="MoneyMask"]`; submitting
  `amount: "123,45"` stores `Decimal("123.45")`; submitting `"-1.234,56"`
  stores `Decimal("-1234.56")`; the edit form of a transaction with amount
  `123.45` renders the input with `value="123,45"`, and saving it unchanged
  keeps `Decimal("123.45")`.
- LiveView (`items_component_test.exs`): `#item-amount-input` carries
  `phx-hook="MoneyMask"`.

## Behavior changes

- changed: Transactions — A manual transaction is created from a signed amount input, where typed digits are read as cents (12345 shows as 123,45) and a `-` marks an expense. (`lib/cash_lens/transactions/amount_input.ex`) (CL-94)

## Expected Results

- [ ] `node --test "assets/js/**/*.test.mjs"` passes, with `formatCents` turning `12345` into `123,45`, `5` into `0,05` and `50` into `0,50`.
- [ ] The same suite shows backspace on `123,45` (input `123,4`) yields `12,34`.
- [ ] The same suite shows non-digit characters are discarded (`12a3b45` → `123,45`) while a `-` keeps the amount negative (`-12345` → `-123,45`).
- [ ] `#transaction-amount-input` and `#item-amount-input` render with `phx-hook="MoneyMask"`, asserted in their LiveView tests.
- [ ] Submitting the transaction form with amount `123,45` stores a transaction whose amount equals `Decimal("123.45")`.
- [ ] The edit form of a transaction of `123.45` renders the amount input with value `123,45`, and saving it unchanged leaves the amount `123.45`.
- [ ] In a browser, typing `12345` into the new-transaction amount field shows `123,45` (see `docs/tasks/CL-94-mock.html`).

## Operator Results Coverage

| Operator result | Spec section | Returned result |
|---|---|---|
| Typing 12345 displays 123,45 | Behavior rule 1 | 1, 7 |
| 5 → 0,05; 50 → 0,50 | Behavior rule 1 | 1 |
| Backspace 123,45 → 12,34 | Behavior rule 4 | 2 |
| Non-digits typed or pasted are ignored | Behavior rule 2 | 3 |
| Submitted value parsed to 123.45 and stored | Behavior rule 7 | 5 |
| Edit pre-fills 123,45; unchanged save keeps amount | Behavior rule 8 | 6 |
| A LiveView or JS hook test covers the mask for the transaction form | Test criteria | 1–4 |

The operator's "non-digit characters are ignored" is refined for this field:
`-` (and `+` after it) is kept as the sign, because the transaction form has no
other way to mark an expense.

## Out of Scope

- Every money field other than the two listed in Scope (follow-up tasks).
- Changing `inputmode` (mobile numeric keypads lack `-`; unchanged from today).
- Any change to `AmountInput` parsing or to the JSON API.
