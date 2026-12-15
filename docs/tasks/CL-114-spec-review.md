VERDICT: APPROVED

Round 2 (findings-only re-review) of CL-114.

## Prior finding verification

Prior finding: `Transactions.filter_by_amount/2` (rule 7) broke the reimbursement
search (integer term range) and the reimbursement linker (negative `Decimal`).

Resolved. Checked against the code:

- `lib/cash_lens/transactions.ex:509` today strips the sign, uses an exact
  `abs(amount) ==` match when a dot is present and a `[n, n+1)` range for a bare
  integer.
- `reimbursement_live/index.ex:1438` `numeric_term/1` sends `"350"` or `"84.20"`
  (comma replaced by dot). Rule 7 now keeps the bare-integer range (`"350"` →
  `350.00 ≤ abs < 351.00`), and `"84.20"` goes through `AmountInput.parse/1`,
  which reads it as 84.20 (`validate_number` path). Same result as today.
- `reimbursement_link_component.ex:175` sends `Decimal.mult(target, -1)`. Rule 7
  says a `Decimal` compares `abs(amount) = abs(value)`, so it still matches.
- `transaction_live/index.ex:1269` (transfer linker, a signed `Decimal`) is
  named and gets the same treatment.
- Both reimbursement files appear under Files touched as "no code change", and
  their test files are in Tests and in `declared_files`.
- TC-12 (search `"350"` finds `-350.40`) and TC-13 (the linker's exact call
  with a negative `Decimal` returns the `-100.00` expense) add a test for each
  caller. TC-10 covers each input shape the filter accepts.
- The Behavior changes section has a line for the filter contract. Expected
  result #8 covers both callers.

Consistency pass on the changed sections (Scope paragraph, rule 7, Files
touched, Behavior changes, TC-10..13, ER #8): I found no new contradiction.
Every TC links to one AC that exists, and every AC has a TC. There are 8
expected results. The operator result "Day, parcel-count and interest-rate
fields still render `type="number"` without the hook" is kept: it was merged
into ER #2 and TC-11.

## Blocking Findings
None.

## Suggestions
- Rule 7 says the `"1.234"` → 1234 reinterpretation affects only "non-UI
  callers". The reimbursement "Marcar Despesa como Reembolsável" search is a UI
  caller that can produce it too: typing `1,500` becomes `"1.500"` through
  `numeric_term/1`. Today that matches 1.5 (nothing); afterwards it matches
  1500.00. This is harmless and probably better, but the wording should name
  that caller.
- Rule 7 changes another edge case: a whole `Decimal` such as `Decimal.new(350)`
  used to hit the integer range and is now an exact match. No current caller
  passes one, because the linkers pass amounts read from the DB with 2 decimals
  or values rounded to 2 decimals. A one-line note would still help.
- `"350."` (trailing dot) used to match 350. `AmountInput.parse/1` rejects it,
  so it now applies no filter. This is negligible.
- The first Behavior changes line says "the statement's Valor filter", but the
  Valor filter is on `/transactions` (Scope #11). The wording should say that.
