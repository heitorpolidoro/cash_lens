# CL-106 — spec generator report

Spec: `docs/tasks/CL-106-spec.md`. No mock (no user-visible change).

## Evidence

- `lib/cash_lens/transactions.ex:2297-2313` — `list_linked_transfer_pairs/1` runs one pairing query, then `preload_owned/3` per side per pair (2 queries/pair, `[:account]`).
- `lib/cash_lens/transactions.ex:2087-2094, 2149-2153` — `list_transfer_suggestions/1` maps `order_transfer_pair/2` which calls `preload_owned(a|b, user, [:account, :category])` (4 queries/suggestion).
- `preload_owned/3` (line 114) is `Repo.preload(structs, owned_preloads(...))`; passing a list batches into one query per association, so flattening pairs and preloading once is a minimal fix that keeps ownership scoping.
- Only caller: `CashLensWeb.TransferLive.Index.load_data/1` (plus tests). `list_unmatched_transfers_without_suggestion/2` already preloads in-query.
- `test/support/query_counter.ex` exists (`CashLens.QueryCounter.count/1`), skips nil-source statements; used by `dashboard_query_budget_test.exs` — the new budget test follows that pattern.
- Behavior registry, area Transfers: "The transfers screen lists suggested, unmatched and linked pairs." — unchanged; Behavior changes: none.

## Decisions

- Pagination/collapsing the linked list left out of scope (UI change; unnecessary once queries are constant).
- Test budget "< 40" measured with QueryCounter (table queries only).
- No questions for the operator.

STORY_POINTS: 2
