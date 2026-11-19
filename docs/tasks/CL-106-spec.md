# CL-106 — Transfers: eliminate the N+1 when loading linked pairs

## Scope

`/transfers` issues ~3,900 statements per render (~1.3–1.9 s) because two
context functions preload associations one transaction at a time:

- `Transactions.list_linked_transfer_pairs/1` (`lib/cash_lens/transactions.ex`
  ~2297) calls `preload_owned(a, user, [:account])` and the same for `b` on
  each of ~482 pairs → ~964 account queries (each wrapped in the RLS
  BEGIN/set_config/COMMIT in production).
- `Transactions.list_transfer_suggestions/1` maps `order_transfer_pair/2`
  (~2149) over every suggestion, which preloads `[:account, :category]` on
  each side separately → 4 queries per suggestion.

This task makes both functions preload their associations **once for the
whole result list**, so their query count is constant in the number of pairs.
Return shape, ordering and data stay identical.

Not in scope:

- Paginating or collapsing the linked-pairs history (would change the UI; a
  separate task if still wanted after this fix).
- The `TransferLive.Index` double render (dead + connected) and the
  `load_data/1` rerun after each action — both become cheap once each call is
  constant-cost; they are not changed.
- `list_unmatched_transfers_without_suggestion/2` and
  `list_transfer_link_candidates/2` — they already preload in the query.
- Any other page from the 2026-11-19 slowness investigation (installments,
  RLS round-trips, transactions page size).

## Approach

**Behavior.** Both functions still return `{tx_out, tx_in}` tuples sorted by
date desc, with the negative-amount transaction first. Linked pairs carry
`account` preloaded (as today); suggestions carry `account` and `category`
preloaded (as today). Preloads stay restricted to the user's own rows (the
`owned_query/2` scoping is kept). The only change is how the preloads are
issued: the pairs' transactions are flattened into one list, preloaded with a
single `preload_owned/3` call (Ecto batches a list preload into one query per
association), then re-paired in the original order and debit-first oriented.
Equivalently, the preload may be folded into the pairing query itself with
joins (`join` + `preload: [account: acct_a]`), as long as ownership scoping
holds. The debit-first orientation is extracted into one helper shared by both
functions, so it cannot drift between them.

**Files touched.**

- `lib/cash_lens/transactions.ex` — `list_linked_transfer_pairs/1` and
  `list_transfer_suggestions/1` preload over the whole list; `order_transfer_pair/2`
  no longer queries (becomes a pure orientation helper, or is replaced by one).
- `test/cash_lens/transfer_query_budget_test.exs` (new, `async: false`) —
  query-budget tests using `CashLens.QueryCounter` (`test/support/query_counter.ex`).
- `test/cash_lens/transactions_transfer_pairing_test.exs` — add a test that
  linked pairs come back debit-first with both accounts preloaded, if not
  already covered.

**Test criteria.**

- For each of `list_linked_transfer_pairs/1` and `list_transfer_suggestions/1`:
  count queries with `QueryCounter.count/1` for a user with 1 pair, then for a
  user with 10 pairs (on ≥ 3 accounts); the totals are equal.
- A LiveView test mounts `/transfers` (connected) for a user with 1 linked pair
  + 1 suggestion and for one with 10 of each; `QueryCounter` totals are equal
  and below 40.
- Returned pairs: debit (negative amount) first, `account` loaded on both sides
  (`category` too for suggestions), sorted by date desc — asserted on a fixture
  where the higher-id transaction is the debit, so orientation is exercised.
- Existing tests in `transactions_transfer_pairing_test.exs`,
  `transactions_tenancy_test.exs` and `test/cash_lens_web/live/transfer_live_test.exs`
  pass unchanged; `mix precommit` (or format + credo + test) is clean.

## Behavior changes

none

## Acceptance Criteria

- [ ] **AC-1** — The Transfers page loads with a fixed amount of database work, no matter how many linked or suggested pairs the user has.
- [ ] **AC-2** — The Transfers page shows exactly the same suggested and linked pairs as before: same accounts, same order, outgoing side first.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `test/cash_lens/transfer_query_budget_test.exs`: `list_linked_transfer_pairs/1` issues the same `QueryCounter` total for 1 pair and for 10 pairs.
- [ ] **TC-2** → AC-1 — Same file: `list_transfer_suggestions/1` issues the same `QueryCounter` total for 1 suggestion and for 10 suggestions.
- [ ] **TC-3** → AC-1 — Same file: mounting `/transfers` with 10 linked pairs + 10 suggestions issues the same `QueryCounter` total as with 1 + 1, and fewer than 40.
- [ ] **TC-4** → AC-2 — A test asserts both functions return debit-first tuples, sorted by date desc, with `account` preloaded on both sides (and `category` for suggestions), on a fixture where the higher-id row is the debit.
- [ ] **TC-5** → AC-2 — `transactions_transfer_pairing_test.exs`, `transactions_tenancy_test.exs` and `transfer_live_test.exs` pass without modification to their existing assertions.

## Expected Results

- [ ] Mounting `/transfers` issues the same `QueryCounter` total with 10 linked pairs + 10 suggestions as with 1 + 1, and fewer than 40 queries.
- [ ] `test/cash_lens/transfer_query_budget_test.exs` passes, asserting `list_linked_transfer_pairs/1` and `list_transfer_suggestions/1` each issue an equal query count for 1 vs. 10 pairs.
- [ ] A test asserts both functions return debit-first pairs sorted by date desc with `account` preloaded (plus `category` for suggestions).
- [ ] Existing transfer tests (`transactions_transfer_pairing_test.exs`, `transactions_tenancy_test.exs`, `transfer_live_test.exs`) pass unchanged.

## Operator Results Coverage

The task's `operator_expected_results` is empty; the three results on the task
(written at capture) map as follows:

| Task result | Spec section | Returned result |
|---|---|---|
| `/transfers` query count bounded (under 40 with ~480 pairs) | TC-3 | 1 |
| Test asserts constant queries for 1 vs. many pairs | TC-1, TC-2 | 2 |
| Same accounts, ordering, debit-first; existing tests pass | TC-4, TC-5 | 3, 4 |

Note: `QueryCounter` skips source-less statements (BEGIN/set_config/COMMIT),
so the "< 40" test budget counts table queries only; the production statement
count also drops proportionally since the RLS wrapper multiplies a now-constant
number of queries.

## Out of Scope

Pagination/collapsing of the history tab, the LiveView double render, and the
other pages from the 2026-11-19 performance investigation.
