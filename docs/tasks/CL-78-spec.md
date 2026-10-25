# CL-78 — Screen context core: dashboard, month and forecast

Part 1 of CL-73 (split). CL-79 (transactions) and CL-80 (detail and list
screens) only add route summaries to the module built here.

**Blocked by CL-72.** This task starts from a base branch that already holds
CL-72's panel, its placeholder `CashLens.Assistant.screen_context/3` and its
`test/cash_lens_web/live/assistant_panel_live_test.exs`. Merging in the other
order would let CL-72 overwrite the delegation with its placeholder body, so
`blockedBy` must list CL-72. Operator decision (2026-10-24): `blockedBy` is
`["CL-72"]`, and this worktree is rebased onto CL-72 once CL-72 merges,
before implementation starts.

Contracts this task relies on, from specs already written:

- CL-72 calls `CashLens.Assistant.screen_context(user, path, params)` from the
  panel with the screen's path (no query string) and its decoded query params
  (string keys), and passes the result to `ask/4`.
- CL-77's `ask/4` wraps a non-blank **string** `screen_context` in a
  `<tela_atual>…</tela_atual>` text block. So this task returns a string.

## Scope

1. **`CashLens.Assistant.ScreenContext.screen_context(user, path, params)`**
   returns a plain-text summary (Portuguese labels, `R$` amounts via
   `CashLensWeb.Formatters.format_currency/1`) of what the screen at `path`
   shows the logged-in `user`. It never raises: an exception while building a
   route's summary is rescued, logged with `Logger.warning` (route pattern and
   exception module only, no amounts or names) and answered with the unmapped
   output of item 5.
2. **Route resolution** uses `Phoenix.Router.route_info/4` on
   `CashLensWeb.Router` (method `"GET"`), so the path params come from the
   router, not from hand-written regexes. Summaries are keyed by the route
   pattern (`"/"`, `"/months/:year/:month"`, `"/forecast"`), so later parts add
   one clause per route. The first line of every output is
   `Tela: <screen name> (<path>)`.
3. **Mapped screens in this task:**
   - **`/` — "Dashboard Financeiro".** In this order: current balance total;
     the current month's name with its income, expenses and monthly balance;
     the bankruptcy card (zero date and days, or the trough and its date, or
     the 12-month final balance when neither; the shortfall until salary with
     its salary date when present; "salário principal não marcado" when the
     card would show that hint); the upcoming bills (date, label, amount,
     "(estimativa)" for estimated card bills) as the dashboard lists them,
     with its hidden-count/hidden-total tail; then one line per listed
     account with its balance. Every figure comes from a new
     `CashLensWeb.DashboardSummary.build(user, today)` that returns exactly
     the assigns `PageController.home/2` renders today; `home/2` becomes a
     call to it plus `render/3`.
   - **`/months/:year/:month` — "Fechamento do Mês".** Without a comparison:
     month name and year, Receitas/Despesas/Resultado totals, opening and
     final balances, then income rows and expense rows (name, total, `%`),
     where card-bill payments are already opened into the purchases'
     categories and the "Cartão de Crédito (não detalhado)" row appears as it
     does on screen (CL-69). With a comparison: both months' totals and the
     three deltas, then the screen's union rows (name, base, analysis,
     delta). The comparison appears **only** when the params hold a valid
     `compare_year`/`compare_month` pair, corrected exactly as the screen
     corrects it (a non-chronological pair becomes the previous month). Each
     row section keeps its first 15 rows in screen order and folds the rest
     into one `outras N categorias: R$ X` line. A year/month the screen would
     redirect away from yields the unmapped output of item 5.
   - **`/forecast` — "Previsão de Fluxo de Caixa & Liquidez".** Starting
     balance, final balance in 12 months, the zero date (or "não zera em 12
     meses" with the trough amount and date), the shortfall until salary
     (CL-67) with its salary date when present, the next income date with the
     balance the day before it, and the next 90 days of ruler occurrences
     (date, label, amount, balance after; first 15 then a `mais N` line).
     Built from the same calls the screen makes: `Forecast.project/2` over
     365 days, `BankruptcyCard.assigns_from/4`, `Forecast.next_income_date/1`,
     `Forecast.balance_on/2`, `Forecast.ruler_occurrences/2`.
4. **No duplicated calculation.** The month screen's `parse_period`,
   `base_period`, single-month and comparison builders move from
   `MonthLive.Show` (private) into a new public
   `CashLensWeb.MonthLive.MonthData`; `Show` calls them and keeps only
   navigation and rendering. The dashboard figures come only from
   `DashboardSummary.build/2`. ScreenContext formats; it computes no total,
   delta or percentage itself.
5. **Unmapped route.** A path the router matches but this module has no
   summary for returns exactly one line, `Tela: <Module short name> (<path>)`
   (e.g. `Tela: CategoryLive.Show (/categories/5)`, the LiveView or
   controller module without the `CashLensWeb.` prefix). A path the router
   does not match returns `Tela: desconhecida (<path>)`. No query params are
   echoed.
6. **Caps.** Output never exceeds **60 lines** nor **4000 bytes** (UTF-8
   `byte_size`). When the built text exceeds either, whole lines are kept from
   the top while both caps hold with room for a final line
   `… (resumo cortado: use as ferramentas para ver o restante)`, which is
   then appended. Lines are never split, except a single first line longer
   than the byte cap, which is cut at a character boundary. The result is
   always valid UTF-8.
7. **User scope.** Every read goes through the context functions the screens
   already use, which take `user` and filter through `Ownership.scope/2`; the
   module issues no query of its own. It runs in the caller's process, which
   already has the user pinned for RLS (the LiveView in CL-72).
8. **Wiring.** The body of CL-72's `CashLens.Assistant.screen_context/3`
   (today `%{"path" => path, "params" => params}`) is replaced by a
   delegation that returns `ScreenContext.screen_context/3`'s string. CL-72's
   location guard (leading `/`, 2048-byte limit → `nil`) stays where CL-72
   put it, unchanged.
9. **CL-72's panel test follows the new output.** CL-72's test
   `"sending a message shows thinking and then the reply"` submits
   `location: "/months/2026/9?compare=1"` and asserts the `<tela_atual>`
   block contains `/months/2026/9` and `"compare"` — true only for the
   placeholder map. The location stays as it is; the `"compare"` assertion is
   replaced by: the `<tela_atual>` block contains
   `Tela: Fechamento do Mês (/months/2026/9)`. (`compare=1` is not a valid
   `compare_year`/`compare_month` pair, so no comparison section appears and
   no query param is echoed.) The rest of that test — "Analisando" at once,
   the stubbed reply afterwards, the thinking bubble gone — is unchanged.

Not covered: `/transactions` (CL-79); `/categories/:id`, `/accounts/:id`,
`/recurring_items`, `/installments`, `/statements`, `/balances` (CL-80); the
panel, the location hook and `ask/4` (CL-72, CL-77); any change to what any
screen shows.

## Approach

Files touched:

- `lib/cash_lens/assistant/screen_context.ex` — new: route resolution,
  per-route formatters, unmapped output, caps, rescue.
- `lib/cash_lens/assistant.ex` — CL-72's `screen_context/3` body replaced
  by the delegation (item 8).
- `lib/cash_lens_web/dashboard_summary.ex` — new: `build(user, today)`, the
  body of today's `home/2` and its private helpers.
- `lib/cash_lens_web/controllers/page_controller.ex` — `home/2` calls
  `DashboardSummary.build/2` and renders; helpers move out.
- `lib/cash_lens_web/live/month_live/month_data.ex` — new: period parsing and
  the single/comparison builders moved from `Show`.
- `lib/cash_lens_web/live/month_live/show.ex` — calls `MonthData`.
- `test/cash_lens/assistant/screen_context_test.exs` — new (below).
- `test/cash_lens_web/live/assistant_panel_live_test.exs` — CL-72's test
  "sending a message shows thinking and then the reply": its `"compare"`
  assertion replaced as in item 9; no other test in the file changes.
- `docs/behavior.md` — the line under Behavior changes, in the
  `## Financial assistant` area CL-72 created.
- `AGENTS.md` — file-map lines for `screen_context.ex`,
  `dashboard_summary.ex` and `month_data.ex`.

ScreenContext lives under `CashLens.Assistant` (CL-72's contract) but reads
web-layer screen data (`DashboardSummary`, `MonthData`, `BankruptcyCard`,
`Formatters`, the router). That dependency is accepted: the module describes
screens, and `CashLens.Workers.SyncRecurringWorker` already depends on
`CashLensWeb.RecurringSyncFlash` the same way.

Test criteria (`CashLens.Assistant.ScreenContextTest`, `DataCase`, fixtures
dated from `Date.utc_today()`):

- `"dashboard summary lists balances, month, bills and the bankruptcy card"` —
  the first line is `Tela: Dashboard Financeiro (/)`; a listed account's name
  and formatted balance, the month's formatted income, an upcoming bill's
  label and the bankruptcy line all appear; the figures equal those in
  `DashboardSummary.build/2`'s result.
- `"month summary opens card bills into purchase categories"` — a card
  purchase in category X paid by a bill in the month shows X with its amount
  among the expenses; no comparison section without compare params.
- `"month summary includes the comparison only when it is active"` — with a
  valid `compare_year`/`compare_month` the base month and a delta appear;
  with none, or a malformed pair, they do not; `/months/2026/13` returns the
  unmapped single line.
- `"forecast summary carries projection, zero date and shortfall"` — with a
  projection that crosses zero before a marked salary, the zero date, the
  shortfall amount and the salary date from `Forecast.shortfall_until_salary/1`
  appear formatted.
- `"an unmapped path returns only the screen name and path"` —
  `/categories/<id>` returns exactly one line naming `CategoryLive.Show`;
  `/nope` returns `Tela: desconhecida (/nope)`.
- `"the summary stays within the line and byte caps"` — 80 cash accounts with
  70-character accented names on `/`: at most 60 lines, at most 4000 bytes,
  `String.valid?/1` true, last line is the cut marker, the bankruptcy line is
  still present.
- `"another user's data never appears in a summary"` — user B's account,
  category and recurring item, with distinctive names, are absent from user
  A's `/`, `/months/<this month>` and `/forecast` summaries.
- `"Assistant.screen_context delegates to ScreenContext"`.

Changed test: `assistant_panel_live_test.exs` — `"sending a message shows
thinking and then the reply"` asserts the `<tela_atual>` block contains
`Tela: Fechamento do Mês (/months/2026/9)` in place of `"compare"` (item 9),
and passes.

Every other existing test stays unchanged and green, in particular
`page_controller_test.exs` (including "assigns are limited to what the
simplified dashboard needs"), `dashboard_query_budget_test.exs`,
`month_live_test.exs`, `forecast_live_test.exs`,
`user_scoping_audit_test.exs` and the rest of
`assistant_panel_live_test.exs`. `mix test`, `mix credo --strict` and
`mix format --check-formatted` pass.

No UI changes and no visual question, so no mock: the summary is sent to the
model and CL-72 never displays it.

## Behavior changes

- added: Financial assistant — A message sent from `/`, `/months/:year/:month` or `/forecast` carries a text summary of that screen (at most 60 lines and 4000 bytes) built from the screen's own data for the logged-in user; other routes send only the screen name and path. (`lib/cash_lens/assistant/screen_context.ex`) (CL-78)

## Expected Results

- [ ] The `/` summary shows balances, the current month, upcoming bills and the bankruptcy card from `DashboardSummary.build/2`, in the passing test "dashboard summary lists balances, month, bills and the bankruptcy card".
- [ ] `PageController.home/2` renders through `DashboardSummary.build/2`, `MonthLive.Show` through `MonthData`, and `page_controller_test.exs`, `dashboard_query_budget_test.exs` and `month_live_test.exs` pass unchanged.
- [ ] The month summary opens card bills into purchase categories and shows the comparison only with valid compare params, in the passing tests "month summary opens card bills into purchase categories" and "month summary includes the comparison only when it is active".
- [ ] The `/forecast` summary carries the zero date and the shortfall until salary, in the passing test "forecast summary carries projection, zero date and shortfall".
- [ ] An unmapped or unknown path returns one `Tela: … (<path>)` line, in the passing test "an unmapped path returns only the screen name and path".
- [ ] Oversized data stays within 60 lines and 4000 bytes, in the passing test "the summary stays within the line and byte caps".
- [ ] Another user's data never appears, in the passing test "another user's data never appears in a summary".
- [ ] CL-72's panel test "sending a message shows thinking and then the reply" passes with its `<tela_atual>` block containing `Tela: Fechamento do Mês (/months/2026/9)`.

## Operator Results Coverage

The task arrived with six results from the CL-73 split (none from the
operator directly); each is kept in meaning.

| Original result | Spec section | Returned result |
|---|---|---|
| `/` summary from a dashboard function extracted from PageController, which also calls it | Scope 3 (`/`), 4 | 1, 2 |
| Month per category with CL-69 card opening; comparison only when active | Scope 3 (month), 4 | 2, 3 |
| Forecast projection, zero_date and shortfall from the same Forecast functions | Scope 3 (forecast) | 4 |
| Unmapped route → screen name and path only | Scope 5 | 5 |
| Line and byte caps, oversized-data test | Scope 6 | 6 |
| Two-user scoping test | Scope 7 | 7 |

Result 8 is new: it covers the CL-72 integration (Scope 8, 9).

## Out of Scope

See "Not covered" under Scope.
