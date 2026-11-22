# CL-107 — One database transaction per screen load (RLS cost)

## Scope

Today `CashLens.Repo.bound/2` wraps every Repo call made outside a bound
transaction in its own transaction: `BEGIN`, `SELECT set_config('app.current_user_id', …)`,
the query (as a savepoint), `COMMIT` — about four round trips per read. A page
that issues 40 reads pays 40 such wrappers.

This task makes each data-loading LiveView callback (and the dashboard
controller action) of six screens run inside **one** transaction bound to the
pinned user, so the nested Repo calls reuse it (`binding_user/0` already
returns `nil` when `@bound_key` matches the pinned user).

Covered:

- `GET /` — `CashLensWeb.PageController` (dashboard, `DashboardSummary.build/2`).
- `/transactions` — `TransactionLive.Index`.
- `/months/:year/:month` — `MonthLive.Show`.
- `/forecast` — `ForecastLive.Index`.
- `/statements` — `CreditCardStatementLive.Index`.
- `/reimbursements` — `ReimbursementLive.Index`.

Not covered:

- Other LiveViews (`/imports`, `/accounts`, `/automation`, the assistant panel,
  …). `ImportLive` and the assistant make file and Anthropic calls, so they
  must **not** be opted in by this task.
- LiveComponents' own `update/2` / `handle_event/3` and queries issued while
  rendering templates: they keep today's per-call binding.
- The `on_mount` hooks (`PendingImportCount` issues one query, so one bind;
  `UserAuth` reads the user before any pin, so no bind). They are untouched.
- The `CashLensWeb.Plugs.PendingImportCount` plug in the `:browser` pipeline
  (`router.ex:15`). It runs on every HTTP request, before the controller
  action and before the disconnected LiveView mount, and issues one query, so
  one bind. It is untouched; the budgets below count it.
- Removing N+1 query patterns (separate tasks); this task only removes the
  per-query transaction wrapper cost.
- Any change to RLS policies, `with_user/2`, `put_current_user_id/1` or
  `transact/2` semantics.

## Approach

**Behavior.** A new public `CashLens.Repo.scoped/1` runs a zero-arity function
and returns its value unchanged:

```mermaid
flowchart TD
  A["Repo.scoped(fun)"] --> B{"User pinned?"}
  B -- no --> C["Run fun directly (fail-closed: no rows visible)"]
  B -- yes --> D{"Already bound to this user?"}
  D -- yes --> E["Run fun inside the current transaction"]
  D -- no --> F["One transaction: set_config once, run fun, COMMIT"]
  F --> G["Return fun's value"]
  E --> G
  C --> G
```

An exception inside `fun` rolls the transaction back and re-raises; the
`@bound_key` process flag is restored exactly as `transact/2` restores it today.

A small opt-in module (e.g. `CashLensWeb.RlsScopedLive`, `use`d by a LiveView)
wraps that LiveView's `mount/3`, `handle_params/3`, `handle_event/3` and
`handle_info/2` (whichever the module defines) in `Repo.scoped/1`, through
`@before_compile` + `defoverridable` + `super`, so no individual handler is
edited. The five LiveViews listed in Scope `use` it; none other does.
`PageController` overrides `action/2` so the whole dashboard action runs
inside `Repo.scoped/1`.

None of the five LiveViews nor `DashboardSummary` calls an external service,
starts a task, reads files or broadcasts on PubSub today (checked:
no `Anthropic`, `Req`, `File.`, `Task.`, `start_async`, `broadcast` in them).
The opt-in module's moduledoc must state that it must not be used by a
LiveView whose callbacks make such calls (named examples: `ImportLive`,
`AssistantPanelLive`), because the transaction would stay open across them.

Side effect to keep in mind: writes made by one event handler of these screens
now commit together; an exception mid-handler rolls back the handler's earlier
writes too (changeset errors are unaffected — `bound/2` keeps savepoint mode).

**Files touched.**

- `lib/cash_lens/repo.ex` — add `scoped/1` and document it in the moduledoc.
- `lib/cash_lens_web/live/rls_scoped_live.ex` (new) — the opt-in callback wrapper.
- `lib/cash_lens_web/live/transaction_live/index.ex`, `month_live/show.ex`,
  `forecast_live/index.ex`, `credit_card_statement_live/index.ex`,
  `reimbursement_live/index.ex` — one `use` line each.
- `lib/cash_lens_web/controllers/page_controller.ex` — `action/2` override.
- `test/support/query_counter.ex` — add a count of RLS binds **keyed by the
  emitting pid**: telemetry `[:cash_lens, :repo, :query]` events whose query is
  the `set_config` on `app.current_user_id` with a **non-empty** user value (the
  sandbox's reset to `""` is not a bind), recorded for the collecting process
  **and** for processes whose `:"$callers"` contains it (the LiveView process
  under `Phoenix.LiveViewTest`). The result exposes binds per pid (e.g.
  `binds_by_pid: %{pid => n}`) so a test can read one process's share; the
  existing `total`/`by_table` counts are unchanged.
- `test/cash_lens/rls_test.exs` — `scoped/1` cases.
- `test/cash_lens_web/rls_bind_budget_test.exs` (new, `async: false`) — the
  per-screen budgets.
- `docs/behavior.md` — the registry line below, via `scripts/behavior.js`.

**Test criteria.**

- Each of the six screens, seeded with at least a few accounts, categories and
  transactions for the user (so a regression would show several binds):
  - `GET /` issues at most 2 RLS binds (the `PendingImportCount` plug, then
    the whole dashboard action).
  - **Disconnected render**, measured on its own with `get(conn, path)` (the
    whole request runs in the test process): at most 4 binds in the test
    process — the plug, the `PendingImportCount` on_mount hook, `mount`,
    `handle_params`.
  - **Connected mount**, measured around `{:ok, view, _} = live(conn, path)`
    and read as the binds keyed by `view.pid` only (the disconnected phase of
    `live/2` runs in the test process and is excluded by the pid key): at most
    3 — the on_mount hook, `mount`, `handle_params`.
  - **One representative data-reloading event** per LiveView (e.g. a filter on
    `/transactions` and `/statements`, `nav` on `/months`, `search_change` on
    `/reimbursements`, `toggle_active` on `/forecast`), measured around the
    `render_*` call and read as the binds keyed by `view.pid`: at most 1.
- `Repo.scoped/1`: with no user pinned, a read of another user's rows returns
  none and no `set_config` is issued; with a user pinned, three reads inside it
  issue exactly one bind and see only that user's rows; nested `scoped/1` adds
  no bind; an exception inside it re-raises and leaves no bound flag behind.
- The whole existing suite, including `test/cash_lens/rls_test.exs`, passes.

## Behavior changes

- added: Auth, users and ownership — The dashboard and the transactions, month, forecast, statements and reimbursements screens run each data-loading callback in a single RLS-bound transaction. (`lib/cash_lens/repo.ex`) (CL-107)

## Acceptance Criteria

- [ ] **AC-1** — Opening the dashboard, transactions, month, forecast, statements and reimbursements screens, and interacting with them, pays the RLS transaction cost once per load or action instead of once per query.
- [ ] **AC-2** — Users still see only their own data, and code with no user set still sees nothing.
- [ ] **AC-3** — No database transaction stays open while the app talks to an external service or the filesystem.

## Technical Criteria

- [ ] **TC-1** → AC-1 — `test/cash_lens_web/rls_bind_budget_test.exs` passes: `GET /` ≤ 2 binds; each of the five LiveViews ≤ 4 binds on the disconnected render (`get/2`, test process) and ≤ 3 binds in `view.pid` on connected mount (`live/2`).
- [ ] **TC-2** → AC-1 — The same test file asserts ≤ 1 bind in `view.pid` for one data-reloading event on each of the five LiveViews.
- [ ] **TC-3** → AC-2 — `test/cash_lens/rls_test.exs` passes unchanged in its existing cases, plus new `scoped/1` cases: no pin → no rows and no bind; pinned → one bind for several reads and only own rows; nested → no extra bind; raise → flag restored.
- [ ] **TC-4** → AC-3 — Only the five listed LiveViews `use` the scoped wrapper (a grep for its `use` line finds exactly those five files), and none of them nor `DashboardSummary` references `Anthropic`, `Req`, `File.`, `Task.` or `start_async`.
- [ ] **TC-5** → AC-1 — `mix test`, `mix credo --strict` and `mix format --check-formatted` pass.

## Expected Results

- [ ] `test/cash_lens_web/rls_bind_budget_test.exs` passes, asserting ≤ 2 RLS binds for `GET /`, and for each of `/transactions`, `/months/:y/:m`, `/forecast`, `/statements` and `/reimbursements` ≤ 4 on the disconnected render and ≤ 3 in the LiveView process on connected mount.
- [ ] The same test asserts ≤ 1 RLS bind in the LiveView process for one data-reloading event on each of those five LiveViews.
- [ ] `test/cash_lens/rls_test.exs` passes, including new cases showing `Repo.scoped/1` with no pinned user sees no rows and issues no `set_config`.
- [ ] Exactly the five listed LiveViews use the scoped-callback wrapper, and none of them or `DashboardSummary` calls Anthropic, HTTP, `File` or `Task`.
- [ ] The full `mix test` suite, `mix credo --strict` and `mix format --check-formatted` pass.

## Operator Results Coverage

- "At most one BEGIN/set_config/COMMIT triple per mount or event, measured via
  telemetry" → Approach (Test criteria) and Expected Results 1–2. Each data
  callback and each event costs one bind; the budgets add only the binds of
  the untouched plug and on_mount hook, which are separate requests to the
  database outside the screen's own callbacks (listed under Not covered).
- "RLS still isolates users; no pinned user sees no rows" → Approach
  (`scoped/1` test criteria) and Expected Result 3.
- "No transaction held open across external services or the filesystem" →
  Approach (opt-in module, moduledoc warning) and Expected Result 4.

## Out of Scope

- Fixing N+1 queries on these screens.
- Scoping other LiveViews, LiveComponents, or the JSON API.
- Changing the Postgres connection (Docker Desktop latency) or pool settings.
