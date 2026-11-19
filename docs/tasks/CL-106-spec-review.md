VERDICT: APPROVED

Round 1 (full review) of `docs/tasks/CL-106-spec.md`.

## What was checked

- **Code under change.** `lib/cash_lens/transactions.ex`:
  `list_linked_transfer_pairs/1` (2297–2313) preloads `[:account]` per side per
  pair; `list_transfer_suggestions/1` (2087–2094) maps `order_transfer_pair/2`
  (2149–2153), which preloads `[:account, :category]` per side. `preload_owned/3`
  (114) is `Repo.preload(structs, owned_preloads(...))`, so passing a flattened
  list batches into one query per association while keeping `owned_query/2`
  scoping. The spec's approach is implementable as written.
- **Callers.** Only `TransferLive.Index.load_data/1` (index.ex:162–172) and the
  three named test files call the two functions; `order_transfer_pair/2` is
  private. Return shape is unchanged, so no caller breaks.
- **QueryCounter.** `test/support/query_counter.ex` exists, skips source-less
  statements and counts only the collecting process; precedent usage in
  `accounting_test.exs` (equal totals for 2 vs 6 rows) matches TC-1/TC-2.
- **TC-3 feasibility.** `mount/3` calls `load_data/1` unconditionally, so the
  dead render (which runs in the test process) exercises both functions and is
  counted; the test is not vacuous.
- **Behavior registry.** Area `Transfers`: "The transfers screen lists
  suggested, unmatched and linked pairs." The spec keeps that behavior;
  `## Behavior changes: none` is correct.
- **Mock.** No user-visible change; no mock required.
- **Criteria links.** AC-1 ← TC-1, TC-2, TC-3; AC-2 ← TC-4, TC-5. Each TC
  links to exactly one existing AC; no repeated ids; each TC is mechanically
  verifiable and proves its AC.
- **Expected results.** Four single-sentence, mechanically verifiable results,
  all produced by the spec's Approach/Test criteria.
- **Operator results.** All three operator results survive: bounded constant
  query count (result 1 / TC-3; "~480 pairs, under 40" was an "e.g." and the
  1-vs-10 equality plus < 40 proves the same property), constant-count test
  (result 2 / TC-1, TC-2), same accounts/order/debit-first + existing tests
  pass (results 3, 4 / TC-4, TC-5).
- **Scope.** One function pair in one module plus tests — a single PR.
- **Language.** English throughout.
- **Global rules.** None added.

## Blocking Findings

None.

## Suggestions

- `## Operator Results Coverage` says "The task's `operator_expected_results`
  is empty"; it is not (three operator results exist). The mapping table is
  still correct — only the sentence is wrong.
- TC-3 / Test criteria say "mounts `/transfers` (connected)". `QueryCounter`
  only counts the test process, so the connected mount (LiveView process) is
  not counted — only the dead render is. Worth a note so the implementer does
  not try to count the LiveView process or expect the connected mount in the
  total.
- TC-4's fixture "where the higher-id row is the debit": transaction ids are
  UUIDs, so the test has to pick the debit after inserting (e.g. compare ids,
  then set amounts) rather than rely on insertion order.
