VERDICT: APPROVED

## Blocking Findings
None.

## Suggestions
- TC-7: `mix test` shows 8 failures, none caused by this diff. Two are in
  `test/cash_lens_web/live/installment_live_test.exs` (`:699` "listing shows type
  badges…" and `:502` "parcelas pagas reaches a contract…"). They fail the same
  way with master's `lib/` files restored, and they look date-dependent (today is
  2026-11-20, and the 10-month financing from 2026-01 has already finished). The
  other six are in `BalanceAdjusterTest` and `ImportsTest`, modules this diff does
  not touch. These should be tracked separately, because TC-7's "suites pass" can't
  be met literally until they are fixed.
- `latest_amounts_by_pattern/2` (lib/cash_lens/installments.ex) evaluates
  transactions × patterns ILIKE comparisons in one statement. It is fine at the
  current data size (6.3k transactions, about 136 patterns). If the data grows a
  lot, a `pg_trgm` index on `transactions.description` would help. Not needed now.
- `list_active_groups/1` now returns groups that include the progress keys, a
  harmless superset of what it returned before. Its docstring already says so.

## Review details

Diff reviewed: 5 files, +477/−46, of which about 155 lines are lib changes (rest
is spec + tests).

### Architecture
- `load_dynamic_fields/2` delegates to the new `load_dynamic_fields_for/2`, so
  the single-group and batched paths cannot drift, as the spec requires.
- The pattern lookup is a single statement:
  `join unnest(?::text[])` + `ILIKE '%' || pattern || '%'` + `DISTINCT ON pattern`,
  ordered `date DESC, inserted_at DESC`. It reads through
  `Ownership.scope(Transaction, user)`, so tenancy is kept and the tenancy suite
  passes. The match semantics are unchanged: it is still an ILIKE with the
  pattern as a bound parameter, and `%`/`_` still act as wildcards.
- It is skipped when no group needs the lookup (`latest_amounts_by_pattern(_, [])`).
- `put_progress/2` is shared by `get_group_with_progress/2` and the batched
  `list_groups_with_progress/1`. `paid_counts/2` runs one grouped count.
- `InstallmentData.decorate/1` no longer queries.
- Security: patterns are passed as a bound array parameter, so there is no
  interpolation into SQL.

### Technical criteria
- TC-1: the LiveView "query budget (CL-109)" test compares 2 and 20 pattern
  groups, each with linked transactions, and asserts equal totals. It passes.
- TC-2: this is a real-data QA profile, out of scope for static review. It is
  left to QA.
- TC-3: the test compares 1 group with 10 groups, asserts `one == ten` and
  `ten <= 2`. It passes.
- TC-4: 3 `total_amount` groups give exactly 1 query. It passes.
- TC-5: the equivalence test covers total, matching (with a same-date
  `inserted_at` tie, where the later row is created first), unmatched and
  neither, and asserts literal values (100/300, 45/180, nil/nil). It passes.
- TC-6: `list_groups_with_progress/1` is compared with
  `get_group_with_progress/2` on all four fields for partial, complete+finished
  and untouched groups, with ≤3 queries. It passes.
- TC-7: the installment suites ran 147 tests: 145 pass, and the 2 failures are
  pre-existing (see Suggestions). `mix format --check-formatted` is OK.
  `mix credo --strict` reports no issues. Both modules that count queries are
  `async: false`.

### Behavior registry
The spec says "none" and `docs/behavior.md` is unchanged, so they agree.
