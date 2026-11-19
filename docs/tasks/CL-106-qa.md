VERDICT: APPROVED

# CL-106 — QA report

Worktree `.meridian/worktrees/CL-106`, branch head `59dddbc perf(CL-106): batch transfer pair preloads to remove N+1`.
Diff against master: `lib/cash_lens/transactions.ex` (+16/−12) and the new
`test/cash_lens/transfer_query_budget_test.exs` (211 lines); no existing test file touched.

## What changed (observed from the diff, not from reports)

`order_transfer_pair/2` (which preloaded each side of each pair separately) is
gone. Both `list_transfer_suggestions/1` and `list_linked_transfer_pairs/1`
now pipe their pair list into `preload_transfer_pairs/3`, which flattens the
pairs, calls `preload_owned/3` once over the whole list (ownership-scoped
preload queries kept via `owned_preloads/2`), re-chunks by two and orients
each pair with `debit_first/1`. Ordering of the pair list is unchanged
(flat_map + chunk_every(2) preserves it).

## Technical Criteria Checked

- [x] TC-1 — verified via `mix test test/cash_lens/transfer_query_budget_test.exs` (passes) **and** an independent throwaway test I wrote and removed afterwards (30 linked pairs on 3 accounts): `list_linked_transfer_pairs/1` → `%{total: 3, by_table: %{"accounts" => 1, "transactions" => 1, "users" => 1}}`. Constant; one account query for the whole list.
- [x] TC-2 — same method, 30 suggestions: `list_transfer_suggestions/1` → `%{total: 5, by_table: %{"accounts" => 1, "categories" => 2, "transactions" => 1, "users" => 1}}`. Constant (the extra categories query is the transfer-category lookup, not per pair).
- [x] TC-3 — budget test's `GET /transfers` case passes (1+1 vs 10+10 equal and < 40). Independent measurement with 30 linked + 30 suggested pairs: dead render of `/transfers` → `total: 14` (`accounts 3, categories 3, pending_import_rows 2, transactions 3, users 3`). Well under 40 and not growing with pairs.
- [x] TC-4 — `describe "returned pairs"` in the budget test: fixture `higher_id_debit_pair/4` makes the higher-id row the debit (so the pairing query's `a.id < b.id` hands the debit back second and orientation must swap); asserts `[newer, older]` id tuples (date desc), `Decimal.negative?(out.amount)`, `Ecto.assoc_loaded?` for `:account` (linked) and `:account, :category` (suggestions), and `out.account.id == out.account_id`. Read the test and ran it: passes.
- [x] TC-5 — `git diff master...HEAD --stat` on `transactions_transfer_pairing_test.exs`, `transactions_tenancy_test.exs`, `transfer_live_test.exs`: no changes. Ran the four files together: `53 tests, 0 failures`.

## Product Acceptance Criteria

- AC-1 — PASS (TC-1, TC-2, TC-3)
- AC-2 — PASS (TC-4, TC-5)

## Expected Results Checked

- [x] Mounting `/transfers` issues the same QueryCounter total with 10+10 as with 1+1, and fewer than 40 — verified via the budget test (passes) and my own 30+30 measurement (14 table queries).
- [x] `test/cash_lens/transfer_query_budget_test.exs` passes, asserting equal counts for 1 vs 10 pairs for both functions — verified by running it: 5 tests, 0 failures (within the 53-test run above).
- [x] A test asserts debit-first, date desc, `account` preloaded (plus `category` for suggestions) — verified by reading `describe "returned pairs"` and running it.
- [x] Existing transfer tests pass unchanged — verified: diff shows no changes; 53 tests, 0 failures.

## Full suite, formatter, credo

- `mix format --check-formatted`: clean for the task's files (the only complaint was my temporary test file, since deleted).
- `mix credo --strict`: the only 3 warnings were `IO.inspect` in my temporary file, since deleted. Task files clean.
- `mix test` (full): `2640 tests, 3 failures, 5 excluded, 1 skipped`.
  - `CreditCardsTest` "a credit sitting on a card account is never a candidate": `Postgrex.Error 57014 query_canceled` in setup — a sandbox timeout flake; rerunning the file alone gives `93 tests, 0 failures`.
  - `InstallmentLiveTest:688` ("FINANC AUTO" badge) and `:467` ("Parcela 81 de 360" vs rendered "Parcela 82 de 360"): deterministic, reproduce alone, but the file is untouched by this branch, uses `Date.utc_today()` (line 16), and neither `lib/cash_lens_web/live/installment_live*` nor anything outside the transfer screen calls the two changed functions (grep). These are pre-existing date-drift failures unrelated to CL-106 — listed under Suggestions.

## Registry lines checked (`docs/behavior.md` › Transfers)

- Transactions in the `transfer` category with opposite amounts on different accounts are matched into a pair by a shared transfer key — pass (`transactions_transfer_pairing_test.exs` green; my throwaway fixtures were auto-paired by the matcher on insert, which is why the budget test resets `transfer_key` to nil for suggestions).
- A transfer rule creates the mirrored transaction in its destination account — pass (untouched code, transfer rule tests green in the full suite).
- Transfer pairs can be linked and unlinked by hand from a transaction — pass (`transfer_live_test.exs` link/unlink cases green; `load_data/1` after link/unlink still calls the two rewritten functions).
- The transfers screen lists suggested, unmatched and linked pairs — pass (`transfer_live_test.exs` green; dead render of `/transfers` returns 200 with "Central de Transferências" and 30+30 pairs in my measurement).
- `/admin/transfer_rules` redirects to the transfer-rules tab of the Automation Center — pass (untouched; redirect controller tests green in full suite).

Spec `## Behavior changes` is `none`; no registry line failed.

No live browser check against the dev database: `/transfers` is behind
`require_authenticated_user` and I have no credentials; the behaviour was
exercised through the connected LiveView tests and the dead-render budget test
instead.

## Registry file check

No `package.json` in this project, so there is no `test:registry` script; skipped.

## Blocking Findings

None.

## Suggestions

- Pre-existing, unrelated to this task: `test/cash_lens_web/live/installment_live_test.exs:467` and `:688` fail deterministically today (2026-11-19) — the fixtures are anchored to `Date.utc_today()` and the expected "Parcela 81 de 360" / "FINANC AUTO" assertions have drifted. Worth a separate task.
- `CashLens.CreditCardsTest` setup occasionally hits `query_canceled` under the full-suite load (flake, passes alone).
