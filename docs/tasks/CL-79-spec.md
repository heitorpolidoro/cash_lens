# CL-79 — Screen context for transactions, with filters kept in the URL

Part 2 of CL-73 (split). **Blocked by CL-78**, which builds
`CashLens.Assistant.ScreenContext` (route resolution by router pattern, the
`Tela: <name> (<path>)` first line, the 60-line / 4000-byte caps, the rescue to
the unmapped output) on top of CL-72's panel. This task adds the `/transactions`
summaries to that module and makes the screen's filters live in the URL, which
is what the panel sends (CL-72 reads `window.location.pathname +
window.location.search` at submit and passes the decoded query params, string
keys, to `screen_context/3`).

## Scope

1. **One filter module.** A new public `CashLensWeb.TransactionLive.Filters`
   owns what `TransactionLive.Index` keeps privately today: the default filter
   map, `filters_active?`, `map_filters` and `sync_period`. It adds:
   - `from_params(params)` — builds the filter map from defaults plus the
     whitelisted keys of `params`: `search`, `account_id`, `category_id`,
     `date`, `date_from`, `date_to`, `amount`, `sort_order`, `type`, `month`,
     `year`, `unmatched_transfers`. Any other key (including `period`, which is
     always recomputed by `sync_period`) is dropped. A value that is not a
     binary, or is invalid, falls back to its default:
     `sort_order` ∈ `asc`/`desc` (else `desc`); `type` ∈ `debit`/`credit`;
     `month` an integer 1–12, stored without leading zero; `year` four digits;
     `date`, `date_from`, `date_to` valid ISO-8601 dates; `account_id` a UUID;
     `category_id` a UUID or `"nil"`; `unmatched_transfers` only `"true"`;
     `search` and `amount` any string, cut to 200 characters. It never raises.
   - `to_query(filters)` — the non-default whitelisted keys as query pairs in
     alphabetical key order (deterministic URLs), empty when every filter is
     default. `from_params(to_query(f))` equals `f` for any `f` it produced.
2. **The URL is the source of truth for the filters.**
   - `handle_params` builds the filters with `Filters.from_params/1` from the
     URL params alone (no longer merged onto the previous filters), keeps
     popping `id`, `for_account` and `return_to` as today, and keeps
     `maybe_refresh_stream/3`: page 1 is re-fetched only when the filters
     differ from the previous ones or on the first call after mount.
   - Every filter event — `apply_filters`, `toggle_sort`, `clear_filter`,
     `clear_filters`, `set_date_range`, `toggle_unmatched`, `prev_month`,
     `next_month`, `toggle_pending`, `toggle_type` — computes the new filters
     exactly as today, then `push_patch(to: <path>, replace: true)` instead of
     assigning them and refreshing the stream itself. The patched path is the
     current one (`/transactions`, or the open modal's path) with
     `Filters.to_query/1` plus `return_to` when present. One private helper
     builds that path; no filter event assigns `:filters` directly.
   - Modal navigation keeps the query: the "Nova Transação" link, both edit
     links, `close_transaction_modal`, and the `push_patch` after
     `:transaction_saved` and `:transaction_duplicate` carry the same query
     (these stay ordinary patches, not `replace`). With default filters the
     paths are exactly today's (`/transactions`, `/transactions/new`, …), so
     the existing `assert_patch` tests hold.
   - `load-more`, `calculate_summary`, `matches_filters?` and the non-filter
     refreshes (bulk apply, auto-categorize, linking) keep reading
     `socket.assigns.filters` unchanged. What the screen shows for a given
     set of filters does not change.
3. **ScreenContext for `/transactions`.** The route patterns
   `/transactions`, `/transactions/new`, `/transactions/:id` and
   `/transactions/:id/edit` map to screen name "Transações". The summary is
   built from `Filters.from_params(params)` (so only whitelisted, valid
   values reach any query) and, in order:
   - `Filtros:` one line listing each active filter in Portuguese (period as
     `<Mês> <ano>`, account and category by name, `pendentes (sem categoria)`
     for `"nil"`, search and amount quoted, `só débitos`/`só créditos`,
     `transferências sem par`, date or date range, `mais antigas primeiro`
     when `asc`), or `Filtros: nenhum (extrato completo)`. Names come from
     `Accounts.list_accounts/1` and `Categories.list_categories/1`
     (`Category.full_name/1`); an id not among the user's own reads
     `desconhecida`.
   - `Transações no recorte: N` from `Transactions.count_transactions/2`.
   - From `Transactions.get_filtered_summary/2`: `Em contas: entradas R$ X,
     saídas R$ Y` when `cash.count > 0`; `Em cartões: gastos R$ X, créditos
     R$ Y` when `cards.count > 0` (the screen's two groups; no balance is
     computed here).
   - Only when no filter is active (the screen then shows the health bar):
     one `Saúde do extrato:` line from `Transactions.statement_health/1`
     (uncategorized count, receivable reimbursements total and count,
     unmatched transfers count).
   - `Primeiras linhas:` then the first **15** rows from
     `Transactions.list_transactions(user, mapped, 1, 15)`, in the screen's
     order, one per line: date `DD/MM/YYYY`, description (cut to 80
     characters), account name, category full name or `sem categoria`, signed
     amount. When the count exceeds 15, a final `… mais N transações no
     recorte` line.
   - On `/transactions/:id` and `/transactions/:id/edit`, a `Transação
     aberta:` line (same row format) right after the `Tela:` line, from
     `Transactions.get_transaction/2`; omitted when that returns `nil`. On
     `/transactions/new`, the line `Formulário de nova transação aberto`.
   CL-78's caps, rescue and first line apply unchanged; amounts use
   `Formatters.format_currency/1`.
4. **User scope.** Every read is one of the user-taking context functions
   above, all filtered through `Ownership.scope/2`; the formatter issues no
   query of its own. Another user's account or category id in the params
   matches no row and reads `desconhecida`.

Not covered: other screens (CL-78, CL-80); the panel and its location hook
(CL-72); any visible change to the transactions screen; browser history
entries for filter changes (they replace, by design).

## Approach

Files touched:

- `lib/cash_lens_web/live/transaction_live/filters.ex` — new: defaults,
  `from_params/1`, `to_query/1`, `active?/1`, the query map and period sync
  moved from `Index`.
- `lib/cash_lens_web/live/transaction_live/index.ex` — `handle_params` from
  `Filters.from_params/1`; filter events patch the URL; modal patches carry the
  query; private filter helpers removed.
- `lib/cash_lens_web/live/transaction_live/index.html.heex` — "Nova Transação"
  and both edit links build their path with the query.
- `lib/cash_lens/assistant/screen_context/transactions.ex` — new: the
  `/transactions` summary formatter.
- `lib/cash_lens/assistant/screen_context.ex` — the four route patterns
  dispatch to it.
- `test/cash_lens_web/live/transaction_live/filters_test.exs` — new.
- `test/cash_lens_web/live/transaction_live_test.exs` — new `describe
  "CL-79 filters in the URL"`.
- `test/cash_lens/assistant/screen_context_transactions_test.exs` — new.
- `docs/behavior.md` — the two lines under Behavior changes.
- `AGENTS.md` — file-map lines for `filters.ex` and
  `screen_context/transactions.ex`.

Test criteria:

- `filters_test.exs`: `"from_params keeps only whitelisted keys and valid
  values"` — unknown keys, `period`, `sort_order=bogus`, `month=13`,
  `year=20x6`, `date=2026-02-30`, a non-UUID `account_id`, `type=expense`, a
  list value and a 300-character search all fall back or are cut, without
  raising; `"to_query round-trips through from_params"` — including the
  default map giving an empty query and alphabetical key order.
- `transaction_live_test.exs`, describe "CL-79 filters in the URL":
  - `"a filter change patches the URL with the filter query"` — a search
    form change, `toggle_type`, `next_month` and `toggle_pending` each
    `assert_patch` the expected `/transactions?…`; `clear_filters` patches back
    to `/transactions`.
  - `"loading a filtered URL restores the same filters"` — `live/2` on a URL
    produced by the previous step shows the same rows, the period select and
    the filter summary card as the patched view did.
  - `"modals keep the filter query when opening and closing"` — with a search
    active, opening "Nova Transação" patches to `/transactions/new?search=…`
    and closing returns to `/transactions?search=…`, without re-fetching the
    stream (the CL-10 "InseridaAposMount" check).
  - `"infinite scroll pages the filtered list after a filter change"` — 60
    matching and 5 non-matching rows; after a filter change the first render
    has 50 matching rows only, and `load-more` brings the total to 60 unique
    matching rows.
  - `"unknown keys and invalid values in the URL are ignored"` —
    `/transactions?foo=1&sort_order=bogus&month=13&account_id=x` mounts,
    shows the health bar (no filter active) and lists rows newest first.
- `screen_context_transactions_test.exs` (`DataCase`):
  - `"transactions summary carries the filters, totals, count and first
    rows"` — with account, month and search filters: the `Filtros:` line names
    them, the count equals `count_transactions/2`, the group amounts equal
    `get_filtered_summary/2`, and 20 matching rows yield exactly 15 row lines
    plus `… mais 5 transações no recorte`.
  - `"transactions summary ignores unknown keys and invalid sort_order"` —
    `%{"foo" => "1", "sort_order" => "bogus"}` returns the same text as
    `%{}`, without error.
  - `"an open transaction modal adds its row to the summary"` — on
    `/transactions/<id>` the `Transação aberta:` line names it; another
    user's id omits the line.
  - `"another user's transactions never appear in the transactions
    summary"` — user B's distinctive description, account and category are
    absent from user A's summary, both unfiltered and with B's `account_id`
    in the params (which reads `desconhecida`).

Every existing test stays unchanged and green, in particular
`transaction_live_test.exs`, the `test/cash_lens_web/live/transaction_live/`
suite, `account_live_test.exs`, `balance_live_test.exs` and CL-78's
`screen_context_test.exs`. `mix test`, `mix credo --strict` and
`mix format --check-formatted` pass.

No mock: nothing on the screen changes look or layout; only the address bar
and what a reload keeps differ, and the summary goes to the model, never to
the screen.

## Behavior changes

- changed: Transactions — The statement is a filterable, infinite-scroll list whose filters live in the URL query string (reloading or sharing the URL keeps them); new, detail and edit open as modals over it. (`lib/cash_lens_web/live/transaction_live/index.ex`) (CL-79)
- changed: Financial assistant — A message sent from `/`, `/months/:year/:month`, `/forecast` or `/transactions` carries a text summary of that screen (at most 60 lines and 4000 bytes) built from the screen's own data for the logged-in user; other routes send only the screen name and path. (`lib/cash_lens/assistant/screen_context.ex`) (CL-79)

## Expected Results

- [ ] Each filter event patches the URL to `/transactions?<filters>` through one helper using `push_patch(..., replace: true)`, in the passing test "a filter change patches the URL with the filter query".
- [ ] Loading a filtered URL restores the same filters and rows, in the passing test "loading a filtered URL restores the same filters".
- [ ] Opening or closing a modal keeps the filter query, in the passing test "modals keep the filter query when opening and closing".
- [ ] After a filter change the list shows only filtered rows and further pages still load, in the passing test "infinite scroll pages the filtered list after a filter change".
- [ ] Unknown keys and invalid values are dropped without error, in the passing tests "from_params keeps only whitelisted keys and valid values", "unknown keys and invalid values in the URL are ignored" and "transactions summary ignores unknown keys and invalid sort_order".
- [ ] The `/transactions` summary carries the filters, the count, the `get_filtered_summary/2` groups and at most 15 rows, in the passing test "transactions summary carries the filters, totals, count and first rows".
- [ ] Another user's transactions never appear, in the passing test "another user's transactions never appear in the transactions summary".
- [ ] `mix test`, `mix credo --strict` and `mix format --check-formatted` pass with every existing test unchanged.

## Operator Results Coverage

The task arrived with five results from the CL-73 split (none from the
operator directly); each is kept in meaning.

| Original result | Spec section | Returned result |
|---|---|---|
| Filter change updates the URL via `push_patch` with replace; loading it restores the filters | Scope 2 | 1, 2 |
| Infinite-scroll refresh still works after a filter change | Scope 2 | 4 |
| `/transactions` summary from `get_filtered_summary/2`, `count_transactions/2` and a fixed number of first rows | Scope 3 | 6 |
| Only whitelisted keys and `sort_order` values reach the queries; unknown ones ignored without error | Scope 1, 3 | 5 |
| Summary scoped to the user, two-user test | Scope 4 | 7 |

Result 3 (modals keep the query) and result 8 (suite, Credo and format
green) have no original counterpart; they guard Scope 2's modal bullet and
the unchanged existing tests.

## Out of Scope

See "Not covered" under Scope.
