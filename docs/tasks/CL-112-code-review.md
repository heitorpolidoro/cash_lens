VERDICT: APPROVED

# CL-112 — Code review

Reviewed `git diff master...HEAD` on branch `meridian/CL-112` (2 commits, 36 files,
+1871 / −86; working tree clean before this report was written).

## Blocking Findings

None.

## Not attributable to this diff, but the operator should know

- **TC-9: `mix quality_check` does not end green today — 2899 tests, 2 failures.**
  Compile (`--warnings-as-errors`), `deps.unlock --unused`, `format --check-formatted`
  and `credo --strict` all passed (the alias reached the `test` step). The two
  failures are both in `test/cash_lens_web/live/installment_live_test.exs`, which
  this branch does not touch, nor does it touch any installments code:
  - `installment_live_test.exs:749` — a 10-installment contract starting
    `~D[2026-01-15]` is expected in the listing; it paid off in Oct/2026.
  - `installment_live_test.exs:528` — expects `Parcela 81 de 360` / `279 restantes`
    anchored on Sep/2026; today it renders `Parcela 83 de 360 · 277 restantes`.

  Both assert against hard-coded 2026 dates and the wall clock (run date
  2026-12-16), and they fail identically when the file is run alone. I did not run
  the suite on `master` (the review is confined to the worktree), so "fails on
  master too" is inferred from the untouched files and the date-dependent
  assertions, not observed. Every CL-112 test passed. The Expected Result
  "`mix quality_check` passes" will stay red at QA until those two tests are fixed
  in a separate task.

## Technical criteria

| TC | Code | Test | Result |
|---|---|---|---|
| TC-1 | `accounts/account.ex` (`@supported_currencies`, cast, `validate_inclusion`); migration `NOT NULL DEFAULT 'BRL'` | `accounts_test.exs:392` (default, USD/EUR accepted, XYZ rejected) | met |
| TC-2 | `account_live/form_component.ex` (`#account-currency-field`, label `Moeda`, three options) | `account_live/index_test.exs:192-230` (options, BRL selected, save USD, `assert_enqueued`) | met |
| TC-3 | `exchange_rates/client.ex` | `client_test.exs` (200, integer rate, 500, timeout, no `rates.BRL`, non-positive rate) | met |
| TC-4 | `workers/refresh_exchange_rates_worker.ex` | worker test: two holders / one USD request, failed fetch keeps row and returns `{:error, _}`, BRL-only makes no request, closed accounts count, disabled users skipped | met |
| TC-5 | `config/config.exs` Cron entry; `Application.enqueue_boot_jobs/0` | `application_test.exs` (flag on/off, test env off, config.exs read back) | met |
| TC-6 | `Accounts.get_total_balance/1`, `Accounting.get_historical_balances/2`, `DashboardSummary`, `BalanceData.totals/2`, `MonthData.consolidated_balances/3`, `Forecast` starting balance, `AccountLive.Index.bank_total/3` | `currency_conversion_test.exs:52-114`; `index_test.exs:237-245` (`R$ 1.500,00`, investment `R$ 500,00`) | met |
| TC-7 | `ExchangeRates.convert/3` → `nil`, `warn_missing/2` | `currency_conversion_test.exs:116-143`; `index_test.exs:254` | met |
| TC-8 | migration (ENABLE + FORCE RLS, `user_isolation`, unique `(user_id, currency)`), `Ownership.domain_schemas/0`; `Privacy.@owned` derives from it | `rls_test.exs` (`exchange_rates` in `@tables`), `exchange_rates_test.exs:74`, `user_scoping_audit_test.exs` untouched and passing | met |
| TC-9 | — | see the note above | lint/format/credo green; 2 unrelated date-dependent test failures |

## Behavior registry

`docs/behavior.md` diff matches the spec's `## Behavior changes` one for one: one
line added under Accounts, two added under Balances and accounting, and the
forecast line changed. No unlisted registry change.

## Other checks

- **Architecture:** conversion lives in one context (`ExchangeRates`) and every
  total calls `sum_in_brl/3`; reads go through `Ownership.scope/2`; the worker
  pins each user with `Repo.with_user/2`. `AGENTS.md` updated.
- **Security:** the currency sent to Frankfurter is constrained by
  `validate_inclusion`; no secret, no key; rate must be a positive number in both
  the client and the changeset; tests never reach the network (`Req.Test`).
- **Migration:** reversible, `down/0` drops policy, table and column.
- **Spec drift, harmless:** Scope item 5 mentions `monthly_balance` "(its
  `initial_balance_total`)"; on this code base `monthly_balance` is
  `summary.income − summary.expenses`, a transaction flow that the spec puts out
  of scope, so leaving it unconverted is correct.

## Suggestions

- `workers/refresh_exchange_rates_worker.ex:92` — `enqueue/0` documents "Never
  fails the caller" but only handles `{:error, _}`; `Oban.insert/1` raises when the
  database is unreachable, which at boot (`application.ex:45`) would now abort
  application start. Consider a `rescue` that logs and returns `:ok`.
- `workers/refresh_exchange_rates_worker.ex:75` — a failed `upsert_rate/3` is
  logged but the job still returns `:ok`; counting it as a failure would let Oban
  retry.
- `balance_live/balance_data.ex:112` — `rates_of_owner/2` builds a bare
  `%User{id: user_id}` from the first row so `totals/1` keeps working without
  rates. `load/2` always passes rates; making `rates` a required argument would
  drop this fallback.
- `test/cash_lens/currency_conversion_test.exs:61,74` — "converts every column"
  and "monthly balance … converted" only assert zeros for income / expenses /
  transfers / monthly balance, so they would pass without conversion. A USD
  transaction in the fixture would make them meaningful.
- `accounting.ex:441` — `get_historical_balances/2` now loads every month and
  applies `limit` in memory (previously `LIMIT` in SQL). Fine at this data size;
  worth a date filter if history grows.
- `dashboard_summary.ex:91` and `forecast.ex:1048` both warn about a missing rate
  on one dashboard load (the forecast call does not pass `warn: false`).
