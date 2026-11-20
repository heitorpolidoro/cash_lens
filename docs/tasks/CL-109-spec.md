# CL-109 — Installments: remove the N+1 in load_dynamic_fields

## Scope

`Installments.list_installment_groups/1` loads the user's groups in one query,
then maps `load_dynamic_fields/2` over every one of them. For each group that
has no `total_amount` but has a `description_pattern`, that runs one
`ILIKE '%pattern%'` query for the latest matching transaction. With 136 groups
that is one query per group, and each query outside a transaction costs four
statements (BEGIN, `set_config`, query, COMMIT — `CashLens.Repo.bound/2`).

The `/installments` screen multiplies it: `InstallmentLive.InstallmentData.load/2`
calls `list_installment_groups/1` once, then `decorate/2` calls
`Installments.get_group_with_progress/2` **per group** (a group fetch, a second
`load_dynamic_fields/2`, and a `count` of linked transactions — up to three
queries per group), and `monthly_commitment/2`, `outstanding_balance/2`,
`cash_flow_relief/2` and `monthly_projection/3` each call
`list_installment_groups/1` again. The result is ~1,100 statements and ~400 ms
per dead render.

This task covers:

1. **Batch the dynamic fields.** Computing the dynamic fields for a list of
   groups issues at most one query, whatever the number of groups.
   `list_installment_groups/1` uses it, so it issues a constant number of queries
   (the group query plus at most one batched transaction query).
2. **Batch the progress on the installments screen.** The screen gets the
   per-group progress fields (`paid_count`, `remaining_count`, `is_completed`,
   `is_finished`) for all groups with a constant number of queries instead of one
   `get_group_with_progress/2` call per group. `list_active_groups/1`, which has
   the same per-group loop, uses the same batched path.

It does **not** cover:

- Collapsing the five `list_installment_groups/1` calls of one `/installments`
  load into one (passing the groups into `monthly_commitment` & co.). With the
  batching above each call is constant-cost, and the budget below is met
  without it.
- Running a whole page load inside one RLS transaction (CL-107).
- Persisting the parcel amount on the group (the alternative named in the task
  justification); values stay computed at read time.
- Changing what a "matching transaction" is: same `ILIKE '%pattern%'`
  semantics (including `%`/`_` inside the pattern acting as wildcards, as today),
  no `amount < 0` filter added, same ordering.
- `/transactions`, forecast or the API changing in any visible way — they get
  faster only because they call `list_installment_groups/1`.

## Approach

**Behavior.** For a list of groups, the dynamic fields are resolved as today,
group by group, but from one lookup:

- group with `total_amount` → `installment_amount = round(total_amount / installments, 2)`, no query needed;
- group without `total_amount` but with `description_pattern` → the latest of the
  user's transactions whose description `ILIKE '%' || pattern || '%'`, ordered
  `date DESC, inserted_at DESC` (the exact current order). If found,
  `installment_amount = abs(amount)` and `total_amount = installment_amount * installments`;
  if none, the group is returned unchanged;
- neither → unchanged.

The lookup for all pattern groups is a single SQL statement (a `LATERAL` join
with `LIMIT 1` per pattern, or `DISTINCT ON` over group/pattern — the
developer's choice) and is skipped entirely when no group needs it. It reads
transactions through `Ownership.scope(Transaction, user)`, so another user's
transactions never feed a group (the existing tenancy test at
`test/cash_lens/installments_tenancy_test.exs` keeps holding).

`load_dynamic_fields/2` keeps its public single-group signature and result
(used by `get_installment_group!/2`, create/update, `find_matching_group/2` and
the tenancy test); it should delegate to the batched path so both cannot drift.
The comment on `latest_amounts/2` that cites `load_dynamic_fields/1` stays true.

The progress fields are computed for all groups from one grouped
`count(*) … GROUP BY installment_group_id` over the user's scoped transactions;
`is_finished` stays the pure date check. `get_group_with_progress/2` keeps its
single-group contract for its other callers (`transactions.ex`,
`transaction_live/index.ex`).

**Files touched.**

- `lib/cash_lens/installments.ex` — a batched dynamic-fields function used by
  `list_installment_groups/1` and by `load_dynamic_fields/2`; a batched
  "groups with progress" function (public, documented); `list_active_groups/1`
  uses it.
- `lib/cash_lens_web/live/installment_live/installment_data.ex` — `load/2`
  decorates from the batched groups-with-progress list; `decorate/2` no longer
  queries per group.
- `test/cash_lens/installments_test.exs` — query-count and equivalence tests
  (below).
- `test/cash_lens_web/live/installment_live_test.exs` — a query budget on the
  `/installments` render.

**Test criteria.** Query counts use `CashLens.QueryCounter` (counts only
sourced statements of the calling process, so the RLS BEGIN/COMMIT are not in
the test tally); the modules asserting counts are `async: false`, as the
counter's docs require.

**Real-data check (QA).** With the local dev database up, run the read-only
in-process profile used in the 2026-11-19 investigation: a `mix run --no-start`
script that starts Repo/PubSub/Endpoint (`server: false`, Oban not started),
issues a `Phoenix.ConnTest` GET of `/installments` with
`Plug.Test.init_test_session(user_id: …, session_nonce: …)` for the operator's
user, and counts **every** `[:cash_lens, :repo, :query]` event in that process
(RLS wrapper statements included). The script is a throwaway, not committed.

## Behavior changes

none

## Acceptance Criteria

- [ ] **AC-1** — The installments screen loads with a fixed, small number of database statements, however many commitments the user has.
- [ ] **AC-2** — Every commitment shows the same parcel value, total, progress and status as before the change.
- [ ] **AC-3** — Other screens that list commitments (transactions, forecast, API) also stop issuing one query per commitment, with unchanged results.

## Technical Criteria

- [ ] **TC-1** → AC-1 — A test in `test/cash_lens_web/live/installment_live_test.exs` renders `/installments` with 2 and with 20 pattern-based groups (each with linked transactions) and asserts the same `QueryCounter` total for both.
- [ ] **TC-2** → AC-1 — The real-data profile described under "Real-data check" counts fewer than 100 statements for one `/installments` dead render.
- [ ] **TC-3** → AC-3 — A test in `test/cash_lens/installments_test.exs` asserts `list_installment_groups/1` issues the same `QueryCounter` total with 1 group and with 10 pattern-based groups, and at most 2 queries in total.
- [ ] **TC-4** → AC-3 — `list_installment_groups/1` with only `total_amount` groups (no pattern lookup needed) issues exactly 1 query.
- [ ] **TC-5** → AC-2 — A test in `test/cash_lens/installments_test.exs` builds a mix of groups (with `total_amount`; with a pattern and several matching transactions on different dates, including a same-date tie broken by `inserted_at`; with a pattern matching nothing; with neither) and asserts each group's `installment_amount` and `total_amount` from `list_installment_groups/1` equal `load_dynamic_fields/2` on that group alone, and the expected literal values.
- [ ] **TC-6** → AC-2 — The batched groups-with-progress function returns, for every group, the same `paid_count`, `remaining_count`, `is_completed` and `is_finished` as `get_group_with_progress/2` (test in `test/cash_lens/installments_test.exs`).
- [ ] **TC-7** → AC-2 — The existing suites pass unchanged: `mix test test/cash_lens/installments_test.exs test/cash_lens/installments_apply_test.exs test/cash_lens/installments_tenancy_test.exs test/cash_lens/installments_scope_guard_test.exs test/cash_lens_web/live/installment_live_test.exs`, then the full `mix test`, `mix credo --strict` and `mix format --check-formatted`.

## Expected Results

- [ ] `list_installment_groups/1` issues the same number of queries (at most 2) for 1 group and for 10 pattern-based groups, asserted with `CashLens.QueryCounter` in `test/cash_lens/installments_test.exs`.
- [ ] Rendering `/installments` with 2 and with 20 pattern-based groups issues the same `QueryCounter` total, asserted in `test/cash_lens_web/live/installment_live_test.exs`.
- [ ] For groups with `total_amount`, with a matching `description_pattern`, with a non-matching pattern and with neither, `installment_amount` and `total_amount` from `list_installment_groups/1` equal the single-group `load_dynamic_fields/2` result, asserted by a new test.
- [ ] The batched progress used by `/installments` gives every group the same `paid_count`, `remaining_count`, `is_completed` and `is_finished` as `get_group_with_progress/2`, asserted by a new test.
- [ ] The existing installment suites (context, apply, tenancy, scope guard, LiveView) and the full `mix test` pass.
- [ ] One `/installments` dead render against the local dev data counts fewer than 100 `[:cash_lens, :repo, :query]` events, RLS wrapper statements included.

## Out of Scope

- Passing one group list through `monthly_commitment/2`, `outstanding_balance/2`, `cash_flow_relief/2` and `monthly_projection/3`.
- One RLS transaction per page load (CL-107).
- A stored parcel amount on `installment_groups` (no migration).
- Any change to which transactions match a pattern.
