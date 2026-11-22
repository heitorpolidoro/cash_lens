VERDICT: NEEDS_REVISION

Task: CL-107 — Uma transação de banco por carregamento de tela (custo do RLS)
Mode: round 1 (full review)

## Blocking Findings
- Expected Result 1 / TC-1 / Test Criteria (lines 100-103, 125, 133): The spec asserts that `GET /` issues ≤ 1 RLS bind and disconnected render of each of the five LiveViews issues ≤ 3 binds. However, `CashLensWeb.Plugs.PendingImportCount` runs in the `:browser` plug pipeline (`lib/cash_lens_web/router.ex:15`) on every HTTP request under `scope "/"`, executing `Transactions.count_pending_rows/1` outside the controller action and outside LiveView callbacks. Because the spec explicitly treats `PendingImportCount` as untouched (lines 31-32), `GET /` executes 2 RLS binds (1 in `Plugs.PendingImportCount` + 1 in `PageController.action/2`), and disconnected renders execute 4 RLS binds (1 in `Plugs.PendingImportCount` + 1 in `PendingImportCount.on_mount/4` + 1 in `mount/3` + 1 in `handle_params/3`). The test assertions will fail mechanically as written. The spec must either correct the budgets (`GET /` ≤ 2, disconnected render ≤ 4, connected mount ≤ 3) or adjust the approach to wrap the plug pipeline.
- Approach / Test Criteria (lines 85-90, 101-103): The spec specifies extending `QueryCounter` to count telemetry events from the collecting process and caller processes (`:"$callers"`). In `Phoenix.LiveViewTest`, `live(conn, path)` executes both the disconnected render in the test process and the connected mount in the LiveView process. Tallying both together without process attribution produces the sum of both phases (6–7 binds), preventing `rls_bind_budget_test.exs` from asserting the separate budgets (≤ 3 on connected mount vs disconnected render). The spec must specify how `QueryCounter` attributes or separates binds per process (or how tests isolate disconnected and connected phases).

## Suggestions
- None.

## Evidence
- `lib/cash_lens_web/router.ex` lines 15, 83-85, 97-104: `pipeline :browser` includes `plug CashLensWeb.Plugs.PendingImportCount`. `scope "/"` routes (`PageController.home` and `live_session :default`) pipe through `:browser`.
- `lib/cash_lens_web/plugs/pending_import_count.ex`: executes `Transactions.count_pending_rows/1` when `conn.assigns[:current_user]` is set. `Transactions.count_pending_rows/1` uses `Repo.aggregate(:count)`, which invokes `bound/2` and executes a `set_config` transaction.
- When `PageController.action/2` wraps `DashboardSummary.build/2` in `Repo.scoped/1`, that is a second `set_config` transaction, giving 2 binds for `GET /`.
- In LiveView disconnected render (`get(conn, path)`), `Plugs.PendingImportCount` executes in the plug pipeline (bind 1), `CashLensWeb.PendingImportCount.on_mount/4` executes in the LiveView mount (bind 2), `mount/3` executes wrapped in `Repo.scoped/1` (bind 3), and `handle_params/3` executes wrapped in `Repo.scoped/1` (bind 4), giving 4 binds.
- In LiveView connected mount, the browser plug does not run on socket connect, so only the `on_mount` hook, `mount/3`, and `handle_params/3` run (3 binds). However, `Phoenix.LiveViewTest.live/2` performs both the disconnected request and the socket connection. Without separating collecting process and `$callers` counts in `QueryCounter`, measuring `live/2` aggregates both phases.
