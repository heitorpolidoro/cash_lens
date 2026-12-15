VERDICT: APPROVED

## Blocking Findings
None.

## Suggestions
- `lib/cash_lens_web/live/transaction_live/index.html.heex:390` — the unsigned Valor filter renders `AmountInput.to_input_value(@filters["amount"])`, so a URL `?amount=-350` shows `-350,00` until the hook strips it. `money_input_value(@filters["amount"], false)` (already imported from CoreComponents) is the unsigned helper the other unsigned sites use.
- `lib/cash_lens_web/live/installment_live/index.ex:138` — the suggestion prefill uses `Decimal.to_string(Decimal.abs(amount))`, which defaults to `:scientific` and is then parsed again as pt-BR by `.input type="money"`. With a three-decimal value such as `350.000`, `AmountInput.parse` would read it as grouped thousands (350000). `AmountInput.to_input_value(Decimal.abs(amount))` follows spec rule 3 ("suggestion prefill via `to_input_value`") and removes the round trip. Stored amounts have two decimals today, so this cannot happen now.
- `lib/cash_lens/transactions/amount_input.ex:103` — `normalize_params` writes the canonical `"1234.56"` back into params that are later re-rendered through `to_input_value` → `parse`. This is safe for two-decimal output, which the mask always produces. A three-decimal canonical string (`"1.000"` from a typed `1,000`) would be re-read as 1000. Possible hardening: render from the changeset's cast value, or document the invariant.
- `lib/cash_lens_web/live/credit_card_statement_live/index.ex:500` — an unparsable "Nova fatura" total is now rejected with "Valor inválido…". Before, it was silently stored as `nil`. This is an improvement and the mask makes it nearly unreachable, but no test covers it and the behavior registry does not mention it.
- Pre-existing, outside this diff: `test/cash_lens_web/live/installment_live_test.exs:528` and `:749` fail because they hardcode 2026 dates ("Parcela 81 de 360", a 10-parcel loan ending in out/26). Now that the clock reads 2026-12-15 they are stale. These lines are untouched by CL-114, but they should be made clock-independent in a separate task.

## Evidence

Diff reviewed: `git diff master...HEAD`, 33 files, +1457/−132. About 267 of those lines are implementation in 16 files; the rest are tests and docs. The working tree was clean.

Checks run:
- `node --test "assets/js/**/*.test.mjs"`: 28 pass, 0 fail (unsigned cases `-12345`→`123,45` and `+-5`→`0,05` included).
- `mix format --check-formatted`, `mix compile --warnings-as-errors --force`, `mix credo --strict`: all clean.
- `mix test` on the 14 changed test files: 557 tests, 2 failures. Both failures are the stale date tests in the installment file described above; neither touches the CL-114 code paths.

Technical criteria:
- TC-1: `money_mask.js` adds `formatCents(raw, {unsigned})` and the hook reads `dataset.unsigned`. `money_mask.test.mjs` covers the function and the hook in both modes.
- TC-2: hook assertions exist for #1 (balance_live_test), #2–3 (account_live_test), #4 (account_live/index_test), #5 with `data-unsigned` (installment_live_test), #6 (forecast_live_test), #7 (recurring_item_live_test), #8 (transfer_link_component_test), #9 total signed and lines `data-unsigned`, #10 (credit_card_statement_live_test) and #11 with `data-unsigned` (transaction_live_test). Signed inputs are refuted for `data-unsigned`.
- TC-3: the prefill `120,50` is asserted; submitting `12.345,67` gives a final balance of `12345.67`.
- TC-4: amount_input_test covers the `normalize_params` cases.
- TC-5: create `-1.234,56` stores `-1234.56`; edit renders `540,25`/`100,00`; `2.000,00` chains to 2000.00; "Novo saldo" `1.500,25` books 500.25.
- TC-6: installment `80.000,00`, `1.000,50` and `12.000,00` persist and the edit form renders them in pt-BR; forecast and recurring `-1.234,56` persist as `-1234.56`.
- TC-7: the transfer form renders `-123,45`, and the created pair is `-123.45`.
- TC-8: total `-226,32` is stored as is; compra `-1234.56` and crédito `+1234.56` are stored with the right sign; an empty total stores `nil`; the "Aguardando" prefill shows `-226,32`.
- TC-9: the edit total shows `-112,28`, and an unchanged save keeps `-112.28`.
- TC-10: transactions_test covers the masked, Decimal, bare-integer and `abc` cases.
- TC-11: tests assert that closing_day/due_day, day_of_month (forecast and recurring), installments/paid_installments/interest_rate and the three reimbursement searches render without the hook.
- TC-12: the search `350` finds `-350.40` and excludes `-351.00`.
- TC-13: the `list_transactions` call with `Decimal(-100)` plus search is asserted, and the linker lists the exact expense first.

Architecture:
- Parsing lives in `CashLens.Transactions.AmountInput` (domain layer), shared by the LiveViews.
- Rendering is centralised in `CoreComponents.input type="money"` plus `money_input_value/2`.
- The ad-hoc parsers the spec named for removal are gone: `balance_live.parse_decimal`, `credit_card_statement.parse_decimal` with the dot-stripping in `parse_total`, `Decimal.new(typed)` in the account form, and the comma/dot replacement in `filter_by_amount`.
- `filter_by_amount` follows rule 7's per-shape contract, with function-clause dispatch and a fallback clause for unknown shapes.

Security: there is no new input surface. The amount filter uses parameterised Ecto fragments; `String.to_integer` runs only after the bare-integer regex matches.

Behavior registry: the `docs/behavior.md` diff adds exactly the two lines listed under the spec's `## Behavior changes`, with matching wording, paths and tag. Nothing is missing in either direction.
